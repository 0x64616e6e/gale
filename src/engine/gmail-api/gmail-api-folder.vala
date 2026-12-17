/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A folder presenting a Gmail label.
 *
 * Email is always listed from the local store, which the account's
 * {@link Synchronizer} keeps up to date. Operations are expressed as
 * label changes and applied by the synchroniser.
 */
internal class Geary.GmailApi.Folder : Geary.Folder,
    FolderSupport.Copy, FolderSupport.Mark, FolderSupport.Move,
    FolderSupport.Remove {


    /** {@inheritDoc} */
    public override Geary.Account account { get { return this._account; } }
    private weak GmailApi.Account _account;

    /** {@inheritDoc} */
    public override Geary.FolderProperties properties {
        get { return this._properties; }
    }
    private GmailApi.FolderProperties _properties;

    /** {@inheritDoc} */
    public override FolderPath path {
        get { return this.local_folder.get_path(); }
    }

    /** {@inheritDoc} */
    public override Geary.Folder.SpecialUse used_as {
        get { return this._used_as; }
    }
    private Geary.Folder.SpecialUse _used_as;

    /** {@inheritDoc} */
    public override ProgressMonitor opening_monitor {
        get { return this._opening_monitor; }
    }
    private SimpleProgressMonitor _opening_monitor =
        new SimpleProgressMonitor(ProgressType.ACTIVITY);

    /**
     * The id of the Gmail label this folder presents.
     *
     * This is null for folders that only exist as the parent of
     * nested labels.
     */
    public string? label_id { get; private set; }

    // Gmail's unread count for the label, -1 if not known
    private int remote_unread = -1;
    // The local unread count when remote_unread was set
    private int remote_unread_local_base = 0;

    /** The folder's local storage. */
    internal ImapDB.Folder local_folder { get; private set; }

    /** Harvests contacts from mail saved in this folder. */
    internal ContactHarvester harvester { get; private set; }

    private int open_count = 0;
    private Nonblocking.Semaphore closed_semaphore = new Nonblocking.Semaphore();
    private OlderMail older;

    /** {@inheritDoc} */
    public override bool may_have_older_email {
        get { return this._account.may_have_older(this.older); }
    }


    public Folder(GmailApi.Account account,
                  ImapDB.Folder local_folder,
                  string? label_id,
                  Geary.Folder.SpecialUse use) {
        this._account = account;
        this.local_folder = local_folder;
        this.label_id = label_id;
        this._used_as = use;
        this.older = new OlderMail(this, null);
        this._properties = new GmailApi.FolderProperties(
            local_folder.get_properties().email_total,
            local_folder.get_properties().email_unread,
            label_id != null
        );
        this.harvester = new ContactHarvesterImpl(
            account.contact_store,
            use,
            account.information.sender_mailboxes
        );
        this.closed_semaphore.blind_notify();
        local_folder.get_properties().notify["email-unread"].connect(
            on_local_unread_changed
        );
        local_folder.email_complete.connect(on_email_complete);
    }

    ~Folder() {
        this.local_folder.email_complete.disconnect(on_email_complete);
    }

    /** {@inheritDoc} */
    public override Geary.Folder.OpenState get_open_state() {
        if (this.open_count == 0) {
            return CLOSED;
        }
        return this._account.is_online ? Geary.Folder.OpenState.REMOTE : Geary.Folder.OpenState.LOCAL;
    }

    /** {@inheritDoc} */
    public override async bool open_async(Geary.Folder.OpenFlags open_flags,
                                          GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        if (this.open_count++ > 0) {
            return false;
        }
        this.closed_semaphore.reset();
        this.older = new OlderMail(this, null);
        yield update_counts(cancellable);
        int total = this._properties.email_total;
        notify_opened(Geary.Folder.OpenState.LOCAL, total);
        if (this._account.is_online) {
            notify_opened(Geary.Folder.OpenState.REMOTE, total);
        }
        return true;
    }

    /** {@inheritDoc} */
    public override async bool close_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        if (this.open_count == 0 || --this.open_count > 0) {
            return false;
        }
        notify_closed(Geary.Folder.CloseReason.LOCAL_CLOSE);
        notify_closed(Geary.Folder.CloseReason.FOLDER_CLOSED);
        this.closed_semaphore.blind_notify();
        return true;
    }

    /** {@inheritDoc} */
    public override async void wait_for_close_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        yield this.closed_semaphore.wait_async(cancellable);
    }

    /** {@inheritDoc} */
    public override async void synchronise_remote(GLib.Cancellable? cancellable)
        throws GLib.Error {
        check_open("synchronise_remote");
        yield this._account.synchronizer.sync_now(cancellable);
    }

    /** {@inheritDoc} */
    public override async Gee.Collection<Geary.EmailIdentifier> contains_identifiers(
        Gee.Collection<Geary.EmailIdentifier> ids,
        GLib.Cancellable? cancellable = null
    ) throws GLib.Error {
        return yield this.local_folder.contains_identifiers(ids, cancellable);
    }

    /** {@inheritDoc} */
    public override async Gee.List<Geary.Email>?
        list_email_by_id_async(Geary.EmailIdentifier? initial_id,
                               int count,
                               Geary.Email.Field required_fields,
                               Geary.Folder.ListFlags flags,
                               GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("list_email_by_id_async");
        if (count <= 0) {
            return null;
        }
        ImapDB.EmailIdentifier? local_id = null;
        if (initial_id != null) {
            local_id = check_id(initial_id);
        }
        var local_flags = ImapDB.Folder.ListFlags.from_folder_flags(flags);
        Gee.List<Geary.Email>? list = yield this.local_folder.list_email_by_id_async(
            local_id, count, required_fields, local_flags, cancellable
        );

        int listed = list != null ? list.size : 0;
        // Only try once even if there still aren't enough after that:
        // what was fetched may be newer than the initial email if that
        // is much older than the rest, so this could otherwise go on
        // until everything has been downloaded
        if (listed < count &&
            !flags.is_local_only() &&
            flags.is_newest_to_oldest() &&
            this._account.is_online &&
            (yield this._account.synchronizer.try_fetch_older(
                this.older, count - listed, cancellable
            ))) {
            list = yield this.local_folder.list_email_by_id_async(
                local_id, count, required_fields, local_flags, cancellable
            );
        }
        return (list != null && !list.is_empty) ? list : null;
    }

    /** {@inheritDoc} */
    public override async Gee.List<Geary.Email>?
        list_email_by_sparse_id_async(Gee.Collection<Geary.EmailIdentifier> ids,
                                      Geary.Email.Field required_fields,
                                      Geary.Folder.ListFlags flags,
                                      GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("list_email_by_sparse_id_async");
        if (ids.is_empty) {
            return null;
        }
        return yield this.local_folder.list_email_by_sparse_id_async(
            check_ids(ids),
            required_fields,
            ImapDB.Folder.ListFlags.from_folder_flags(flags),
            cancellable
        );
    }

    /** {@inheritDoc} */
    public override async Geary.Email fetch_email_async(Geary.EmailIdentifier id,
                                                        Geary.Email.Field required_fields,
                                                        Geary.Folder.ListFlags flags,
                                                        GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("fetch_email_async");
        var local_id = check_id(id);
        try {
            return yield this.local_folder.fetch_email_async(
                local_id, required_fields, ImapDB.Folder.ListFlags.NONE, cancellable
            );
        } catch (EngineError.INCOMPLETE_MESSAGE err) {
            if (flags.is_local_only()) {
                throw err;
            }
        }
        yield this._account.synchronizer.refetch(local_id, cancellable);
        return yield this.local_folder.fetch_email_async(
            local_id, required_fields, ImapDB.Folder.ListFlags.NONE, cancellable
        );
    }

    /** {@inheritDoc} */
    public override void set_used_as_custom(bool enabled)
        throws EngineError.UNSUPPORTED {
        throw new EngineError.UNSUPPORTED(
            "Gmail label folders cannot be re-assigned"
        );
    }

    //
    // FolderSupport.Mark
    //

    /** {@inheritDoc} */
    public async void mark_email_async(Gee.Collection<Geary.EmailIdentifier> to_mark,
                                       Geary.EmailFlags? flags_to_add,
                                       Geary.EmailFlags? flags_to_remove,
                                       GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("mark_email_async");
        var change = new LabelChange();
        Labels.labels_for_flag_change(
            flags_to_add, flags_to_remove, change.to_add, change.to_remove
        );
        yield this._account.synchronizer.apply_change(
            check_ids(to_mark), change, cancellable
        );
    }

    //
    // FolderSupport.Copy
    //

    /** {@inheritDoc} */
    public async void copy_email_async(Gee.Collection<Geary.EmailIdentifier> to_copy,
                                       Geary.FolderPath destination,
                                       GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("copy_email_async");
        Folder target = get_api_folder(destination);
        var change = new LabelChange();
        if (target.label_id == Label.TRASH) {
            change.trash = true;
        } else if (target.label_id == Label.ALL_MAIL) {
            // Already there
            return;
        } else {
            change.to_add.add(target.label_id);
        }
        yield this._account.synchronizer.apply_change(
            check_ids(to_copy), change, cancellable
        );
    }

    //
    // FolderSupport.Move
    //

    /** {@inheritDoc} */
    public async Geary.Revokable? move_email_async(Gee.Collection<Geary.EmailIdentifier> to_move,
                                                   Geary.FolderPath destination,
                                                   GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("move_email_async");
        Folder target = get_api_folder(destination);
        LabelChange change = move_change(this.label_id, target.label_id);
        return yield apply_revokable(to_move, change, cancellable);
    }

    /**
     * Returns the label change for moving between two labels.
     */
    internal static LabelChange move_change(string? from, string to) {
        var change = new LabelChange();
        if (to == Label.TRASH) {
            change.trash = true;
            return change;
        }
        if (from == Label.TRASH) {
            change.untrash = true;
        }
        if (to == Label.SPAM) {
            change.to_add.add(Label.SPAM);
            change.to_remove.add(Label.INBOX);
            return change;
        }
        if (from == Label.SPAM) {
            change.to_remove.add(Label.SPAM);
            if (to == Label.ALL_MAIL) {
                return change;
            }
        }
        if (to != Label.ALL_MAIL) {
            change.to_add.add(to);
        }
        if (from != null && is_removable(from)) {
            change.to_remove.add(from);
        }
        return change;
    }

    /** Determines if a label can be removed from a message. */
    internal static bool is_removable(string label) {
        return (
            label != Label.ALL_MAIL &&
            label != Label.SENT &&
            label != Label.DRAFT &&
            label != Label.TRASH &&
            label != Label.SPAM
        );
    }

    //
    // FolderSupport.Remove
    //

    /** {@inheritDoc} */
    public virtual async void remove_email_async(Gee.Collection<Geary.EmailIdentifier> email_ids,
                                                 GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("remove_email_async");
        yield this._account.synchronizer.delete_messages(
            check_ids(email_ids), cancellable
        );
    }

    //
    // Notifications from the synchroniser
    //

    /** Updates the folder's counts from the local store. */
    internal async void update_counts(GLib.Cancellable? cancellable) {
        try {
            int total = yield this.local_folder.get_email_count_async(
                ImapDB.Folder.ListFlags.NONE, cancellable
            );
            this._properties.set_total(total);
        } catch (GLib.Error err) {
            debug("Unable to update count: %s", err.message);
        }
        refresh_unread();
    }

    /**
     * Sets the folder's unread count as reported by Gmail.
     *
     * Later local changes are applied on top of it until the next
     * update, so marking messages read updates the count at once.
     */
    internal void set_remote_unread(int unread) {
        this.remote_unread = unread;
        this.remote_unread_local_base =
            this.local_folder.get_properties().email_unread;
        refresh_unread();
    }

    /**
     * Notes that a message already on the server is now stored locally.
     *
     * The count reported by Gmail includes it if it is unread, so it
     * must not be counted again.
     */
    internal void note_unread_stored() {
        if (this.remote_unread >= 0) {
            this.remote_unread_local_base++;
        }
    }

    private void refresh_unread() {
        int local = this.local_folder.get_properties().email_unread;
        this._properties.set_unread(
            (this.remote_unread < 0)
            ? local
            : int.max(0, this.remote_unread + local - this.remote_unread_local_base)
        );
    }

    internal void notify_remote_appended(Gee.Collection<EmailIdentifier> appended,
                                         Gee.Collection<EmailIdentifier> locally_appended) {
        notify_email_appended(appended);
        if (!locally_appended.is_empty) {
            notify_email_locally_appended(locally_appended);
        }
        notify_email_count_changed(
            this._properties.email_total, Geary.Folder.CountChangeReason.APPENDED
        );
    }

    internal void notify_remote_inserted(Gee.Collection<EmailIdentifier> inserted) {
        notify_email_inserted(inserted);
        notify_email_locally_inserted(inserted);
        notify_email_count_changed(
            this._properties.email_total, Geary.Folder.CountChangeReason.INSERTED
        );
    }

    internal void notify_remote_removed(Gee.Collection<EmailIdentifier> removed) {
        notify_email_removed(removed);
        notify_email_count_changed(
            this._properties.email_total, Geary.Folder.CountChangeReason.REMOVED
        );
    }

    internal void notify_remote_flags_changed(Gee.Map<EmailIdentifier,EmailFlags> changed) {
        notify_email_flags_changed(changed);
    }

    internal void notify_online_changed() {
        if (this.open_count > 0 && this._account.is_online) {
            notify_opened(Geary.Folder.OpenState.REMOTE, this._properties.email_total);
        }
    }

    internal void set_has_children(bool has_children) {
        this._properties.set_has_children(has_children);
    }

    protected async Geary.Revokable? apply_revokable(Gee.Collection<Geary.EmailIdentifier> ids,
                                                     LabelChange change,
                                                     GLib.Cancellable? cancellable)
        throws GLib.Error {
        var checked = check_ids(ids);
        if (change.trash) {
            // Undoing that needs to know where the messages were
            return yield this._account.synchronizer.change_labels(
                checked, change, cancellable
            );
        }
        yield this._account.synchronizer.apply_change(checked, change, cancellable);
        return new LabelRevokable(this._account.synchronizer, checked, change);
    }

    protected Folder get_api_folder(Geary.FolderPath path) throws GLib.Error {
        Folder? folder = this._account.get_folder(path) as Folder;
        if (folder == null || folder.label_id == null) {
            throw new EngineError.NOT_FOUND(
                "Not a Gmail label folder: %s", path.to_string()
            );
        }
        return folder;
    }

    private void check_open(string method) throws EngineError {
        if (this.open_count == 0) {
            throw new EngineError.OPEN_REQUIRED(
                "%s failed: folder %s is not open", method, to_string()
            );
        }
    }

    private ImapDB.EmailIdentifier check_id(Geary.EmailIdentifier id)
        throws EngineError {
        var imapdb = id as ImapDB.EmailIdentifier;
        if (imapdb == null) {
            throw new EngineError.BAD_PARAMETERS(
                "Not a Gmail API email: %s", id.to_string()
            );
        }
        return imapdb;
    }

    private Gee.Collection<ImapDB.EmailIdentifier> check_ids(
        Gee.Collection<Geary.EmailIdentifier> ids
    ) throws EngineError {
        var checked = new Gee.ArrayList<ImapDB.EmailIdentifier>();
        foreach (var id in ids) {
            checked.add(check_id(id));
        }
        return checked;
    }

    private void on_local_unread_changed() {
        refresh_unread();
    }

    private void on_email_complete(Gee.Collection<Geary.EmailIdentifier> ids) {
        notify_email_locally_complete(ids);
    }

}


/**
 * A folder that supports archiving, by removing its label.
 */
internal class Geary.GmailApi.LabelFolder : Folder, FolderSupport.Archive {

    public LabelFolder(GmailApi.Account account,
                       ImapDB.Folder local_folder,
                       string label_id,
                       Geary.Folder.SpecialUse use) {
        base(account, local_folder, label_id, use);
    }

    /** {@inheritDoc} */
    public async Geary.Revokable? archive_email_async(Gee.Collection<Geary.EmailIdentifier> email_ids,
                                                      GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        var change = new LabelChange.add_remove(null, this.label_id);
        return yield apply_revokable(email_ids, change, cancellable);
    }

}


/**
 * The Drafts folder, which supports saving drafts on the server.
 */
internal class Geary.GmailApi.DraftsFolder : Folder, FolderSupport.Create {

    public DraftsFolder(GmailApi.Account account, ImapDB.Folder local_folder) {
        base(account, local_folder, Label.DRAFT, DRAFTS);
    }

    /** {@inheritDoc} */
    public async Geary.EmailIdentifier? create_email_async(RFC822.Message rfc822,
                                                           Geary.EmailFlags? flags,
                                                           GLib.DateTime? date_received,
                                                           GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield ((GmailApi.Account) this.account).synchronizer.create_draft(
            rfc822, this, cancellable
        );
    }

    /** {@inheritDoc} */
    public override async void remove_email_async(Gee.Collection<Geary.EmailIdentifier> email_ids,
                                                  GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        var checked = new Gee.ArrayList<Geary.EmailIdentifier>();
        checked.add_all(email_ids);
        yield ((GmailApi.Account) this.account).synchronizer.delete_drafts(
            checked, cancellable
        );
    }

}


/**
 * The Spam and Trash folders, which support being emptied.
 */
internal class Geary.GmailApi.SpamTrashFolder : Folder, FolderSupport.Empty {

    public SpamTrashFolder(GmailApi.Account account,
                           ImapDB.Folder local_folder,
                           string label_id,
                           Geary.Folder.SpecialUse use) {
        base(account, local_folder, label_id, use);
    }

    /** {@inheritDoc} */
    public async void empty_folder_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        Gee.Map<int64?,Imap.UID> all = yield this.local_folder.list_message_ids_async(
            cancellable
        );
        var ids = new Gee.ArrayList<Geary.EmailIdentifier>();
        foreach (var entry in all.entries) {
            ids.add(new ImapDB.EmailIdentifier(entry.key, entry.value));
        }
        if (!ids.is_empty) {
            yield ((GmailApi.Account) this.account).synchronizer.delete_messages(
                ids, cancellable
            );
        }
    }

}


/**
 * Undoes a label change.
 */
internal class Geary.GmailApi.LabelRevokable : Geary.Revokable {

    /** Time after which the change is committed if not done already. */
    internal const int COMMIT_TIMEOUT_SEC = 60;

    private weak Synchronizer synchronizer;
    private Gee.Collection<EmailIdentifier> ids;
    private LabelChange change;
    private bool is_committed;


    public LabelRevokable(Synchronizer synchronizer,
                          Gee.Collection<EmailIdentifier> ids,
                          LabelChange change,
                          bool is_committed = false) {
        base(is_committed ? 0 : COMMIT_TIMEOUT_SEC);
        this.is_committed = is_committed;
        this.synchronizer = synchronizer;
        this.ids = ids;
        this.change = change;
    }

    protected override async void internal_revoke_async(GLib.Cancellable? cancellable)
        throws GLib.Error {
        yield this.synchronizer.apply_change(
            this.ids, this.change.inverse(), cancellable
        );
        set_invalid();
        notify_revoked();
    }

    protected override async void internal_commit_async(GLib.Cancellable? cancellable)
        throws GLib.Error {
        // Already applied. The client commits as soon as a command was
        // executed, so offer another one or it could never be undone.
        set_invalid();
        Synchronizer? synchronizer = this.synchronizer;
        notify_committed(
            synchronizer != null && !this.is_committed
            ? new LabelRevokable(synchronizer, this.ids, this.change, true)
            : null
        );
    }

}


/**
 * Undoes a change to labels made by {@link Synchronizer.change_labels}.
 *
 * Unlike {@link LabelRevokable}, this restores the labels that each
 * message had, rather than applying the opposite of the change to all.
 */
internal class Geary.GmailApi.RestoreLabelsRevokable : Geary.Revokable {

    private weak Synchronizer? synchronizer;
    private Gee.Map<EmailIdentifier,Gee.Set<string>> old_labels;
    private LabelChange change;
    private bool is_committed;


    public RestoreLabelsRevokable(Synchronizer synchronizer,
                                  Gee.Map<EmailIdentifier,Gee.Set<string>> old_labels,
                                  LabelChange change,
                                  bool is_committed = false) {
        base(is_committed ? 0 : LabelRevokable.COMMIT_TIMEOUT_SEC);
        this.is_committed = is_committed;
        this.synchronizer = synchronizer;
        this.old_labels = old_labels;
        this.change = change;
    }

    protected override async void internal_revoke_async(GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (this.synchronizer == null) {
            set_invalid();
            throw new EngineError.ALREADY_CLOSED("Account has been closed");
        }
        yield this.synchronizer.restore_labels(
            this.old_labels, this.change, cancellable
        );
        set_invalid();
        notify_revoked();
    }

    protected override async void internal_commit_async(GLib.Cancellable? cancellable)
        throws GLib.Error {
        // Already applied, but as for LabelRevokable it must still be
        // possible to undo it after the client has committed it
        set_invalid();
        Synchronizer? synchronizer = this.synchronizer;
        notify_committed(
            synchronizer != null && !this.is_committed
            ? new RestoreLabelsRevokable(
                synchronizer, this.old_labels, this.change, true
            )
            : null
        );
    }

}
