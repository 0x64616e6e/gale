/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A change to the labels of a set of messages.
 */
internal class Geary.GmailApi.LabelChange : BaseObject {

    public Gee.Set<string> to_add { get; private set; default = new Gee.HashSet<string>(); }
    public Gee.Set<string> to_remove { get; private set; default = new Gee.HashSet<string>(); }

    /** Moves the messages to Trash using `messages.trash`. */
    public bool trash { get; set; default = false; }

    /** Restores the messages from Trash using `messages.untrash`. */
    public bool untrash { get; set; default = false; }

    public bool is_empty {
        get {
            return this.to_add.is_empty && this.to_remove.is_empty &&
                !this.trash && !this.untrash;
        }
    }

    public LabelChange() {
    }

    public LabelChange.add_remove(string? add, string? remove) {
        if (add != null) {
            this.to_add.add(add);
        }
        if (remove != null) {
            this.to_remove.add(remove);
        }
    }

    /** Returns the change that undoes this one. */
    public LabelChange inverse() {
        var inverse = new LabelChange();
        inverse.to_add.add_all(this.to_remove);
        inverse.to_remove.add_all(this.to_add);
        inverse.trash = this.untrash;
        inverse.untrash = this.trash;
        return inverse;
    }

    /** Returns a message's labels after applying this change. */
    public Gee.Set<string> apply(Gee.Collection<string> labels) {
        var result = new Gee.HashSet<string>();
        result.add_all(labels);
        if (this.trash) {
            result.remove(Label.SPAM);
            result.add(Label.TRASH);
        }
        if (this.untrash) {
            result.remove(Label.TRASH);
        }
        result.remove_all(this.to_remove);
        result.add_all(this.to_add);
        return result;
    }

    public string to_string() {
        return "+[%s] -[%s]%s%s".printf(
            string.joinv(",", this.to_add.to_array()),
            string.joinv(",", this.to_remove.to_array()),
            this.trash ? " trash" : "",
            this.untrash ? " untrash" : ""
        );
    }

}


/**
 * Accumulates folder changes so signals can be fired in batches.
 */
internal class Geary.GmailApi.ChangeSet : BaseObject {

    private class FolderChanges {
        public Gee.List<EmailIdentifier> appended = new Gee.ArrayList<EmailIdentifier>();
        public Gee.List<EmailIdentifier> locally_appended = new Gee.ArrayList<EmailIdentifier>();
        public Gee.List<EmailIdentifier> inserted = new Gee.ArrayList<EmailIdentifier>();
        public Gee.List<EmailIdentifier> removed = new Gee.ArrayList<EmailIdentifier>();
        public Gee.Map<EmailIdentifier,EmailFlags> flags =
            new Gee.HashMap<EmailIdentifier,EmailFlags>();
    }

    private Gee.Map<Folder,FolderChanges> changes =
        new Gee.HashMap<Folder,FolderChanges>();


    public void added(Folder folder, ImapDB.EmailIdentifier id, bool is_new) {
        var changes = get_changes(folder);
        if (is_new) {
            changes.appended.add(id);
            changes.locally_appended.add(id);
        } else {
            changes.inserted.add(id);
        }
    }

    public void removed(Folder folder, ImapDB.EmailIdentifier id) {
        get_changes(folder).removed.add(id);
    }

    public void flags_changed(Folder folder,
                              ImapDB.EmailIdentifier id,
                              EmailFlags flags) {
        get_changes(folder).flags.set(id, flags);
    }

    /** Fires signals for all accumulated changes. */
    public async void flush(GLib.Cancellable? cancellable) {
        var all = this.changes;
        this.changes = new Gee.HashMap<Folder,FolderChanges>();
        foreach (var entry in all.entries) {
            Folder folder = entry.key;
            FolderChanges changes = entry.value;
            yield folder.update_counts(cancellable);
            if (!changes.removed.is_empty) {
                folder.notify_remote_removed(changes.removed);
            }
            if (!changes.inserted.is_empty) {
                folder.notify_remote_inserted(changes.inserted);
            }
            if (!changes.appended.is_empty) {
                folder.notify_remote_appended(
                    changes.appended, changes.locally_appended
                );
            }
            if (!changes.flags.is_empty) {
                folder.notify_remote_flags_changed(changes.flags);
            }
        }
    }

    private FolderChanges get_changes(Folder folder) {
        FolderChanges? changes = this.changes.get(folder);
        if (changes == null) {
            changes = new FolderChanges();
            this.changes.set(folder, changes);
        }
        return changes;
    }

}


/**
 * Synchronises the local store with the Gmail API.
 *
 * Sync is account-wide: a full sync lists message ids per label
 * within the account's download window and reconciles the local
 * store with them, and an incremental sync applies changes since
 * the last sync using `users.history.list`. Local changes are
 * applied to the local store first, then sent to the server.
 *
 * All operations that modify the local store are serialised.
 */
internal class Geary.GmailApi.Synchronizer : BaseObject, Logging.Source {

    /** Interval between incremental syncs while online. */
    public const uint POLL_INTERVAL_SEC = 60;

    /**
     * Interval between incremental syncs while the user is active.
     *
     * A poll that finds nothing costs one `users.history.list`
     * request (2 quota units) and no local writes.
     */
    public const uint ACTIVE_POLL_INTERVAL_SEC = 10;

    /** Longest interval between polls after repeated failures. */
    public const uint MAX_POLL_INTERVAL_SEC = 5 * 60;

    /** Minimum time between syncs started by the user becoming active. */
    private const int64 MIN_ACTIVE_SYNC_GAP_SEC = 5;

    /** Minimum gap before an active sync, in microseconds; for tests. */
    internal int64 min_active_sync_gap =
        MIN_ACTIVE_SYNC_GAP_SEC * GLib.TimeSpan.SECOND;
    /** Number of syncs that failed in a row. */
    internal int consecutive_failures = 0;

    /** Delay before syncing after a local change. */
    private const uint SYNC_SOON_MS = 1500;

    /** Number of messages fetched and stored per batch. */
    private const int FETCH_CHUNK = 40;

    /** Maximum number of changed messages handled incrementally. */
    private const int MAX_INCREMENTAL_CHANGES = 1000;

    /** Max ids per batchModify / batchDelete. */
    private const int BATCH_LIMIT = 1000;


    /** {@inheritDoc} */
    public override string logging_domain {
        get { return LOGGING_DOMAIN; }
    }

    /** {@inheritDoc} */
    public Logging.Source? logging_parent {
        owned get { return (Logging.Source?) this._logging_parent.get(); }
    }
    private GLib.WeakRef _logging_parent = GLib.WeakRef(null);

    /** Fired when a sync completes successfully. */
    public signal void synced();

    /** Label counts are refreshed at least this often while syncing. */
    private const int64 COUNTS_MAX_AGE_SEC = 10 * 60;
    private int64 counts_updated = 0;
    /** Labels whose counts may have changed since they were fetched. */
    private Gee.Set<string> dirty_labels = new Gee.HashSet<string>();
    private bool user_active = false;
    private int64 last_sync_started = 0;
    private bool progress_started = false;
    private bool sender_name_checked = false;

    /** Fired when a sync fails. */
    public signal void sync_failed(GLib.Error err);

    private weak Account account;
    private RestClient client;
    private Store store;
    private Nonblocking.Mutex lock = new Nonblocking.Mutex();
    private TimeoutManager poll_timer;
    private TimeoutManager soon_timer;
    private GLib.Cancellable? running = null;
    private bool sync_in_progress = false;
    private bool sync_requested = false;
    private Gee.List<Nonblocking.Semaphore> sync_waiters =
        new Gee.LinkedList<Nonblocking.Semaphore>();
    private GLib.Error? last_sync_error = null;
    private Gee.List<SourceFuncHolder> idle_waiters =
        new Gee.LinkedList<SourceFuncHolder>();

    private class SourceFuncHolder {
        public SourceFunc callback;
        public SourceFuncHolder(owned SourceFunc callback) {
            this.callback = (owned) callback;
        }
    }


    public Synchronizer(Account account, RestClient client, Store store) {
        this.account = account;
        this._logging_parent.set(account);
        this.client = client;
        this.store = store;
        // Rescheduled after each sync, so polls never overlap
        this.poll_timer = new TimeoutManager.seconds(
            POLL_INTERVAL_SEC, (t) => { this.run_sync.begin(); }
        );
        this.soon_timer = new TimeoutManager.milliseconds(
            SYNC_SOON_MS, (t) => { this.run_sync.begin(); }
        );
    }

    /** Determines if background sync is running. */
    public bool is_running {
        get { return this.running != null; }
    }

    /** Starts background syncing. */
    public void start() {
        if (this.running == null) {
            debug("Starting background sync");
            this.running = new GLib.Cancellable();
            this.poll_timer.start();
            this.run_sync.begin();
        }
    }

    /** Stops background syncing, cancelling any sync in progress. */
    public void stop() {
        if (this.running != null) {
            debug("Stopping background sync");
            this.running.cancel();
            this.running = null;
            this.poll_timer.reset();
            this.soon_timer.reset();
        }
    }

    /**
     * Stops background syncing and waits for any sync in progress.
     *
     * This must be called before the account is closed so no sync
     * outlives it.
     */
    public async void stop_and_wait() {
        stop();
        while (this.sync_in_progress) {
            this.idle_waiters.add(new SourceFuncHolder(stop_and_wait.callback));
            yield;
        }
    }

    /** The current interval between polls, in seconds. */
    public uint poll_interval {
        get {
            uint interval = this.user_active
                ? ACTIVE_POLL_INTERVAL_SEC
                : POLL_INTERVAL_SEC;
            // Back off after failures: 2x, 4x, ... up to the maximum
            for (int i = 0; i < this.consecutive_failures &&
                     interval < MAX_POLL_INTERVAL_SEC; i++) {
                interval *= 2;
            }
            return uint.min(interval, MAX_POLL_INTERVAL_SEC);
        }
    }

    /**
     * Sets whether the user is looking at mail.
     *
     * While active, the account is polled every {@link
     * ACTIVE_POLL_INTERVAL_SEC} seconds rather than {@link
     * POLL_INTERVAL_SEC}, and becoming active syncs at once, unless
     * a sync started very recently.
     */
    public void set_user_active(bool active) {
        if (this.user_active == active) {
            return;
        }
        this.user_active = active;
        if (this.running == null) {
            return;
        }
        int64 since = GLib.get_monotonic_time() - this.last_sync_started;
        if (active && since >= this.min_active_sync_gap) {
            sync_soon();
        } else if (!this.sync_in_progress) {
            schedule_poll();
        }
    }

    /** Schedules a sync to happen soon. */
    public void sync_soon() {
        if (this.running != null && !this.soon_timer.is_running) {
            this.soon_timer.start();
        }
    }

    /**
     * Performs a sync now and waits for it to complete.
     *
     * If a sync is already in progress, waits for that and a
     * subsequent sync to complete.
     */
    public async void sync_now(GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (this.running == null) {
            throw new EngineError.SERVER_UNAVAILABLE("Account is offline");
        }
        var waiter = new Nonblocking.Semaphore(cancellable);
        this.sync_waiters.add(waiter);
        this.run_sync.begin();
        yield waiter.wait_async(cancellable);
        if (this.last_sync_error != null) {
            throw this.last_sync_error;
        }
    }

    /** {@inheritDoc} */
    public Logging.State to_logging_state() {
        return new Logging.State(
            this, "running: %s, in_progress: %s, active: %s, poll: %us",
            (this.running != null).to_string(),
            this.sync_in_progress.to_string(),
            this.user_active.to_string(),
            this.poll_interval
        );
    }

    private async void run_sync() {
        if (this.running == null) {
            return;
        }
        if (this.sync_in_progress) {
            this.sync_requested = true;
            return;
        }
        this.sync_in_progress = true;
        this.soon_timer.reset();
        this.poll_timer.reset();
        GLib.Cancellable cancellable = this.running;
        do {
            this.last_sync_started = GLib.get_monotonic_time();
            this.sync_requested = false;
            var waiters = this.sync_waiters;
            this.sync_waiters = new Gee.LinkedList<Nonblocking.Semaphore>();
            GLib.Error? sync_err = null;
            try {
                yield sync_locked(cancellable);
            } catch (GLib.Error err) {
                sync_err = err;
            }
            if (this.progress_started) {
                this.progress_started = false;
                this.account.background_progress.notify_finish();
            }
            this.last_sync_error = sync_err;
            if (sync_err == null) {
                this.consecutive_failures = 0;
                synced();
            } else if (!(sync_err is GLib.IOError.CANCELLED)) {
                debug("Sync failed: %s", sync_err.message);
                this.consecutive_failures++;
                sync_failed(sync_err);
            }
            foreach (var waiter in waiters) {
                waiter.blind_notify();
            }
        } while (this.sync_requested && !cancellable.is_cancelled());
        this.sync_in_progress = false;
        if (this.running != null && !this.soon_timer.is_running) {
            if (this.running != cancellable) {
                // Restarted while syncing, e.g. after resuming from
                // suspend, so sync again now
                sync_soon();
            } else {
                schedule_poll();
            }
        }
        var waiting = this.idle_waiters.to_array();
        this.idle_waiters.clear();
        foreach (var holder in waiting) {
            GLib.Idle.add((owned) holder.callback);
        }
    }

    private void schedule_poll() {
        this.poll_timer.interval = this.poll_interval;
        this.poll_timer.start();
    }

    /**
     * Shows background progress for the current sync.
     *
     * Only syncs that do work show progress, so frequent polls that
     * find nothing do not animate the UI.
     */
    private void begin_progress() {
        if (!this.progress_started) {
            this.progress_started = true;
            this.account.background_progress.notify_start();
        }
    }

    private async void sync_locked(GLib.Cancellable? cancellable)
        throws GLib.Error {
        string? history = yield this.store.get_state(
            Store.HISTORY_ID, cancellable
        );
        string? window = yield this.store.get_state(
            Store.SYNC_WINDOW, cancellable
        );
        bool full = (
            history == null ||
            window != this.account.information.prefetch_period_days.to_string()
        );
        if (!full) {
            try {
                yield incremental_sync(int64.parse(history), cancellable);
            } catch (ApiError.NOT_FOUND err) {
                debug("History %s expired, doing a full sync", history);
                full = true;
            } catch (ApiError.BAD_REQUEST err) {
                debug("History request rejected (%s), doing a full sync",
                      err.message);
                full = true;
            }
        }
        if (full) {
            begin_progress();
            yield full_sync(cancellable);
        }

        int64 now = GLib.get_monotonic_time();
        if (full ||
            now - this.counts_updated > COUNTS_MAX_AGE_SEC * GLib.TimeSpan.SECOND) {
            this.dirty_labels.clear();
            yield update_label_counts(null, cancellable);
            this.counts_updated = now;
        } else if (!this.dirty_labels.is_empty) {
            var dirty = this.dirty_labels;
            this.dirty_labels = new Gee.HashSet<string>();
            yield update_label_counts(dirty, cancellable);
        }
        if (!this.sender_name_checked) {
            yield update_sender_name(cancellable);
        }
    }

    /**
     * Takes the account's sender name from Gmail.
     *
     * The display name of the primary send-as address is used. That
     * is often empty, in which case Gmail sends with the Google
     * account's name, which needs another scope to read, so the name
     * on the account's most recent sent mail is used instead. This
     * happens only when the account has no name yet, so a name the
     * user set is never replaced, and once per account; after that
     * the name is left to the user. Failures are not fatal.
     */
    private async void update_sender_name(GLib.Cancellable? cancellable)
        throws GLib.Error {
        string? checked = yield this.store.get_state(
            Store.SENDER_NAME_CHECKED, cancellable
        );
        if (checked != null) {
            this.sender_name_checked = true;
            return;
        }

        Json.Node? node = null;
        try {
            node = yield this.client.call(
                "GET", "settings/sendAs", null, null, cancellable
            );
        } catch (GLib.IOError.CANCELLED err) {
            throw err;
        } catch (GLib.Error err) {
            // Try again on the next sync
            debug("Unable to get send-as settings: %s", err.message);
            return;
        }

        Geary.AccountInformation info = this.account.information;
        string address = info.primary_mailbox.address;
        string? name = find_primary_send_as_name(node, address);
        if (name == null) {
            try {
                name = yield find_sent_mail_name(address, cancellable);
            } catch (GLib.IOError.CANCELLED err) {
                throw err;
            } catch (GLib.Error err) {
                debug("Unable to check sent mail for a sender name: %s",
                      err.message);
                return;
            }
        }
        if (name != null &&
            Geary.String.is_empty_or_whitespace(info.primary_mailbox.name)) {
            debug("Using the Gmail send-as display name as the sender name");
            info.replace_sender(
                0,
                new RFC822.MailboxAddress(name, info.primary_mailbox.address)
            );
            info.changed();
        }
        yield this.store.set_state(Store.SENDER_NAME_CHECKED, "1", cancellable);
        this.sender_name_checked = true;
    }

    /**
     * Returns the sender name on the account's most recent sent mail.
     *
     * Looks at the From header of up to ten of the newest messages
     * labelled SENT, returning the first non-empty display name used
     * with the given address.
     */
    private async string? find_sent_mail_name(string address,
                                               GLib.Cancellable? cancellable)
        throws GLib.Error {
        Json.Node? list = yield this.client.call(
            "GET", "messages",
            { "labelIds", Label.SENT, "maxResults", "10" },
            null, cancellable
        );
        if (list == null ||
            list.get_node_type() != Json.NodeType.OBJECT ||
            !list.get_object().has_member("messages")) {
            return null;
        }
        var ids = new Gee.ArrayList<string>();
        list.get_object().get_array_member("messages").foreach_element(
            (array, i, element) => {
                if (element.get_node_type() == Json.NodeType.OBJECT &&
                    element.get_object().has_member("id")) {
                    ids.add(element.get_object().get_string_member("id"));
                }
            }
        );
        foreach (string id in ids) {
            Json.Node? message = yield this.client.call(
                "GET", "messages/" + GLib.Uri.escape_string(id),
                { "format", "metadata", "metadataHeaders", "From" },
                null, cancellable
            );
            string? name = find_from_name(message, address);
            if (name != null) {
                return name;
            }
        }
        return null;
    }

    /**
     * Returns the From display name of a metadata-format message.
     *
     * Returns null unless the From address is the given address and
     * has a non-empty display name.
     */
    internal static string? find_from_name(Json.Node? message,
                                           string address) {
        if (message == null ||
            message.get_node_type() != Json.NodeType.OBJECT ||
            !message.get_object().has_member("payload")) {
            return null;
        }
        Json.Object payload = message.get_object().get_object_member("payload");
        if (payload == null || !payload.has_member("headers")) {
            return null;
        }
        string? from = null;
        payload.get_array_member("headers").foreach_element((array, i, element) => {
            if (element.get_node_type() == Json.NodeType.OBJECT) {
                Json.Object header = element.get_object();
                if (header.has_member("name") && header.has_member("value") &&
                    Geary.String.stri_equal(header.get_string_member("name"), "From")) {
                    from = header.get_string_member("value");
                }
            }
        });
        if (from == null) {
            return null;
        }
        try {
            var mailboxes = new RFC822.MailboxAddresses.from_rfc822_string(from);
            foreach (var mailbox in mailboxes) {
                if (mailbox.equal_normalized(address) &&
                    !Geary.String.is_empty_or_whitespace(mailbox.name)) {
                    return mailbox.name.strip();
                }
            }
        } catch (GLib.Error err) {
            GLib.debug("Unable to parse a sent message's From header: %s", err.message);
        }
        return null;
    }

    /**
     * Returns the display name of the primary send-as address.
     *
     * Falls back to the default send-as address, then to the one
     * matching the account's address. Returns null if none has a
     * non-empty display name.
     */
    internal static string? find_primary_send_as_name(Json.Node? node,
                                                      string account_address) {
        if (node == null || node.get_node_type() != Json.NodeType.OBJECT) {
            return null;
        }
        Json.Object root = node.get_object();
        if (!root.has_member("sendAs") ||
            root.get_member("sendAs").get_node_type() != Json.NodeType.ARRAY) {
            return null;
        }
        Json.Object? primary = null;
        Json.Object? default_as = null;
        Json.Object? matching = null;
        root.get_array_member("sendAs").foreach_element((array, i, element) => {
            if (element.get_node_type() != Json.NodeType.OBJECT) {
                return;
            }
            Json.Object entry = element.get_object();
            if (entry.has_member("isPrimary") &&
                entry.get_boolean_member("isPrimary")) {
                primary = entry;
            }
            if (entry.has_member("isDefault") &&
                entry.get_boolean_member("isDefault")) {
                default_as = entry;
            }
            if (entry.has_member("sendAsEmail") &&
                Geary.String.stri_equal(
                    entry.get_string_member("sendAsEmail"), account_address
                )) {
                matching = entry;
            }
        });
        foreach (Json.Object? entry in new Json.Object?[] { primary, default_as, matching }) {
            if (entry != null && entry.has_member("displayName")) {
                string name = entry.get_string_member("displayName").strip();
                if (name != "") {
                    return name;
                }
            }
        }
        return null;
    }

    /**
     * Fetches Gmail's own unread counts for all label folders.
     *
     * Only part of a label may be stored locally (the download
     * window), so local counts would understate unread mail compared
     * with Gmail. Failures are not fatal.
     */
    private async void update_label_counts(Gee.Set<string>? only,
                                           GLib.Cancellable? cancellable)
        throws GLib.Error {
        var folders = new Gee.ArrayList<Folder>();
        foreach (Folder folder in this.account.list_api_folders()) {
            if (folder.label_id != null && folder.label_id != Label.ALL_MAIL &&
                (only == null || folder.label_id in only)) {
                folders.add(folder);
            }
        }
        int pending = folders.size;
        if (pending == 0) {
            return;
        }
        foreach (Folder folder in folders) {
            this.client.call.begin(
                "GET", "labels/" + GLib.Uri.escape_string(folder.label_id),
                null, null, cancellable,
                (obj, res) => {
                    try {
                        Json.Node? node = this.client.call.end(res);
                        if (node != null &&
                            node.get_node_type() == Json.NodeType.OBJECT &&
                            node.get_object().has_member("messagesUnread")) {
                            folder.set_remote_unread(
                                (int) node.get_object().get_int_member("messagesUnread")
                            );
                        }
                    } catch (GLib.Error err) {
                        if (!(err is GLib.IOError.CANCELLED)) {
                            debug("Unable to get counts for %s: %s",
                                  folder.label_id, err.message);
                        }
                    }
                    pending--;
                    if (pending == 0) {
                        GLib.Idle.add(update_label_counts.callback);
                    }
                }
            );
        }
        yield;
    }

    //
    // Full sync
    //

    private async void full_sync(GLib.Cancellable? cancellable)
        throws GLib.Error {
        debug("Starting full sync");
        int64 start_history = yield get_profile_history_id(cancellable);

        yield sync_labels(cancellable);

        int days = this.account.information.prefetch_period_days;
        var now = new GLib.DateTime.now_utc();
        string? query = window_query(days, now);
        int64 window_start_ms = days < 0
            ? 0
            : now.add_days(-days).to_unix() * 1000;

        // Work out the significant labels of every message in the
        // window by listing each materialised label.
        Gee.Set<string> materialised = this.account.get_materialised_label_ids();
        var labels_by_id = new Gee.HashMap<string,Gee.Set<string>>();
        var seen = new Gee.HashSet<string>();

        foreach (string label in materialised) {
            Gee.Set<string> ids;
            if (label == Label.ALL_MAIL) {
                ids = yield list_ids(null, query, false, cancellable);
            } else {
                ids = yield list_ids(
                    label, query,
                    label == Label.SPAM || label == Label.TRASH,
                    cancellable
                );
            }
            seen.add_all(ids);
            if (label != Label.ALL_MAIL) {
                add_label_to(labels_by_id, ids, label);
            }
        }
        foreach (string label in new string[] { Label.UNREAD, Label.STARRED, Label.DRAFT }) {
            if (!(label in materialised)) {
                var ids = yield list_ids(label, query, true, cancellable);
                add_label_to(labels_by_id, ids, label);
            }
        }
        debug("Full sync: %d messages in window", seen.size);

        // Only hold the lock while changing the local store, so
        // local operations are not blocked by downloads
        int token = yield this.lock.claim_async(cancellable);
        Gee.Map<string,Store.Entry> known = new Gee.HashMap<string,Store.Entry>();
        Gee.ArrayList<Store.Entry> removed = new Gee.ArrayList<Store.Entry>();
        try {
        Gee.Map<string,Store.Entry> local = yield this.store.list_since(
            window_start_ms, cancellable
        );
        known = yield this.store.get_by_gmail_ids(seen, cancellable);

        var changes = new ChangeSet();

        // Messages removed remotely
        removed = new Gee.ArrayList<Store.Entry>();
        foreach (var entry in local.values) {
            if (!(entry.gmail_id in seen)) {
                removed.add(entry);
            }
        }
        foreach (var entry in removed) {
            yield remove_local(entry, changes, cancellable);
        }
        yield this.store.remove(
            traverse(removed).map<string>(e => e.gmail_id).to_array_list(),
            cancellable
        );

        // Messages whose labels have changed
        foreach (var entry in known.values) {
            var labels = labels_by_id.get(entry.gmail_id) ?? new Gee.HashSet<string>();
            var current = Labels.significant(entry.label_ids, materialised);
            if (!equal_sets(current, labels)) {
                // Keep insignificant labels, e.g. categories
                var updated = new Gee.HashSet<string>();
                foreach (string label in entry.label_ids) {
                    if (!(label in current)) {
                        updated.add(label);
                    }
                }
                updated.add_all(labels);
                yield reconcile(entry, updated, changes, cancellable);
            } else {
                // Ensure folder membership is correct, e.g. if a
                // folder was re-created
                yield reconcile(entry, entry.label_ids, changes, cancellable);
            }
        }
        yield changes.flush(cancellable);
        } finally {
            release_lock(ref token);
        }

        // New messages
        var unknown = new Gee.ArrayList<string>();
        foreach (string id in seen) {
            if (!known.has_key(id)) {
                unknown.add(id);
            }
        }
        debug("Full sync: %d removed, %d new", removed.size, unknown.size);
        yield fetch_and_store(unknown, false, cancellable);

        yield this.store.set_state(
            Store.HISTORY_ID, start_history.to_string(), cancellable
        );
        yield this.store.set_state(
            Store.SYNC_WINDOW, days.to_string(), cancellable
        );
        debug("Full sync complete");
    }

    private async int64 get_profile_history_id(GLib.Cancellable? cancellable)
        throws GLib.Error {
        Json.Node? profile = yield this.client.call(
            "GET", "profile", null, null, cancellable
        );
        if (profile == null || profile.get_node_type() != Json.NodeType.OBJECT ||
            !profile.get_object().has_member("historyId")) {
            throw new ApiError.PARSE_ERROR("Profile without history id");
        }
        return Message.parse_int64(profile.get_object(), "historyId");
    }

    private async void sync_labels(GLib.Cancellable? cancellable)
        throws GLib.Error {
        Json.Node? root = yield this.client.call(
            "GET", "labels", null, null, cancellable
        );
        var labels = new Gee.ArrayList<Label>();
        if (root != null && root.get_node_type() == Json.NodeType.OBJECT &&
            root.get_object().has_member("labels")) {
            foreach (var node in root.get_object().get_array_member("labels").get_elements()) {
                var label = new Label.from_json(node.get_object());
                if (label.is_materialised()) {
                    labels.add(label);
                }
            }
        }
        labels.add(new Label(Label.ALL_MAIL, "All Mail", true, false));
        yield this.account.update_labels(labels, cancellable);
    }

    private async Gee.Set<string> list_ids(string? label,
                                           string? query,
                                           bool include_spam_trash,
                                           GLib.Cancellable? cancellable)
        throws GLib.Error {
        var ids = new Gee.HashSet<string>();
        string? page = null;
        do {
            string[] params = { "maxResults", "500" };
            if (label != null) {
                params += "labelIds";
                params += label;
            }
            if (query != null) {
                params += "q";
                params += query;
            }
            if (include_spam_trash) {
                params += "includeSpamTrash";
                params += "true";
            }
            if (page != null) {
                params += "pageToken";
                params += page;
            }
            Json.Node? root = yield this.client.call(
                "GET", "messages", params, null, cancellable
            );
            page = null;
            if (root != null && root.get_node_type() == Json.NodeType.OBJECT) {
                Json.Object obj = root.get_object();
                if (obj.has_member("messages")) {
                    foreach (var node in obj.get_array_member("messages").get_elements()) {
                        ids.add(node.get_object().get_string_member("id"));
                    }
                }
                if (obj.has_member("nextPageToken")) {
                    page = obj.get_string_member("nextPageToken");
                }
            }
        } while (page != null);
        return ids;
    }

    //
    // Incremental sync
    //

    private async void incremental_sync(int64 start_history,
                                        GLib.Cancellable? cancellable)
        throws GLib.Error {
        var changed = new Gee.HashSet<string>();
        var added = new Gee.HashSet<string>();
        var deleted = new Gee.HashSet<string>();
        int64 latest = start_history;
        string? page = null;
        bool labels_changed = false;
        do {
            string[] params = {
                "startHistoryId", start_history.to_string(),
                "maxResults", "500"
            };
            if (page != null) {
                params += "pageToken";
                params += page;
            }
            Json.Node? root = yield this.client.call(
                "GET", "history", params, null, cancellable
            );
            page = null;
            if (root == null || root.get_node_type() != Json.NodeType.OBJECT) {
                break;
            }
            Json.Object obj = root.get_object();
            if (obj.has_member("historyId")) {
                latest = int64.max(latest, Message.parse_int64(obj, "historyId"));
            }
            if (obj.has_member("history")) {
                foreach (var node in obj.get_array_member("history").get_elements()) {
                    Json.Object record = node.get_object();
                    collect_history_ids(record, "messagesAdded", added);
                    collect_history_ids(record, "labelsAdded", changed);
                    collect_history_ids(record, "labelsRemoved", changed);
                    collect_history_ids(record, "messagesDeleted", deleted);
                    collect_history_labels(record, this.dirty_labels);
                    if (record.has_member("labelsAdded") ||
                        record.has_member("labelsRemoved")) {
                        labels_changed = true;
                    }
                }
            }
            if (obj.has_member("nextPageToken")) {
                page = obj.get_string_member("nextPageToken");
            }
        } while (page != null);

        changed.add_all(added);
        changed.remove_all(deleted);
        added.remove_all(deleted);

        if (changed.size > MAX_INCREMENTAL_CHANGES) {
            debug("Too many changes (%d), doing a full sync", changed.size);
            throw new ApiError.NOT_FOUND("Too many changes");
        }

        if (changed.is_empty && deleted.is_empty) {
            // Usual for a poll: avoid writing when nothing changed
            if (latest != start_history) {
                yield this.store.set_state(
                    Store.HISTORY_ID, latest.to_string(), cancellable
                );
            }
            return;
        }
        begin_progress();
        debug("Incremental sync: %d changed, %d deleted",
              changed.size, deleted.size);

        int token = yield this.lock.claim_async(cancellable);
        Gee.Map<string,Store.Entry> known = new Gee.HashMap<string,Store.Entry>();
        try {
        var changes = new ChangeSet();

        // Deleted
        Gee.Map<string,Store.Entry> deleted_entries =
            yield this.store.get_by_gmail_ids(deleted, cancellable);
        foreach (var entry in deleted_entries.values) {
            yield remove_local(entry, changes, cancellable);
        }
        yield this.store.remove(deleted, cancellable);

        // Changed: get the current labels
        known = yield this.store.get_by_gmail_ids(changed, cancellable);
        var known_ids = new Gee.ArrayList<string>();
        known_ids.add_all(known.keys);
        var current = yield fetch_messages(known_ids, "minimal", cancellable);
        var gone = new Gee.ArrayList<string>();
        foreach (var entry in known.values) {
            Message? message = current.get(entry.gmail_id);
            if (message == null) {
                // Deleted in the meantime
                yield remove_local(entry, changes, cancellable);
                gone.add(entry.gmail_id);
            } else {
                yield reconcile(entry, message.label_ids, changes, cancellable);
            }
        }
        yield this.store.remove(gone, cancellable);
        yield changes.flush(cancellable);
        } finally {
            release_lock(ref token);
        }

        // New messages
        var unknown = new Gee.ArrayList<string>();
        foreach (string id in changed) {
            if (!known.has_key(id)) {
                unknown.add(id);
            }
        }
        yield fetch_and_store(unknown, true, cancellable);

        if (labels_changed) {
            // A label may have been created or renamed
            yield sync_labels(cancellable);
        }

        yield this.store.set_state(
            Store.HISTORY_ID, latest.to_string(), cancellable
        );
    }

    /** Adds the labels of all messages in a history record. */
    private static void collect_history_labels(Json.Object record,
                                               Gee.Collection<string> labels) {
        foreach (string member in new string[] {
                "messagesAdded", "messagesDeleted", "labelsAdded", "labelsRemoved"
            }) {
            if (!record.has_member(member)) {
                continue;
            }
            foreach (var node in record.get_array_member(member).get_elements()) {
                if (node.get_node_type() != Json.NodeType.OBJECT) {
                    continue;
                }
                Json.Object item = node.get_object();
                read_string_array(item, "labelIds", labels);
                if (item.has_member("message")) {
                    read_string_array(
                        item.get_object_member("message"), "labelIds", labels
                    );
                }
            }
        }
    }

    private static void read_string_array(Json.Object obj,
                                          string member,
                                          Gee.Collection<string> values) {
        if (obj.has_member(member) &&
            obj.get_member(member).get_node_type() == Json.NodeType.ARRAY) {
            foreach (var node in obj.get_array_member(member).get_elements()) {
                if (node.get_value_type() == typeof(string)) {
                    values.add(node.get_string());
                }
            }
        }
    }

    private static void collect_history_ids(Json.Object record,
                                            string member,
                                            Gee.Collection<string> ids) {
        if (record.has_member(member)) {
            foreach (var node in record.get_array_member(member).get_elements()) {
                Json.Object item = node.get_object();
                if (item.has_member("message")) {
                    ids.add(item.get_object_member("message").get_string_member("id"));
                }
            }
        }
    }

    //
    // Fetching and storing messages
    //

    /**
     * Fetches messages in parallel.
     *
     * Messages that no longer exist are omitted from the result.
     */
    private async Gee.Map<string,Message> fetch_messages(Gee.Collection<string> ids,
                                                         string format,
                                                         GLib.Cancellable? cancellable)
        throws GLib.Error {
        var results = new Gee.HashMap<string,Message>();
        if (ids.is_empty) {
            return results;
        }
        GLib.Error? first_error = null;
        int pending = ids.size;
        foreach (string id in ids) {
            this.client.call.begin(
                "GET", "messages/" + GLib.Uri.escape_string(id),
                { "format", format }, null, cancellable,
                (obj, res) => {
                    try {
                        Json.Node? node = this.client.call.end(res);
                        if (node != null && node.get_node_type() == Json.NodeType.OBJECT) {
                            results.set(id, new Message.from_json(node.get_object()));
                        }
                    } catch (ApiError.NOT_FOUND err) {
                        // Gone
                    } catch (GLib.Error err) {
                        if (first_error == null) {
                            first_error = err;
                        }
                    }
                    pending--;
                    if (pending == 0) {
                        GLib.Idle.add(fetch_messages.callback);
                    }
                }
            );
        }
        yield;
        if (first_error != null) {
            throw first_error;
        }
        return results;
    }

    private async void fetch_and_store(Gee.List<string> ids,
                                       bool are_new,
                                       GLib.Cancellable? cancellable)
        throws GLib.Error {
        for (int i = 0; i < ids.size; i += FETCH_CHUNK) {
            var chunk = ids.slice(i, int.min(i + FETCH_CHUNK, ids.size));
            var messages = yield fetch_messages(chunk, "raw", cancellable);
            int token = yield this.lock.claim_async(cancellable);
            try {
            // Another operation may have stored some in the meantime
            var already = yield this.store.get_by_gmail_ids(chunk, cancellable);
            var changes = new ChangeSet();
            foreach (string id in chunk) {
                Message? message = messages.get(id);
                if (message != null && !already.has_key(id)) {
                    try {
                        yield store_new(message, are_new, changes, cancellable);
                    } catch (GLib.IOError.CANCELLED err) {
                        throw err;
                    } catch (GLib.Error err) {
                        warning("Unable to store message %s: %s", id, err.message);
                    }
                }
            }
            yield changes.flush(cancellable);
            } finally {
                release_lock(ref token);
            }
            debug("Stored %d/%d messages", int.min(i + FETCH_CHUNK, ids.size), ids.size);
        }
    }

    /** Saves a message fetched with `format=raw` locally. */
    private async Store.Entry? store_new(Message message,
                                         bool is_new,
                                         ChangeSet changes,
                                         GLib.Cancellable? cancellable)
        throws GLib.Error {
        Gee.Collection<Folder> targets = this.account.get_folders_for_labels(
            message.label_ids
        );
        if (targets.is_empty) {
            debug("Message %s has no visible folders, not storing", message.id);
            return null;
        }
        Folder first = Geary.Collection.first(targets);
        int64 preferred = uid_for_internal_date(message.internal_date);
        Imap.UID uid = yield first.local_folder.find_free_uid_async(
            preferred, cancellable
        );
        Geary.Email email = message.to_email(
            new ImapDB.EmailIdentifier.no_message_id(uid)
        );
        yield first.local_folder.create_or_merge_email_async(
            Geary.Collection.single(email), true, first.harvester, cancellable
        );
        var id = (ImapDB.EmailIdentifier) email.id;
        var entry = new Store.Entry(
            message.id, id.message_id, message.internal_date, message.label_ids
        );
        yield this.store.put(entry, cancellable);
        changes.added(first, id, is_new);

        foreach (Folder folder in targets) {
            if (folder != first) {
                ImapDB.EmailIdentifier? added =
                    yield folder.local_folder.associate_message_async(
                        id.message_id, preferred, cancellable
                    );
                if (added != null) {
                    changes.added(folder, added, is_new);
                }
            }
        }
        return entry;
    }

    /**
     * Updates a message's folders and flags to match its labels.
     */
    private async void reconcile(Store.Entry entry,
                                 Gee.Collection<string> labels,
                                 ChangeSet changes,
                                 GLib.Cancellable? cancellable)
        throws GLib.Error {
        var new_labels = new Gee.HashSet<string>();
        new_labels.add_all(labels);
        labels = new_labels;
        var old_flags = Labels.flags_for(entry.label_ids);
        var new_flags = Labels.flags_for(labels);

        Gee.Set<int64?> current_ids = yield this.store.get_folder_ids(
            entry.message_id, cancellable
        );
        var target = new Gee.HashSet<Folder>();
        target.add_all(this.account.get_folders_for_labels(labels));
        int64 preferred = uid_for_internal_date(entry.internal_date);

        // Add to new folders
        foreach (Folder folder in target) {
            if (!(folder.local_folder.get_folder_id() in current_ids)) {
                ImapDB.EmailIdentifier? added =
                    yield folder.local_folder.associate_message_async(
                        entry.message_id, preferred, cancellable
                    );
                if (added != null) {
                    changes.added(folder, added, false);
                }
            }
        }

        // Remove from old folders
        foreach (Folder folder in this.account.list_api_folders()) {
            if (folder.local_folder.get_folder_id() in current_ids &&
                !(folder in target)) {
                var ids = yield folder.local_folder.get_ids_for_message_async(
                    entry.message_id, cancellable
                );
                if (ids != null) {
                    yield folder.local_folder.detach_multiple_emails_async(
                        ids, cancellable
                    );
                    foreach (var id in ids) {
                        changes.removed(folder, id);
                    }
                }
            }
        }

        // Update flags
        if (!old_flags.equal_to(new_flags) && !target.is_empty) {
            var to_add = new Geary.EmailFlags();
            var to_remove = new Geary.EmailFlags();
            foreach (var flag in new_flags.get_all()) {
                if (!old_flags.contains(flag)) {
                    to_add.add(flag);
                }
            }
            foreach (var flag in old_flags.get_all()) {
                if (!new_flags.contains(flag)) {
                    to_remove.add(flag);
                }
            }
            Folder first = Geary.Collection.first(target);
            var first_ids = yield first.local_folder.get_ids_for_message_async(
                entry.message_id, cancellable
            );
            if (first_ids != null) {
                yield first.local_folder.mark_email_async(
                    first_ids,
                    to_add.get_all().is_empty ? null : to_add,
                    to_remove.get_all().is_empty ? null : to_remove,
                    cancellable
                );
            }
            foreach (Folder folder in target) {
                var ids = yield folder.local_folder.get_ids_for_message_async(
                    entry.message_id, cancellable
                );
                if (ids != null) {
                    foreach (var id in ids) {
                        changes.flags_changed(folder, id, new_flags);
                    }
                }
            }
        }

        if (!equal_sets(entry.label_ids, labels)) {
            entry.label_ids.clear();
            entry.label_ids.add_all(labels);
            yield this.store.put(entry, cancellable);
        }
    }

    /** Removes a message from all local folders. */
    private async void remove_local(Store.Entry entry,
                                    ChangeSet changes,
                                    GLib.Cancellable? cancellable)
        throws GLib.Error {
        Gee.Set<int64?> current_ids = yield this.store.get_folder_ids(
            entry.message_id, cancellable
        );
        foreach (Folder folder in this.account.list_api_folders()) {
            if (folder.local_folder.get_folder_id() in current_ids) {
                var ids = yield folder.local_folder.get_ids_for_message_async(
                    entry.message_id, cancellable
                );
                if (ids != null) {
                    yield folder.local_folder.detach_multiple_emails_async(
                        ids, cancellable
                    );
                    foreach (var id in ids) {
                        changes.removed(folder, id);
                    }
                }
            }
        }
    }

    //
    // Local operations
    //

    /**
     * Applies a label change to messages, locally then remotely.
     *
     * If the remote change fails, the local change is reverted.
     */
    public async void apply_change(Gee.Collection<EmailIdentifier> ids,
                                   LabelChange change,
                                   GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (change.is_empty || ids.is_empty) {
            return;
        }
        debug("Applying %s to %d messages", change.to_string(), ids.size);
        Gee.Map<int64?,Store.Entry> entries = yield get_entries(ids, cancellable);
        if (entries.is_empty) {
            return;
        }

        var old_labels = new Gee.HashMap<string,Gee.Set<string>>();
        int token = yield this.lock.claim_async(cancellable);
        try {
            var changes = new ChangeSet();
            foreach (var entry in entries.values) {
                var copy = new Gee.HashSet<string>();
                copy.add_all(entry.label_ids);
                old_labels.set(entry.gmail_id, copy);
                yield reconcile(entry, change.apply(entry.label_ids), changes, cancellable);
            }
            yield changes.flush(cancellable);
        } finally {
            release_lock(ref token);
        }

        var gmail_ids = new Gee.ArrayList<string>();
        foreach (var entry in entries.values) {
            gmail_ids.add(entry.gmail_id);
        }
        try {
            yield apply_remote(gmail_ids, change, cancellable);
        } catch (GLib.Error err) {
            debug("Remote change %s failed, reverting: %s",
                    change.to_string(), err.message);
            token = yield this.lock.claim_async(null);
            try {
                var changes = new ChangeSet();
                foreach (var entry in entries.values) {
                    yield reconcile(
                        entry, old_labels.get(entry.gmail_id), changes, null
                    );
                }
                yield changes.flush(null);
            } finally {
                release_lock(ref token);
            }
            throw err;
        }
        sync_soon();
    }

    private async void apply_remote(Gee.List<string> gmail_ids,
                                    LabelChange change,
                                    GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (change.trash || change.untrash) {
            string action = change.trash ? "/trash" : "/untrash";
            foreach (string id in gmail_ids) {
                yield this.client.call(
                    "POST", "messages/" + GLib.Uri.escape_string(id) + action,
                    null, null, cancellable
                );
            }
        }
        if (!change.to_add.is_empty || !change.to_remove.is_empty) {
            for (int i = 0; i < gmail_ids.size; i += BATCH_LIMIT) {
                var chunk = gmail_ids.slice(i, int.min(i + BATCH_LIMIT, gmail_ids.size));
                var body = new Json.Builder();
                body.begin_object();
                body.set_member_name("ids");
                add_string_array(body, chunk);
                if (!change.to_add.is_empty) {
                    body.set_member_name("addLabelIds");
                    add_string_array(body, change.to_add);
                }
                if (!change.to_remove.is_empty) {
                    body.set_member_name("removeLabelIds");
                    add_string_array(body, change.to_remove);
                }
                body.end_object();
                yield this.client.call(
                    "POST", "messages/batchModify", null,
                    body.get_root(), cancellable
                );
            }
        }
    }

    /** Permanently deletes messages, remotely then locally. */
    public async void delete_messages(Gee.Collection<EmailIdentifier> ids,
                                      GLib.Cancellable? cancellable)
        throws GLib.Error {
        Gee.Map<int64?,Store.Entry> entries = yield get_entries(ids, cancellable);
        if (entries.is_empty) {
            return;
        }
        var gmail_ids = new Gee.ArrayList<string>();
        foreach (var entry in entries.values) {
            gmail_ids.add(entry.gmail_id);
        }
        for (int i = 0; i < gmail_ids.size; i += BATCH_LIMIT) {
            var chunk = gmail_ids.slice(i, int.min(i + BATCH_LIMIT, gmail_ids.size));
            var body = new Json.Builder();
            body.begin_object();
            body.set_member_name("ids");
            add_string_array(body, chunk);
            body.end_object();
            yield this.client.call(
                "POST", "messages/batchDelete", null, body.get_root(), cancellable
            );
        }

        int token = yield this.lock.claim_async(cancellable);
        try {
            var changes = new ChangeSet();
            foreach (var entry in entries.values) {
                yield remove_local(entry, changes, cancellable);
            }
            yield this.store.remove(gmail_ids, cancellable);
            yield changes.flush(cancellable);
        } finally {
            release_lock(ref token);
        }
        sync_soon();
    }

    /**
     * Saves a draft on the server and locally.
     *
     * Returns the draft's identifier in the given folder, if known.
     */
    public async EmailIdentifier? create_draft(RFC822.Message rfc822,
                                               Folder folder,
                                               GLib.Cancellable? cancellable)
        throws GLib.Error {
        Json.Node? root = yield this.client.upload_message(
            "POST", "drafts", rfc822.get_rfc822_buffer(), cancellable
        );
        if (root == null || root.get_node_type() != Json.NodeType.OBJECT ||
            !root.get_object().has_member("message")) {
            throw new ApiError.PARSE_ERROR("Draft created without message");
        }
        string message_id = root.get_object()
            .get_object_member("message").get_string_member("id");
        var fetched = yield fetch_messages(
            Geary.Collection.single(message_id), "raw", cancellable
        );
        Message? message = fetched.get(message_id);
        if (message == null) {
            return null;
        }
        Store.Entry? entry = null;
        int token = yield this.lock.claim_async(cancellable);
        try {
            var changes = new ChangeSet();
            entry = yield store_new(message, false, changes, cancellable);
            yield changes.flush(cancellable);
        } finally {
            release_lock(ref token);
        }
        if (entry == null) {
            return null;
        }
        var ids = yield folder.local_folder.get_ids_for_message_async(
            entry.message_id, cancellable
        );
        return (ids != null && !ids.is_empty) ? Geary.Collection.first(ids) : null;
    }

    /** Deletes drafts on the server and locally. */
    public async void delete_drafts(Gee.Collection<EmailIdentifier> ids,
                                    GLib.Cancellable? cancellable)
        throws GLib.Error {
        Gee.Map<int64?,Store.Entry> entries = yield get_entries(ids, cancellable);
        if (entries.is_empty) {
            return;
        }
        // Map message ids to draft ids
        var draft_ids = new Gee.HashMap<string,string>();
        string? page = null;
        do {
            string[] params = { "maxResults", "500" };
            if (page != null) {
                params += "pageToken";
                params += page;
            }
            Json.Node? root = yield this.client.call(
                "GET", "drafts", params, null, cancellable
            );
            page = null;
            if (root != null && root.get_node_type() == Json.NodeType.OBJECT) {
                Json.Object obj = root.get_object();
                if (obj.has_member("drafts")) {
                    foreach (var node in obj.get_array_member("drafts").get_elements()) {
                        Json.Object draft = node.get_object();
                        draft_ids.set(
                            draft.get_object_member("message").get_string_member("id"),
                            draft.get_string_member("id")
                        );
                    }
                }
                if (obj.has_member("nextPageToken")) {
                    page = obj.get_string_member("nextPageToken");
                }
            }
        } while (page != null);

        var not_drafts = new Gee.ArrayList<EmailIdentifier>();
        var deleted = new Gee.ArrayList<Store.Entry>();
        foreach (var entry in entries.values) {
            string? draft_id = draft_ids.get(entry.gmail_id);
            if (draft_id != null) {
                try {
                    yield this.client.call(
                        "DELETE", "drafts/" + GLib.Uri.escape_string(draft_id),
                        null, null, cancellable
                    );
                } catch (ApiError.NOT_FOUND err) {
                    // Already gone
                }
                deleted.add(entry);
            } else {
                not_drafts.add(new ImapDB.EmailIdentifier(entry.message_id, null));
            }
        }

        int token = yield this.lock.claim_async(cancellable);
        try {
            var changes = new ChangeSet();
            foreach (var entry in deleted) {
                yield remove_local(entry, changes, cancellable);
            }
            yield this.store.remove(
                traverse(deleted).map<string>(e => e.gmail_id).to_array_list(),
                cancellable
            );
            yield changes.flush(cancellable);
        } finally {
            release_lock(ref token);
        }

        if (!not_drafts.is_empty) {
            // Sent or otherwise no longer a draft, so just delete
            yield delete_messages(not_drafts, cancellable);
        }
        sync_soon();
    }

    /**
     * Downloads messages older than those in a folder.
     *
     * Returns the number of messages added to the folder, which is 0
     * if there are no more on the server.
     */
    public async int fetch_older(Folder folder,
                                 int count,
                                 GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (folder.label_id == null) {
            return 0;
        }
        int64 before = -1;
        ImapDB.EmailIdentifier? earliest =
            yield folder.local_folder.get_earliest_id_async(cancellable);
        if (earliest != null) {
            Geary.Email email = yield folder.local_folder.fetch_email_async(
                earliest, PROPERTIES, ImapDB.Folder.ListFlags.NONE, cancellable
            );
            if (email.properties != null) {
                before = email.properties.date_received.to_unix();
            }
        }

        string[] params = { "maxResults", count.clamp(1, 100).to_string() };
        if (folder.label_id != Label.ALL_MAIL) {
            params += "labelIds";
            params += folder.label_id;
        }
        if (folder.label_id == Label.SPAM || folder.label_id == Label.TRASH) {
            params += "includeSpamTrash";
            params += "true";
        }
        if (before > 0) {
            params += "q";
            params += "before:%s".printf(before.to_string());
        }
        Json.Node? root = yield this.client.call(
            "GET", "messages", params, null, cancellable
        );
        var ids = new Gee.ArrayList<string>();
        if (root != null && root.get_node_type() == Json.NodeType.OBJECT &&
            root.get_object().has_member("messages")) {
            foreach (var node in root.get_object().get_array_member("messages").get_elements()) {
                ids.add(node.get_object().get_string_member("id"));
            }
        }
        if (ids.is_empty) {
            return 0;
        }

        int before_count = yield folder.local_folder.get_email_count_async(
            ImapDB.Folder.ListFlags.NONE, cancellable
        );
        var unknown = new Gee.ArrayList<string>();
        int token = yield this.lock.claim_async(cancellable);
        try {
            Gee.Map<string,Store.Entry> known =
                yield this.store.get_by_gmail_ids(ids, cancellable);
            foreach (string id in ids) {
                if (!known.has_key(id)) {
                    unknown.add(id);
                }
            }
            if (!known.is_empty) {
                // Known but not in this folder, so labels are stale
                var known_ids = new Gee.ArrayList<string>();
                known_ids.add_all(known.keys);
                var current = yield fetch_messages(known_ids, "minimal", cancellable);
                var changes = new ChangeSet();
                foreach (var entry in known.values) {
                    Message? message = current.get(entry.gmail_id);
                    if (message != null) {
                        yield reconcile(entry, message.label_ids, changes, cancellable);
                    }
                }
                yield changes.flush(cancellable);
            }
        } finally {
            release_lock(ref token);
        }
        yield fetch_and_store(unknown, false, cancellable);
        int after_count = yield folder.local_folder.get_email_count_async(
            ImapDB.Folder.ListFlags.NONE, cancellable
        );
        return after_count - before_count;
    }

    /** Re-downloads a message's content, e.g. if it is incomplete. */
    public async void refetch(EmailIdentifier id, GLib.Cancellable? cancellable)
        throws GLib.Error {
        var entries = yield get_entries(Geary.Collection.single(id), cancellable);
        foreach (var entry in entries.values) {
            var fetched = yield fetch_messages(
                Geary.Collection.single(entry.gmail_id), "raw", cancellable
            );
            Message? message = fetched.get(entry.gmail_id);
            if (message == null) {
                throw new EngineError.NOT_FOUND("Message no longer exists");
            }
            Folder? folder = Geary.Collection.first(
                this.account.get_folders_for_labels(message.label_ids)
            );
            if (folder != null) {
                var ids = yield folder.local_folder.get_ids_for_message_async(
                    entry.message_id, cancellable
                );
                if (ids != null && !ids.is_empty) {
                    var email = message.to_email(
                        new ImapDB.EmailIdentifier.no_message_id(
                            Geary.Collection.first(ids).uid
                        )
                    );
                    yield folder.local_folder.create_or_merge_email_async(
                        Geary.Collection.single(email), false,
                        folder.harvester, cancellable
                    );
                }
            }
        }
    }

    private async Gee.Map<int64?,Store.Entry> get_entries(Gee.Collection<EmailIdentifier> ids,
                                                          GLib.Cancellable? cancellable)
        throws GLib.Error {
        var message_ids = new Gee.HashSet<int64?>(
            Collection.int64_hash_func, Collection.int64_equal_func
        );
        foreach (var id in ids) {
            var imapdb = id as ImapDB.EmailIdentifier;
            if (imapdb == null) {
                throw new EngineError.BAD_PARAMETERS(
                    "Not a Gmail API email: %s", id.to_string()
                );
            }
            message_ids.add(imapdb.message_id);
        }
        return yield this.store.get_by_message_ids(message_ids, cancellable);
    }

    private void release_lock(ref int token) {
        try {
            this.lock.release(ref token);
        } catch (GLib.Error err) {
            warning("Error releasing sync lock: %s", err.message);
        }
    }

    private static void add_label_to(Gee.Map<string,Gee.Set<string>> labels_by_id,
                                     Gee.Collection<string> ids,
                                     string label) {
        foreach (string id in ids) {
            Gee.Set<string>? labels = labels_by_id.get(id);
            if (labels == null) {
                labels = new Gee.HashSet<string>();
                labels_by_id.set(id, labels);
            }
            labels.add(label);
        }
    }

    private static void add_string_array(Json.Builder builder,
                                         Gee.Collection<string> values) {
        builder.begin_array();
        foreach (string value in values) {
            builder.add_string_value(value);
        }
        builder.end_array();
    }

    internal static bool equal_sets(Gee.Collection<string> a,
                                    Gee.Collection<string> b) {
        return a.size == b.size && a.contains_all(b);
    }

}
