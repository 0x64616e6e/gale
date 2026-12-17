/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A view of the inbox showing messages in a single category.
 *
 * This has no local folder of its own. Messages are selected from the
 * inbox's local folder by their stored labels, and signals are
 * derived from changes to messages' labels, since a message may enter
 * or leave a category without entering or leaving the inbox.
 */
internal class Geary.GmailApi.CategoryFolder : Geary.InboxCategoryFolder,
    FolderSupport.Archive, FolderSupport.Copy, FolderSupport.Mark,
    FolderSupport.Move, FolderSupport.Remove {


    /** {@inheritDoc} */
    public override Geary.Account account { get { return this._account; } }
    private weak GmailApi.Account _account;

    /** {@inheritDoc} */
    public override InboxCategory category { get { return this._category; } }
    private InboxCategory _category;

    /** {@inheritDoc} */
    public override Geary.Folder inbox { get { return this._inbox; } }
    private LabelFolder _inbox;

    /** {@inheritDoc} */
    public override Geary.FolderProperties properties {
        get { return this._properties; }
    }
    private GmailApi.FolderProperties _properties =
        new GmailApi.FolderProperties(0, 0, true);

    /** {@inheritDoc} */
    public override FolderPath path { get { return this._path; } }
    private FolderPath _path;

    /** {@inheritDoc} */
    public override Geary.Folder.SpecialUse used_as { get { return INBOX; } }

    /** {@inheritDoc} */
    public override ProgressMonitor opening_monitor {
        get { return this._opening_monitor; }
    }
    private SimpleProgressMonitor _opening_monitor =
        new SimpleProgressMonitor(ProgressType.ACTIVITY);

    /** {@inheritDoc} */
    public override bool may_have_older_email {
        get { return this._account.may_have_older(this.older); }
    }

    private Store store;
    private OlderMail older;
    private int open_count = 0;
    private Nonblocking.Semaphore closed_semaphore = new Nonblocking.Semaphore();


    public CategoryFolder(GmailApi.Account account,
                          Store store,
                          LabelFolder inbox,
                          InboxCategory category) {
        this._account = account;
        this.store = store;
        this._inbox = inbox;
        this._category = category;
        // Gmail does not allow labels to be nested in system labels,
        // so this can't be the path of an actual folder
        this._path = inbox.path.get_child(
            Labels.label_for_category(category) ?? "CATEGORY_PRIMARY"
        );
        this.older = new OlderMail(inbox, category);
        this.closed_semaphore.blind_notify();
    }

    /** {@inheritDoc} */
    public override Geary.Folder.OpenState get_open_state() {
        return (this.open_count == 0) ? Geary.Folder.OpenState.CLOSED
            : this._inbox.get_open_state();
    }

    /** {@inheritDoc} */
    public override async bool open_async(Geary.Folder.OpenFlags open_flags,
                                          GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        if (this.open_count++ > 0) {
            return false;
        }
        this.closed_semaphore.reset();
        this.older = new OlderMail(this._inbox, this._category);
        try {
            yield this._inbox.open_async(open_flags, cancellable);
        } catch (GLib.Error err) {
            this.open_count--;
            this.closed_semaphore.blind_notify();
            throw err;
        }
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
        try {
            yield this._inbox.close_async(cancellable);
        } finally {
            notify_closed(Geary.Folder.CloseReason.LOCAL_CLOSE);
            notify_closed(Geary.Folder.CloseReason.FOLDER_CLOSED);
            this.closed_semaphore.blind_notify();
        }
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
        yield this._inbox.synchronise_remote(cancellable);
    }

    /** {@inheritDoc} */
    public override async Gee.Collection<Geary.EmailIdentifier> contains_identifiers(
        Gee.Collection<Geary.EmailIdentifier> ids,
        GLib.Cancellable? cancellable = null
    ) throws GLib.Error {
        var by_message_id = new Gee.HashMap<int64?,Geary.EmailIdentifier>(
            Collection.int64_hash_func, Collection.int64_equal_func
        );
        foreach (var id in ids) {
            var imapdb = id as ImapDB.EmailIdentifier;
            if (imapdb != null) {
                by_message_id.set(imapdb.message_id, id);
            }
        }
        var contained = new Gee.ArrayList<Geary.EmailIdentifier>();
        var found = yield this.store.filter_in_category(
            this._inbox.local_folder.get_folder_id(),
            this._category,
            by_message_id.keys,
            cancellable
        );
        foreach (int64? message_id in found) {
            contained.add(by_message_id.get(message_id));
        }
        return contained;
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

        Imap.UID? start = null;
        if (initial_id != null) {
            var imapdb = initial_id as ImapDB.EmailIdentifier;
            if (imapdb == null) {
                throw new EngineError.BAD_PARAMETERS(
                    "Not a Gmail API email: %s", initial_id.to_string()
                );
            }
            // The id may be from another folder, where its UID can be
            // different
            var in_inbox = yield this._inbox.local_folder.get_ids_for_message_async(
                imapdb.message_id, cancellable
            );
            start = (in_inbox != null && !in_inbox.is_empty)
                ? Geary.Collection.first(in_inbox).uid
                : imapdb.uid;
            if (start == null) {
                throw new EngineError.NOT_FOUND(
                    "Email %s not in the inbox", initial_id.to_string()
                );
            }
            if (!flags.is_including_id()) {
                start = flags.is_oldest_to_newest()
                    ? start.next(false) : start.previous(false);
                if (!start.is_valid()) {
                    return null;
                }
            }
        }

        var ids = yield list_ids(start, count, flags, cancellable);
        // Only once, see Folder.list_email_by_id_async()
        if (ids.size < count &&
            !flags.is_local_only() &&
            flags.is_newest_to_oldest() &&
            this._account.is_online &&
            (yield this._account.synchronizer.try_fetch_older(
                this.older, count - ids.size, cancellable
            ))) {
            ids = yield list_ids(start, count, flags, cancellable);
        }
        return yield list_from_inbox(ids, required_fields, flags, cancellable);
    }

    /** {@inheritDoc} */
    public override async Gee.List<Geary.Email>?
        list_email_by_sparse_id_async(Gee.Collection<Geary.EmailIdentifier> ids,
                                      Geary.Email.Field required_fields,
                                      Geary.Folder.ListFlags flags,
                                      GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("list_email_by_sparse_id_async");
        return yield list_from_inbox(
            yield contains_identifiers(ids, cancellable),
            required_fields, flags, cancellable
        );
    }

    /** {@inheritDoc} */
    public override async Geary.Email fetch_email_async(Geary.EmailIdentifier id,
                                                        Geary.Email.Field required_fields,
                                                        Geary.Folder.ListFlags flags,
                                                        GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        check_open("fetch_email_async");
        return yield this._inbox.fetch_email_async(
            id, required_fields, flags, cancellable
        );
    }

    /** {@inheritDoc} */
    public override void set_used_as_custom(bool enabled)
        throws EngineError.UNSUPPORTED {
        this._inbox.set_used_as_custom(enabled);
    }

    /** {@inheritDoc} */
    public async Geary.Revokable? archive_email_async(Gee.Collection<Geary.EmailIdentifier> email_ids,
                                                      GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield this._inbox.archive_email_async(email_ids, cancellable);
    }

    /** {@inheritDoc} */
    public async void copy_email_async(Gee.Collection<Geary.EmailIdentifier> to_copy,
                                       Geary.FolderPath destination,
                                       GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        yield this._inbox.copy_email_async(to_copy, destination, cancellable);
    }

    /** {@inheritDoc} */
    public async void mark_email_async(Gee.Collection<Geary.EmailIdentifier> to_mark,
                                       Geary.EmailFlags? flags_to_add,
                                       Geary.EmailFlags? flags_to_remove,
                                       GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        yield this._inbox.mark_email_async(
            to_mark, flags_to_add, flags_to_remove, cancellable
        );
    }

    /** {@inheritDoc} */
    public async Geary.Revokable? move_email_async(Gee.Collection<Geary.EmailIdentifier> to_move,
                                                   Geary.FolderPath destination,
                                                   GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield this._inbox.move_email_async(
            to_move, destination, cancellable
        );
    }

    /** {@inheritDoc} */
    public async void remove_email_async(Gee.Collection<Geary.EmailIdentifier> email_ids,
                                         GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        yield this._inbox.remove_email_async(email_ids, cancellable);
    }

    //
    // Notifications from the account
    //

    internal void set_counts(int total, int unread) {
        this._properties.set_total(total);
        this._properties.set_unread(unread);
    }

    /** Lets any fetching of older mail that failed be tried again. */
    internal void retry_older() {
        if (this.older.has_failed) {
            this.older.has_failed = false;
            notify_property("may-have-older-email");
        }
    }

    internal void notify_online_changed() {
        if (this.open_count > 0 && this._account.is_online) {
            notify_opened(
                Geary.Folder.OpenState.REMOTE, this._properties.email_total
            );
        }
    }

    /** Fires signals for messages in, entering or leaving this category. */
    internal async void labels_changed(Gee.Collection<LabelsChanged> changes,
                                       GLib.Cancellable? cancellable)
        throws GLib.Error {
        var appended = new Gee.ArrayList<Geary.EmailIdentifier>();
        var inserted = new Gee.ArrayList<Geary.EmailIdentifier>();
        var removed = new Gee.ArrayList<Geary.EmailIdentifier>();
        var flags = new Gee.HashMap<Geary.EmailIdentifier,Geary.EmailFlags>();
        foreach (var change in changes) {
            bool was_here = (
                change.before != null &&
                Labels.is_in_category(change.before, this._category)
            );
            bool is_here = (
                change.after != null &&
                Labels.is_in_category(change.after, this._category)
            );
            if (was_here == is_here) {
                if (is_here) {
                    var after = Labels.flags_for(change.after);
                    if (!after.equal_to(Labels.flags_for(change.before))) {
                        flags.set(
                            new ImapDB.EmailIdentifier(change.message_id, null),
                            after
                        );
                    }
                }
                continue;
            }
            ImapDB.EmailIdentifier? id = change.inbox_id;
            if (id == null) {
                // Still in the inbox, since only its category changed
                var ids = yield this._inbox.local_folder.get_ids_for_message_async(
                    change.message_id, cancellable
                );
                if (ids != null) {
                    id = Geary.Collection.first(ids);
                    change.inbox_id = id;
                }
            }
            if (id != null) {
                if (was_here) {
                    removed.add(id);
                } else if (change.is_new) {
                    appended.add(id);
                } else {
                    inserted.add(id);
                }
            }
        }

        int total = this._properties.email_total;
        if (!removed.is_empty) {
            notify_email_removed(removed);
            notify_email_count_changed(total, REMOVED);
        }
        if (!inserted.is_empty) {
            notify_email_inserted(inserted);
            notify_email_locally_inserted(inserted);
            notify_email_count_changed(total, INSERTED);
        }
        if (!appended.is_empty) {
            notify_email_appended(appended);
            notify_email_locally_appended(appended);
            notify_email_count_changed(total, APPENDED);
        }
        if (!flags.is_empty) {
            notify_email_flags_changed(flags);
        }
    }

    private async Gee.List<ImapDB.EmailIdentifier> list_ids(Imap.UID? start,
                                                            int count,
                                                            Geary.Folder.ListFlags flags,
                                                            GLib.Cancellable? cancellable)
        throws GLib.Error {
        return yield this.store.list_in_category(
            this._inbox.local_folder.get_folder_id(),
            this._category,
            start,
            count,
            flags.is_oldest_to_newest(),
            cancellable
        );
    }

    /** Lists email by id, in the same order as a folder would. */
    private async Gee.List<Geary.Email>? list_from_inbox(Gee.Collection<Geary.EmailIdentifier> ids,
                                                         Geary.Email.Field required_fields,
                                                         Geary.Folder.ListFlags flags,
                                                         GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (ids.is_empty) {
            return null;
        }
        Gee.List<Geary.Email>? list = yield this._inbox.list_email_by_sparse_id_async(
            ids, required_fields, flags, cancellable
        );
        if (list != null) {
            bool ascending = flags.is_oldest_to_newest();
            list.sort((a, b) => {
                int cmp = a.id.natural_sort_comparator(b.id);
                return ascending ? cmp : -cmp;
            });
        }
        return list;
    }

    private void check_open(string method) throws EngineError {
        if (this.open_count == 0) {
            throw new EngineError.OPEN_REQUIRED(
                "%s failed: folder %s is not open", method, to_string()
            );
        }
    }

}
