/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A Gmail account accessed using the Gmail REST API.
 *
 * Gmail labels are presented as folders, stored locally using the
 * standard {@link ImapDB.Account} database.
 */
internal class Geary.GmailApi.Account : Geary.Account,
    AccountSupport.InboxCategories, AccountSupport.Labels,
    AccountSupport.RemoteSearch, AccountSupport.SendAs {


    private static GLib.VariantType email_id_type = new GLib.VariantType(
        EmailIdentifier.BASE_VARIANT_TYPE
    );


    /** Local database for the account. */
    internal ImapDB.Account local { get; private set; }

    /** The account's synchroniser. */
    internal Synchronizer synchronizer { get; private set; }

    /** Determines if the API is currently reachable and usable. */
    internal bool is_online { get; private set; default = false; }

    private ClientService api;
    private SendService sender;
    internal Store store { get; private set; }
    /** The REST client used to access the API. */
    internal RestClient client { get; private set; }
    private bool open = false;
    private GLib.Cancellable? open_cancellable = null;

    private Gee.Map<FolderPath,Folder> api_folders =
        new Gee.HashMap<FolderPath,Folder>();
    private Gee.Map<string,Folder> label_folders =
        new Gee.HashMap<string,Folder>();
    private Gee.Map<FolderPath,Geary.Folder> local_folders =
        new Gee.HashMap<FolderPath,Geary.Folder>();
    private Gee.Map<InboxCategory,CategoryFolder> category_folders =
        new Gee.HashMap<InboxCategory,CategoryFolder>();

    // All labels presented as folders, including system labels
    private Gee.Map<string,Label> labels = new Gee.HashMap<string,Label>();
    private Gee.Map<string,EmailLabel> email_labels =
        new Gee.HashMap<string,EmailLabel>();
    private Gee.List<SendAsAddress> send_as_addresses =
        new Gee.ArrayList<SendAsAddress>();

    private SnowBall.Stemmer stemmer;


    public Account(AccountInformation config,
                   ImapDB.Account local,
                   Endpoint remote) {
        RestClient client = new RestClient(config);
        OAuthClient? oauth = null;
        try {
            oauth = OAuthClient.load_default();
        } catch (GLib.Error err) {
            GLib.warning(
                "Ignoring invalid %s: %s", OAUTH_CLIENT_FILE, err.message
            );
        }
        if (oauth != null) {
            // GOA's own OAuth client cannot access the Gmail API, so
            // use Geary's when one is configured
            client.token_source = new OAuthTokenSource(
                oauth,
                new SecretTokenStore(oauth.client_id),
                config.id,
                config.primary_mailbox.address
            );
        }
        ClientService api = new ClientService(
            config, config.incoming, remote, client
        );
        SendService sender = new SendService(
            config, config.outgoing, remote, client
        );
        base(config, api, sender);

        this.client = client;
        this.client.set_logging_parent(this);
        var oauth_source = client.token_source as OAuthTokenSource;
        if (oauth_source != null) {
            oauth_source.set_logging_parent(this);
        }
        this.api = api;
        this.api.set_logging_parent(this);
        this.api.ready.connect(on_api_ready);
        this.api.unavailable.connect(on_api_unavailable);

        this.local = local;
        this.local.db.set_logging_parent(this);
        this.contact_store = new ContactStoreImpl(local.db);
        this.store = new Store(local.db);

        this.sender = sender;
        this.sender.outbox = new Outbox.Folder(this, local_folder_root, local);
        this.sender.report_problem.connect(notify_report_problem);
        this.sender.set_logging_parent(this);

        this.synchronizer = new Synchronizer(this, client, this.store);
        this.synchronizer.synced.connect(on_synced);
        this.synchronizer.sync_failed.connect(on_sync_failed);

        this.background_progress = new ReentrantProgressMonitor(ACTIVITY);
        this.db_upgrade_monitor = local.upgrade_monitor;
        this.db_vacuum_monitor = local.vacuum_monitor;

        this.stemmer = new SnowBall.Stemmer(
            ImapEngine.GenericAccount.find_appropriate_search_stemmer()
        );
    }

    /** {@inheritDoc} */
    public override async void open_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        if (this.open) {
            throw new EngineError.ALREADY_OPEN("Account %s already opened", to_string());
        }
        this.background_progress.notify_start();
        try {
            try {
                yield this.local.open_async(cancellable);
            } catch (GLib.Error err) {
                if (err is DatabaseError.CORRUPT)
                    throw new EngineError.CORRUPT("%s", err.message);
                else if (err is DatabaseError.ACCESS)
                    throw new EngineError.PERMISSIONS("%s", err.message);
                else if (err is DatabaseError.SCHEMA_VERSION)
                    throw new EngineError.VERSION("%s", err.message);
                else
                    throw err;
            }
            yield this.store.open(cancellable);

            this.open_cancellable = new GLib.Cancellable();
            this.last_storage_cleanup = yield this.local.fetch_last_cleanup_async(
                cancellable
            );

            // Load labels and addresses from the last session
            Gee.Collection<Label> labels = yield this.store.list_labels(
                cancellable
            );
            set_labels(labels);
            this.send_as_addresses = yield this.store.list_send_as(cancellable);

            this.open = true;
            notify_opened();

            if (!labels.is_empty) {
                yield update_labels(labels, cancellable);
            }

            this.register_local_folder(this.sender.outbox);
            yield this.api.start(cancellable);
            yield this.sender.start(cancellable);

            this.local.populate_search_table.begin(this.open_cancellable);
        } finally {
            this.background_progress.notify_finish();
        }
    }

    /** {@inheritDoc} */
    public override async void close_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        if (!this.open) {
            return;
        }
        try {
            yield this.sender.stop();
        } catch (GLib.Error err) {
            debug("Error stopping send service: %s", err.message);
        }
        this.open_cancellable.cancel();
        yield this.synchronizer.stop_and_wait();
        try {
            yield this.api.stop();
        } catch (GLib.Error err) {
            debug("Error stopping API service: %s", err.message);
        }

        var locals = sort_by_path(this.local_folders.values);
        this.local_folders.clear();
        notify_folders_available_unavailable(null, locals);

        var remotes = sort_by_path(this.api_folders.values);
        this.api_folders.clear();
        this.label_folders.clear();
        this.category_folders.clear();
        notify_folders_available_unavailable(null, remotes);

        try {
            yield this.local.close_async(cancellable);
        } finally {
            this.open = false;
            notify_closed();
        }
    }

    /** {@inheritDoc} */
    public override void set_user_active(bool active) {
        this.synchronizer.set_user_active(active);
    }

    /** {@inheritDoc} */
    public override bool is_open() {
        return this.open;
    }

    /** {@inheritDoc} */
    public override void cancel_remote_update() {
        // Nothing to do, sync is incremental
    }

    /** {@inheritDoc} */
    public override async void rebuild_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        if (this.open) {
            throw new EngineError.ALREADY_OPEN(
                "Account cannot be open during rebuild"
            );
        }
        message("Rebuilding account local data");
        yield this.local.delete_all_data(cancellable);
        message("Rebuild complete");
    }

    /** {@inheritDoc} */
    public override EmailIdentifier to_email_identifier(GLib.Variant serialised)
        throws EngineError.BAD_PARAMETERS {
        if (!serialised.is_of_type(Account.email_id_type)) {
            throw new EngineError.BAD_PARAMETERS("Invalid outer serialised type");
        }
        char type = (char) serialised.get_child_value(0).get_byte();
        if (type == 'i')
            return new ImapDB.EmailIdentifier.from_variant(serialised);
        if (type == 'o')
            return new Outbox.EmailIdentifier.from_variant(serialised);

        throw new EngineError.BAD_PARAMETERS("Unknown serialised type: %c", type);
    }

    /** {@inheritDoc} */
    public override FolderPath to_folder_path(GLib.Variant serialised)
        throws EngineError.BAD_PARAMETERS {
        FolderPath? path = null;
        try {
            path = this.local.imap_folder_root.from_variant(serialised);
        } catch (EngineError.BAD_PARAMETERS err) {
            path = this.local_folder_root.from_variant(serialised);
        }
        return path;
    }

    /** {@inheritDoc} */
    public override Geary.Folder get_folder(FolderPath path)
        throws EngineError.NOT_FOUND {
        Geary.Folder? folder = this.api_folders.get(path);
        if (folder == null) {
            folder = this.local_folders.get(path);
        }
        if (folder == null) {
            // Not listed, but email may be moved or copied from them
            folder = Geary.traverse<CategoryFolder>(
                this.category_folders.values
            ).first_matching((f) => f.path.equal_to(path));
        }
        if (folder == null) {
            throw new EngineError.NOT_FOUND(
                "Folder not found: %s", path.to_string()
            );
        }
        return folder;
    }

    /** {@inheritDoc} */
    public override Gee.Collection<Geary.Folder> list_folders() {
        var all = new Gee.HashSet<Geary.Folder>();
        all.add_all(this.api_folders.values);
        all.add_all(this.local_folders.values);
        return all;
    }

    /** {@inheritDoc} */
    public override Gee.Collection<Geary.Folder> list_matching_folders(FolderPath? parent)
        throws EngineError.NOT_FOUND {
        var matching = new Gee.ArrayList<Geary.Folder>();
        var all = new Gee.HashMap<FolderPath,Geary.Folder>();
        all.set_all(this.api_folders);
        all.set_all(this.local_folders);
        foreach (var folder in all.values) {
            FolderPath? folder_parent = folder.path.parent;
            if ((parent == null && (folder_parent == null || folder_parent.is_root)) ||
                (parent != null && folder_parent != null &&
                 folder_parent.equal_to(parent))) {
                matching.add(folder);
            }
        }
        return matching;
    }

    /** {@inheritDoc} */
    public override async Geary.Folder get_required_special_folder_async(
        Geary.Folder.SpecialUse special,
        GLib.Cancellable? cancellable
    ) throws GLib.Error {
        check_open();
        Geary.Folder? folder = get_special_folder(special);
        if (folder == null) {
            throw new EngineError.NOT_FOUND(
                "Special folder not found: %s", special.to_string()
            );
        }
        return folder;
    }

    /** {@inheritDoc} */
    public override async Geary.Folder create_personal_folder(
        string name,
        Geary.Folder.SpecialUse use = NONE,
        GLib.Cancellable? cancellable = null
    ) throws GLib.Error {
        throw new EngineError.UNSUPPORTED(
            "Creating labels is not yet supported for Gmail API accounts"
        );
    }

    /** {@inheritDoc} */
    public override void register_local_folder(Geary.Folder local)
        throws GLib.Error {
        var path = local.path;
        if (this.local_folders.has_key(path)) {
            throw new EngineError.ALREADY_EXISTS(
                "Folder already exists: %s", path.to_string()
            );
        }
        if (!this.local_folder_root.is_descendant(path)) {
            throw new EngineError.NOT_FOUND(
                "Not a desendant of the local folder root: %s", path.to_string()
            );
        }
        this.local_folders.set(path, local);
        notify_folders_available_unavailable(
            sort_by_path(Collection.single(local)), null
        );
    }

    /** {@inheritDoc} */
    public override void deregister_local_folder(Geary.Folder local)
        throws GLib.Error {
        var path = local.path;
        if (!this.local_folders.has_key(path)) {
            throw new EngineError.NOT_FOUND(
                "Unknown folder: %s", path.to_string()
            );
        }
        notify_folders_available_unavailable(
            null, sort_by_path(Collection.single(local))
        );
        this.local_folders.unset(path);
    }

    /** {@inheritDoc} */
    public override SearchQuery new_search_query(
        Gee.List<SearchQuery.Term> expression,
        string text
    ) throws GLib.Error {
        return new FtsSearchQuery(expression, text, this.stemmer);
    }

    /** {@inheritDoc} */
    public override async Gee.MultiMap<Geary.Email,Geary.FolderPath?>?
        local_search_message_id_async(Geary.RFC822.MessageID message_id,
                                      Geary.Email.Field requested_fields,
                                      bool partial_ok,
                                      Gee.Collection<Geary.FolderPath?>? folder_blacklist,
                                      Geary.EmailFlags? flag_blacklist,
                                      GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield this.local.search_message_id_async(
            message_id, requested_fields, partial_ok,
            folder_blacklist, flag_blacklist, cancellable
        );
    }

    /** {@inheritDoc} */
    public override async Geary.Email local_fetch_email_async(Geary.EmailIdentifier email_id,
                                                              Geary.Email.Field required_fields,
                                                              GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield this.local.fetch_email_async(
            check_id(email_id), required_fields, cancellable
        );
    }

    /** {@inheritDoc} */
    public override async Gee.List<Geary.Email> list_local_email_async(
        Gee.Collection<EmailIdentifier> ids,
        Email.Field required_fields,
        GLib.Cancellable? cancellable = null
    ) throws GLib.Error {
        return yield this.local.list_email(
            check_ids(ids), required_fields, cancellable
        );
    }

    /** {@inheritDoc} */
    public override async Gee.Collection<Geary.EmailIdentifier>?
        local_search_async(Geary.SearchQuery query,
                           int limit = 100,
                           int offset = 0,
                           Gee.Collection<Geary.FolderPath?>? folder_blacklist = null,
                           Gee.Collection<Geary.EmailIdentifier>? search_ids = null,
                           GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        if (offset < 0) {
            throw new EngineError.BAD_PARAMETERS("Offset must not be negative");
        }
        return yield this.local.search_async(
            query, limit, offset, folder_blacklist, search_ids, cancellable
        );
    }

    /** {@inheritDoc} */
    public bool can_search_remote(SearchQuery query) {
        return (
            this.is_online &&
            this.information.prefetch_period_days >= 0 &&
            to_gmail_query(query) != null
        );
    }

    /** {@inheritDoc} */
    public async void fetch_matching_email(SearchQuery query,
                                           int count,
                                           string? page,
                                           GLib.Cancellable? cancellable,
                                           out string? next_page)
        throws GLib.Error {
        next_page = null;
        string? gmail_query = to_gmail_query(query);
        if (gmail_query != null) {
            next_page = yield this.synchronizer.fetch_matching(
                gmail_query, count, page,
                // Not searched by default, see App.SearchFolder
                !query.get_folder_terms(false).is_empty,
                cancellable
            );
        }
    }

    private string? to_gmail_query(SearchQuery query) {
        return Search.to_query(query.expression, (path) => {
                Folder? folder = this.api_folders.get(path);
                if (folder == null || folder.label_id == null) {
                    return null;
                }
                return this.labels.get(folder.label_id);
            });
    }

    /** {@inheritDoc} */
    public override async Gee.Set<string>? get_search_matches_async(
        Geary.SearchQuery query,
        Gee.Collection<Geary.EmailIdentifier> ids,
        GLib.Cancellable? cancellable = null
    ) throws GLib.Error {
        return yield this.local.get_search_matches_async(
            query, check_ids(ids), cancellable
        );
    }

    /** {@inheritDoc} */
    public override async Gee.MultiMap<EmailIdentifier,FolderPath>?
        get_containing_folders_async(Gee.Collection<Geary.EmailIdentifier> ids,
                                     GLib.Cancellable? cancellable)
        throws GLib.Error {
        var map = new Gee.HashMultiMap<EmailIdentifier,FolderPath>();
        yield this.local.get_containing_folders_async(ids, map, cancellable);
        foreach (var folder in this.local_folders.values) {
            var path = folder.path;
            var matching = yield folder.contains_identifiers(ids, cancellable);
            foreach (var id in matching) {
                map.set(id, path);
            }
        }
        return (map.size == 0) ? null : map;
    }

    /** {@inheritDoc} */
    public override async void cleanup_storage(GLib.Cancellable? cancellable)
        throws GLib.Error {
        check_open();
        if (this.local.db.want_background_vacuum) {
            yield this.local.db.run_gc(
                ALLOW_VACUUM,
                new Gee.ArrayList<Geary.ClientService>.wrap({ this.api, this.sender }),
                cancellable
            );
        }
    }

    /** {@inheritDoc} */
    protected override void
        notify_folders_available_unavailable(Gee.BidirSortedSet<Geary.Folder>? available,
                                             Gee.BidirSortedSet<Geary.Folder>? unavailable) {
        base.notify_folders_available_unavailable(available, unavailable);
        if (available != null) {
            foreach (Geary.Folder folder in available) {
                folder.email_appended.connect(notify_email_appended);
                folder.email_inserted.connect(notify_email_inserted);
                folder.email_removed.connect(notify_email_removed);
                folder.email_locally_removed.connect(notify_email_locally_removed);
                folder.email_locally_complete.connect(notify_email_locally_complete);
                folder.email_flags_changed.connect(notify_email_flags_changed);
            }
        }
        if (unavailable != null) {
            foreach (Geary.Folder folder in unavailable) {
                folder.email_appended.disconnect(notify_email_appended);
                folder.email_inserted.disconnect(notify_email_inserted);
                folder.email_removed.disconnect(notify_email_removed);
                folder.email_locally_removed.disconnect(notify_email_locally_removed);
                folder.email_locally_complete.disconnect(notify_email_locally_complete);
                folder.email_flags_changed.disconnect(notify_email_flags_changed);
            }
        }
    }

    //
    // AccountSupport.Labels
    //

    /** {@inheritDoc} */
    public Gee.List<EmailLabel> list_labels() {
        return resolve_labels(this.email_labels.keys);
    }

    /** {@inheritDoc} */
    public EmailLabel? get_label(string id) {
        return this.email_labels.get(id);
    }

    /** {@inheritDoc} */
    public Geary.Folder? get_label_folder(EmailLabel label) {
        return this.label_folders.get(label.id);
    }

    /** {@inheritDoc} */
    public EmailLabel? get_folder_label(Geary.Folder folder) {
        var api_folder = folder as Folder;
        return (
            api_folder != null && api_folder.label_id != null
            ? this.email_labels.get(api_folder.label_id)
            : null
        );
    }

    /** {@inheritDoc} */
    public Gee.List<EmailLabel.Color> list_label_colors() {
        return Labels.palette();
    }

    /** {@inheritDoc} */
    public async Gee.Map<EmailIdentifier,Gee.List<EmailLabel>>
        get_email_labels(Gee.Collection<EmailIdentifier> ids,
                         GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open();
        var entries = yield get_entries(ids, cancellable);
        var labels = new Gee.HashMap<EmailIdentifier,Gee.List<EmailLabel>>();
        foreach (var entry in entries.entries) {
            labels.set(entry.key, resolve_labels(entry.value.label_ids));
        }
        return labels;
    }

    /** {@inheritDoc} */
    public async Revokable?
        change_email_labels(Gee.Collection<EmailIdentifier> ids,
                            Gee.Collection<EmailLabel>? to_add,
                            Gee.Collection<EmailLabel>? to_remove,
                            GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open();
        var change = new LabelChange();
        if (to_add != null) {
            foreach (var label in to_add) {
                check_label(label, false);
                change.to_add.add(label.id);
            }
        }
        if (to_remove != null) {
            foreach (var label in to_remove) {
                check_label(label, false);
                if (!(label.id in change.to_add)) {
                    change.to_remove.add(label.id);
                }
            }
        }
        return yield this.synchronizer.change_labels(
            filter_ids(ids), change, cancellable
        );
    }

    /** {@inheritDoc} */
    public async EmailLabel create_label(string name,
                                         EmailLabel.Color? color = null,
                                         GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open();
        string stripped = name.strip();
        foreach (string part in stripped.split("/")) {
            if (Geary.String.is_empty_or_whitespace(part)) {
                throw new EngineError.BAD_PARAMETERS(
                    "Not a valid label name: \"%s\"", name
                );
            }
        }
        if (stripped == "") {
            throw new EngineError.BAD_PARAMETERS("Label name is empty");
        }
        string folded = stripped.casefold();
        foreach (var label in this.email_labels.values) {
            if (label.name.casefold() == folded) {
                throw new EngineError.ALREADY_EXISTS(
                    "Label already exists: %s", label.name
                );
            }
        }
        string id = yield this.synchronizer.create_label(
            stripped, color, cancellable
        );
        return this.email_labels.get(id);
    }

    /** {@inheritDoc} */
    public async void set_label_color(EmailLabel label,
                                      EmailLabel.Color? color,
                                      GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open();
        check_label(label, true);
        yield this.synchronizer.set_label_color(label.id, color, cancellable);
    }

    //
    // AccountSupport.InboxCategories
    //

    /** {@inheritDoc} */
    public InboxCategoryFolder? get_category_folder(InboxCategory category) {
        return this.category_folders.get(category);
    }

    /** {@inheritDoc} */
    public async Gee.Map<EmailIdentifier,InboxCategory>
        get_email_categories(Gee.Collection<EmailIdentifier> ids,
                             GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open();
        var entries = yield get_entries(ids, cancellable);
        var categories = new Gee.HashMap<EmailIdentifier,InboxCategory>();
        foreach (var entry in entries.entries) {
            categories.set(entry.key, Labels.category_for(entry.value.label_ids));
        }
        return categories;
    }

    //
    // AccountSupport.SendAs
    //

    /** {@inheritDoc} */
    public Gee.List<SendAsAddress> list_send_as_addresses() {
        return this.send_as_addresses.read_only_view;
    }

    //
    // Label and folder management, used by the synchroniser
    //

    /** Returns all labels presented as folders. */
    internal Gee.Collection<Label> get_labels() {
        return this.labels.values.read_only_view;
    }

    /** Updates and stores the send-as addresses, if they have changed. */
    internal async void update_send_as(Gee.List<SendAsAddress> addresses,
                                       GLib.Cancellable? cancellable)
        throws GLib.Error {
        bool changed = addresses.size != this.send_as_addresses.size;
        for (int i = 0; i < addresses.size && !changed; i++) {
            changed = !addresses[i].equal_to(this.send_as_addresses[i]);
        }
        if (changed) {
            yield this.store.set_send_as(addresses, cancellable);
            this.send_as_addresses = addresses;
            send_as_addresses_changed();
        }
    }

    /** Determines if it is worth fetching older mail from Gmail. */
    internal bool may_have_older(OlderMail older) {
        // With no limit to the download window, a sync gets everything
        return (
            this.is_online &&
            this.information.prefetch_period_days >= 0 &&
            older.folder.label_id != null &&
            !older.exhausted
        );
    }

    /**
     * Updates category folders and fires signals for label changes.
     */
    internal async void message_labels_changed(Gee.Collection<LabelsChanged> changes,
                                               GLib.Cancellable? cancellable)
        throws GLib.Error {
        bool in_inbox = false;
        var visible = new Gee.HashMap<EmailIdentifier,Gee.List<EmailLabel>>();
        foreach (var change in changes) {
            in_inbox |= (
                (change.before != null && Label.INBOX in change.before) ||
                (change.after != null && Label.INBOX in change.after)
            );
            if (change.before != null && change.after != null) {
                var before = resolve_labels(change.before);
                var after = resolve_labels(change.after);
                if (before.size != after.size || !before.contains_all(after)) {
                    visible.set(
                        new ImapDB.EmailIdentifier(change.message_id, null),
                        after
                    );
                }
            }
        }
        if (in_inbox) {
            yield update_category_counts(cancellable);
            foreach (var folder in this.category_folders.values.to_array()) {
                yield folder.labels_changed(changes, cancellable);
            }
        }
        if (!visible.is_empty) {
            email_labels_changed(visible);
        }
    }

    /** Updates the counts of the inbox's categories. */
    internal async void update_category_counts(GLib.Cancellable? cancellable)
        throws GLib.Error {
        Folder? inbox = this.label_folders.get(Label.INBOX);
        if (inbox != null) {
            var counts = yield this.store.count_categories(
                inbox.local_folder.get_folder_id(), cancellable
            );
            foreach (var folder in this.category_folders.values) {
                var local = counts.get(folder.category);
                folder.set_counts(
                    local.total,
                    local.unread +
                    this.synchronizer.get_missing_unread(folder.category)
                );
            }
        }
    }

    /** Returns the ids of labels presented as folders. */
    internal Gee.Set<string> get_materialised_label_ids() {
        var ids = new Gee.HashSet<string>();
        ids.add_all(this.label_folders.keys);
        return ids;
    }

    /** Returns all folders presenting labels. */
    internal Gee.Collection<Folder> list_api_folders() {
        var folders = new Gee.ArrayList<Folder>();
        folders.add_all(this.label_folders.values);
        return folders;
    }

    /**
     * Returns the folders a message with the given labels is in.
     *
     * The most specific folder is returned first.
     */
    internal Gee.List<Folder> get_folders_for_labels(Gee.Collection<string> labels) {
        var folders = new Gee.ArrayList<Folder>();
        Folder? all_mail = null;
        foreach (string id in Labels.folders_for(labels, get_materialised_label_ids())) {
            Folder? folder = this.label_folders.get(id);
            if (folder != null) {
                if (id == Label.ALL_MAIL) {
                    all_mail = folder;
                } else {
                    folders.add(folder);
                }
            }
        }
        if (all_mail != null) {
            folders.add(all_mail);
        }
        return folders;
    }

    /**
     * Updates folders to match the given set of labels.
     *
     * Folders are created for new labels, and removed for labels
     * that no longer exist. Labels are saved locally so folders are
     * available offline. Returns folders that were added.
     */
    internal async Gee.Collection<Geary.Folder> update_labels(Gee.Collection<Label> labels,
                                      GLib.Cancellable? cancellable)
        throws GLib.Error {
        var wanted = new Gee.HashMap<FolderPath,Label>();
        foreach (Label label in labels) {
            wanted.set(path_for_label(label), label);
        }

        // Remove folders for labels that have gone or been renamed
        var removed = new Gee.TreeSet<Geary.Folder>(Geary.Account.folder_path_comparator);
        foreach (var folder in this.api_folders.values) {
            Label? label = wanted.get(folder.path);
            if ((label == null && folder.label_id != null) ||
                (label != null && label.id != folder.label_id)) {
                removed.add(folder);
            }
        }
        foreach (var folder in removed) {
            var api_folder = (Folder) folder;
            this.api_folders.unset(api_folder.path);
            if (api_folder.label_id != null) {
                this.label_folders.unset(api_folder.label_id);
            }
        }
        if (!removed.is_empty) {
            notify_folders_available_unavailable(null, removed);
            notify_folders_deleted(removed);
            foreach (var folder in removed) {
                try {
                    var api_folder = (Folder) folder;
                    yield api_folder.local_folder.detach_all_emails_async(cancellable);
                    yield this.local.delete_folder_async(folder.path, cancellable);
                } catch (GLib.Error err) {
                    debug("Unable to delete local folder %s: %s",
                          folder.path.to_string(), err.message);
                }
            }
        }

        // Add folders for new labels, and for parents of nested labels
        var added = new Gee.TreeSet<Geary.Folder>(Geary.Account.folder_path_comparator);
        var paths = new Gee.TreeSet<FolderPath>((a, b) => a.compare_to(b));
        foreach (var path in wanted.keys) {
            for (FolderPath? p = path; p != null && !p.is_root; p = p.parent) {
                paths.add(p);
            }
        }
        foreach (var path in paths) {
            if (!this.api_folders.has_key(path)) {
                Label? label = wanted.get(path);
                ImapDB.Folder local_folder = yield get_or_create_local_folder(
                    path, cancellable
                );
                Folder folder = new_folder(local_folder, label);
                yield folder.update_counts(cancellable);
                this.api_folders.set(path, folder);
                if (label != null) {
                    this.label_folders.set(label.id, folder);
                }
                added.add(folder);
            }
        }

        // Update has_children
        foreach (var folder in this.api_folders.values) {
            bool has_children = false;
            foreach (var other in this.api_folders.keys) {
                if (other.parent != null && other.parent.equal_to(folder.path)) {
                    has_children = true;
                    break;
                }
            }
            folder.set_has_children(has_children);
        }

        var inbox = this.label_folders.get(Label.INBOX) as LabelFolder;
        if (inbox != null && this.category_folders.is_empty) {
            foreach (InboxCategory category in InboxCategory.all()) {
                this.category_folders.set(
                    category,
                    new CategoryFolder(this, this.store, inbox, category)
                );
            }
            yield update_category_counts(cancellable);
        }

        if (!added.is_empty) {
            notify_folders_available_unavailable(added, null);
            notify_folders_created(added);
        }

        var to_save = new Gee.ArrayList<Label>();
        to_save.add_all(labels);
        yield this.store.set_labels(to_save, cancellable);

        if (set_labels(to_save)) {
            labels_changed();
        }
        return added;
    }

    /** Sets the current labels, returning true if any have changed. */
    private bool set_labels(Gee.Collection<Label> labels) {
        bool changed = false;
        var updated = new Gee.HashMap<string,Label>();
        foreach (Label label in labels) {
            updated.set(label.id, label);
            if (label.id == Label.ALL_MAIL) {
                continue;
            }
            EmailLabel? existing = this.email_labels.get(label.id);
            if (existing != null) {
                changed |= existing.update(
                    label.name, label.is_shown_on_email, label.color
                );
            } else {
                this.email_labels.set(
                    label.id,
                    new EmailLabel(
                        label.id, label.name, !label.is_system,
                        label.is_shown_on_email, label.color
                    )
                );
                changed = true;
            }
        }
        foreach (string id in this.email_labels.keys.to_array()) {
            if (!updated.has_key(id)) {
                this.email_labels.unset(id);
                changed = true;
            }
        }
        this.labels = updated;
        return changed;
    }

    /** Returns the user's labels with the given ids, sorted by name. */
    private Gee.List<EmailLabel> resolve_labels(Gee.Collection<string> ids) {
        var resolved = new Gee.ArrayList<EmailLabel>();
        foreach (string id in ids) {
            EmailLabel? label = this.email_labels.get(id);
            if (label != null && label.is_user_label) {
                resolved.add(label);
            }
        }
        resolved.sort((a, b) => a.compare_to(b));
        return resolved;
    }

    private void check_label(EmailLabel label, bool require_user_label)
        throws EngineError {
        if (this.email_labels.get(label.id) != label ||
            !Folder.is_removable(label.id) ||
            (require_user_label && !label.is_user_label)) {
            throw new EngineError.BAD_PARAMETERS(
                "Label cannot be used: %s", label.to_string()
            );
        }
    }

    /** Returns only ids for messages that may have labels. */
    private Gee.Collection<ImapDB.EmailIdentifier>
        filter_ids(Gee.Collection<EmailIdentifier> ids) {
        var filtered = new Gee.ArrayList<ImapDB.EmailIdentifier>();
        foreach (var id in ids) {
            var imapdb = id as ImapDB.EmailIdentifier;
            if (imapdb != null) {
                filtered.add(imapdb);
            }
        }
        return filtered;
    }

    private async Gee.Map<EmailIdentifier,Store.Entry>
        get_entries(Gee.Collection<EmailIdentifier> ids,
                    GLib.Cancellable? cancellable)
        throws GLib.Error {
        var message_ids = new Gee.HashSet<int64?>(
            Collection.int64_hash_func, Collection.int64_equal_func
        );
        var filtered = filter_ids(ids);
        foreach (var id in filtered) {
            message_ids.add(id.message_id);
        }
        var found = yield this.store.get_by_message_ids(message_ids, cancellable);
        var entries = new Gee.HashMap<EmailIdentifier,Store.Entry>();
        foreach (var id in filtered) {
            Store.Entry? entry = found.get(id.message_id);
            if (entry != null) {
                entries.set(id, entry);
            }
        }
        return entries;
    }

    private FolderPath path_for_label(Label label) {
        FolderPath path = this.local.imap_folder_root;
        foreach (string step in label.to_path_components()) {
            path = path.get_child(step);
        }
        return path;
    }

    private async ImapDB.Folder get_or_create_local_folder(FolderPath path,
                                                           GLib.Cancellable? cancellable)
        throws GLib.Error {
        try {
            return yield this.local.fetch_folder_async(path, cancellable);
        } catch (EngineError.NOT_FOUND err) {
            // Need to create it
        }
        var properties = new Imap.FolderProperties.from_imapdb(
            new Imap.MailboxAttributes(new Gee.ArrayList<Imap.MailboxAttribute>()),
            0, 0, null, null
        );
        return yield this.local.clone_folder_async(
            new Imap.Folder(path, properties), cancellable
        );
    }

    private Folder new_folder(ImapDB.Folder local_folder, Label? label) {
        if (label == null) {
            return new Folder(this, local_folder, null, NONE);
        }
        Geary.Folder.SpecialUse use = Labels.special_use_for(label.id);
        switch (label.id) {
        case Label.DRAFT:
            return new DraftsFolder(this, local_folder);
        case Label.SPAM:
        case Label.TRASH:
            return new SpamTrashFolder(this, local_folder, label.id, use);
        case Label.ALL_MAIL:
        case Label.SENT:
            return new Folder(this, local_folder, label.id, use);
        default:
            return new LabelFolder(this, local_folder, label.id, use);
        }
    }

    private void check_open() throws EngineError {
        if (!this.open) {
            throw new EngineError.OPEN_REQUIRED("Account %s not opened", to_string());
        }
    }

    private ImapDB.EmailIdentifier check_id(Geary.EmailIdentifier id)
        throws EngineError {
        ImapDB.EmailIdentifier? imapdb_id = id as ImapDB.EmailIdentifier;
        if (imapdb_id == null) {
            throw new EngineError.BAD_PARAMETERS(
                "EmailIdentifier %s not from ImapDB folder", id.to_string()
            );
        }
        return imapdb_id;
    }

    private Gee.Collection<ImapDB.EmailIdentifier> check_ids(
        Gee.Collection<Geary.EmailIdentifier> ids
    ) throws EngineError {
        foreach (Geary.EmailIdentifier id in ids) {
            if (!(id is ImapDB.EmailIdentifier)) {
                throw new EngineError.BAD_PARAMETERS(
                    "EmailIdentifier %s not from ImapDB folder", id.to_string()
                );
            }
        }
        return (Gee.Collection<ImapDB.EmailIdentifier>) ids;
    }

    private void set_online(bool online) {
        if (this.is_online != online) {
            this.is_online = online;
            foreach (var folder in this.api_folders.values) {
                folder.notify_online_changed();
            }
            foreach (var folder in this.category_folders.values) {
                folder.notify_online_changed();
            }
        }
    }

    private void on_api_ready() {
        if (this.open) {
            this.synchronizer.start();
        }
    }

    private void on_api_unavailable() {
        this.synchronizer.stop();
        set_online(false);
    }

    private void on_synced() {
        this.api.sync_succeeded();
        set_online(true);
        // Nothing else asks again for what could not be fetched
        foreach (var folder in this.api_folders.values) {
            folder.retry_older();
        }
        foreach (var folder in this.category_folders.values) {
            folder.retry_older();
        }
    }

    private void on_sync_failed(GLib.Error err) {
        this.api.sync_failed(err);
        if (err is ApiError.AUTHENTICATION_FAILED) {
            this.synchronizer.stop();
            set_online(false);
        } else if (!(err is GLib.IOError) &&
                   !(err is GLib.ResolverError) &&
                   !(err is GLib.TlsError)) {
            notify_service_problem(this.information.incoming, err);
        }
    }

}
