/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Gmail API backend specific local state.
 *
 * This maintains tables alongside the standard ImapDB schema in the
 * account's database, mapping Gmail message ids to local message
 * rows, and storing sync state such as the last history id.
 */
internal class Geary.GmailApi.Store : BaseObject {

    /** State key for the last synchronised history id. */
    public const string HISTORY_ID = "history_id";

    /** State key for the window used by the last full sync. */
    public const string SYNC_WINDOW = "sync_window";

    /** State key set once the sender name has been taken from Gmail. */
    public const string SENDER_NAME_CHECKED = "sender_name_done";

    /** State key for the version of this store's tables. */
    private const string SCHEMA_VERSION = "schema_version";


    /** A local message's Gmail details. */
    public class Entry {
        public string gmail_id;
        public int64 message_id;
        public int64 internal_date;
        public Gee.Set<string> label_ids = new Gee.HashSet<string>();

        public Entry(string gmail_id,
                     int64 message_id,
                     int64 internal_date,
                     Gee.Collection<string>? label_ids) {
            this.gmail_id = gmail_id;
            this.message_id = message_id;
            this.internal_date = internal_date;
            if (label_ids != null) {
                this.label_ids.add_all(label_ids);
            }
        }

        internal Entry.from_row(Db.Result result) throws GLib.Error {
            this(
                result.nonnull_string_at(0),
                result.rowid_at(1),
                result.int64_at(2),
                null
            );
            string? labels = result.string_at(3);
            if (labels != null) {
                foreach (string label in labels.split(" ")) {
                    if (label != "") {
                        this.label_ids.add(label);
                    }
                }
            }
        }

        internal string serialise_labels() {
            var sorted = new Gee.TreeSet<string>();
            sorted.add_all(this.label_ids);
            return string.joinv(" ", sorted.to_array());
        }
    }


    /** Number of messages in an inbox category. */
    public class CategoryCounts {
        public int total = 0;
        public int unread = 0;
    }


    // Parameters are the folder id and the category
    private const string IN_CATEGORY_SQL = """
        FROM MessageLocationTable l
        INNER JOIN GmailApiMessageTable g ON g.message_id = l.message_id
        WHERE l.folder_id = ? AND l.remove_marker = 0 AND %s = ?
    """;


    private ImapDB.Database db;


    public Store(ImapDB.Database db) {
        this.db = db;
    }

    /** Creates this store's tables if needed, and upgrades old ones. */
    public async void open(GLib.Cancellable? cancellable) throws GLib.Error {
        yield this.db.exec_transaction_async(Db.TransactionType.RW, (cx) => {
            cx.exec("""
                CREATE TABLE IF NOT EXISTS GmailApiMessageTable (
                    gmail_id TEXT PRIMARY KEY NOT NULL,
                    message_id INTEGER NOT NULL,
                    internal_date INTEGER NOT NULL DEFAULT 0,
                    label_ids TEXT
                )
            """, cancellable);
            cx.exec("""
                CREATE INDEX IF NOT EXISTS GmailApiMessageTableMessageIdIndex
                    ON GmailApiMessageTable(message_id)
            """, cancellable);
            cx.exec("""
                CREATE INDEX IF NOT EXISTS GmailApiMessageTableDateIndex
                    ON GmailApiMessageTable(internal_date)
            """, cancellable);
            cx.exec("""
                CREATE TABLE IF NOT EXISTS GmailApiLabelTable (
                    label_id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    is_system INTEGER NOT NULL DEFAULT 0
                )
            """, cancellable);
            cx.exec("""
                CREATE TABLE IF NOT EXISTS GmailApiStateTable (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT
                )
            """, cancellable);
            do_upgrade(cx, cancellable);
            return Db.TransactionOutcome.COMMIT;
        }, cancellable);
    }

    /**
     * Upgrades tables created by earlier versions.
     *
     * The tables above are those of version 1, which did not record
     * its version. New tables are upgraded from that too.
     */
    private static void do_upgrade(Db.Connection cx,
                                   GLib.Cancellable? cancellable)
        throws GLib.Error {
        int version = 1;
        Db.Statement get = cx.prepare(
            "SELECT value FROM GmailApiStateTable WHERE key=?"
        );
        get.bind_string(0, SCHEMA_VERSION);
        Db.Result result = get.exec(cancellable);
        if (!result.finished) {
            version = int.parse(result.nonnull_string_at(0));
        }

        if (version < 2) {
            cx.exec("""
                ALTER TABLE GmailApiLabelTable ADD COLUMN background_color TEXT
            """, cancellable);
            cx.exec("""
                ALTER TABLE GmailApiLabelTable ADD COLUMN text_color TEXT
            """, cancellable);
            cx.exec("""
                ALTER TABLE GmailApiLabelTable
                    ADD COLUMN is_shown_on_email INTEGER NOT NULL DEFAULT 1
            """, cancellable);
            cx.exec("""
                CREATE TABLE GmailApiSendAsTable (
                    ordering INTEGER PRIMARY KEY NOT NULL,
                    address TEXT NOT NULL,
                    display_name TEXT,
                    signature TEXT,
                    is_primary INTEGER NOT NULL DEFAULT 0,
                    is_default INTEGER NOT NULL DEFAULT 0
                )
            """, cancellable);

            // Messages with an empty body used to be stored without a
            // preview, so were never listed
            Db.Statement preview = cx.prepare("""
                UPDATE MessageTable SET preview = '', fields = fields | ?1
                WHERE fields & ?1 = 0 AND fields & ?2 != 0 AND id IN (
                    SELECT message_id FROM GmailApiMessageTable
                )
            """);
            preview.bind_int(0, Geary.Email.Field.PREVIEW);
            preview.bind_int(1, Geary.Email.Field.BODY);
            preview.exec(cancellable);

            Db.Statement set = cx.prepare(
                "INSERT OR REPLACE INTO GmailApiStateTable (key, value) VALUES (?, ?)"
            );
            set.bind_string(0, SCHEMA_VERSION);
            set.bind_string(1, "2");
            set.exec(cancellable);
        }
    }

    /** Returns a state value, or null if not set. */
    public async string? get_state(string key, GLib.Cancellable? cancellable)
        throws GLib.Error {
        string? value = null;
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare(
                "SELECT value FROM GmailApiStateTable WHERE key=?"
            );
            stmt.bind_string(0, key);
            Db.Result result = stmt.exec(cancellable);
            if (!result.finished) {
                value = result.string_at(0);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return value;
    }

    /** Sets a state value, clearing it if null. */
    public async void set_state(string key,
                                string? value,
                                GLib.Cancellable? cancellable)
        throws GLib.Error {
        yield this.db.exec_transaction_async(Db.TransactionType.RW, (cx) => {
            Db.Statement stmt;
            if (value != null) {
                stmt = cx.prepare(
                    "INSERT OR REPLACE INTO GmailApiStateTable (key, value) VALUES (?, ?)"
                );
                stmt.bind_string(0, key);
                stmt.bind_string(1, value);
            } else {
                stmt = cx.prepare("DELETE FROM GmailApiStateTable WHERE key=?");
                stmt.bind_string(0, key);
            }
            stmt.exec(cancellable);
            return Db.TransactionOutcome.COMMIT;
        }, cancellable);
    }

    /**
     * Looks up local entries for Gmail message ids.
     *
     * Ids whose local message row no longer exists are not returned.
     */
    public async Gee.Map<string,Entry> get_by_gmail_ids(Gee.Collection<string> ids,
                                                        GLib.Cancellable? cancellable)
        throws GLib.Error {
        var found = new Gee.HashMap<string,Entry>();
        if (ids.is_empty) {
            return found;
        }
        var list = new Gee.ArrayList<string>();
        list.add_all(ids);
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare("""
                SELECT g.gmail_id, g.message_id, g.internal_date, g.label_ids
                FROM GmailApiMessageTable g
                INNER JOIN MessageTable m ON m.id = g.message_id
                WHERE g.gmail_id=?
            """);
            foreach (string id in list) {
                stmt.reset(Db.ResetScope.SAVE_BINDINGS);
                stmt.bind_string(0, id);
                Db.Result result = stmt.exec(cancellable);
                if (!result.finished) {
                    found.set(id, new Entry.from_row(result));
                }
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return found;
    }

    /** Looks up local entries for local message row ids. */
    public async Gee.Map<int64?,Entry>
        get_by_message_ids(Gee.Collection<int64?> message_ids,
                           GLib.Cancellable? cancellable)
        throws GLib.Error {
        var found = new Gee.HashMap<int64?,Entry>(
            Collection.int64_hash_func, Collection.int64_equal_func
        );
        if (message_ids.is_empty) {
            return found;
        }
        string ids = join_ids(message_ids);
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare("""
                SELECT gmail_id, message_id, internal_date, label_ids
                FROM GmailApiMessageTable WHERE message_id IN (""" + ids + ")"
            );
            Db.Result result = stmt.exec(cancellable);
            while (!result.finished) {
                var entry = new Entry.from_row(result);
                found.set(entry.message_id, entry);
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return found;
    }

    /** Lists entries for all messages with a label. */
    public async Gee.Collection<Entry> list_with_label(string label_id,
                                                       GLib.Cancellable? cancellable)
        throws GLib.Error {
        var found = new Gee.ArrayList<Entry>();
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare("""
                SELECT g.gmail_id, g.message_id, g.internal_date, g.label_ids
                FROM GmailApiMessageTable g
                INNER JOIN MessageTable m ON m.id = g.message_id
                WHERE """ + Labels.has_label_sql("g.label_ids", label_id)
            );
            Db.Result result = stmt.exec(cancellable);
            while (!result.finished) {
                found.add(new Entry.from_row(result));
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return found;
    }

    /**
     * Lists messages in a folder that are in a category.
     *
     * Folder ids are ImapDB folder row ids. Messages are listed
     * starting from the given UID, including it, or from the newest or
     * oldest if null.
     */
    public async Gee.List<ImapDB.EmailIdentifier>
        list_in_category(int64 folder_id,
                         InboxCategory category,
                         Imap.UID? start,
                         int count,
                         bool oldest_to_newest,
                         GLib.Cancellable? cancellable)
        throws GLib.Error {
        var ids = new Gee.ArrayList<ImapDB.EmailIdentifier>();
        string op = oldest_to_newest ? ">=" : "<=";
        string order = oldest_to_newest ? "ASC" : "DESC";
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare(
                "SELECT l.message_id, l.ordering " + IN_CATEGORY_SQL.printf(
                    Labels.category_sql("g.label_ids")
                ) + " AND l.ordering %s ? ORDER BY l.ordering %s LIMIT ?".printf(
                    op, order
                )
            );
            stmt.bind_rowid(0, folder_id);
            stmt.bind_int(1, (int) category);
            stmt.bind_int64(
                2,
                start != null
                ? start.value
                : (oldest_to_newest ? Imap.UID.MIN : Imap.UID.MAX)
            );
            // Negative is no limit
            stmt.bind_int(3, count == int.MAX ? -1 : count);
            Db.Result result = stmt.exec(cancellable);
            while (!result.finished) {
                ids.add(new ImapDB.EmailIdentifier(
                    result.rowid_at(0), new Imap.UID(result.int64_at(1))
                ));
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return ids;
    }

    /**
     * Returns which messages are in a folder and in a category.
     *
     * Folder ids are ImapDB folder row ids, messages are local message
     * row ids.
     */
    public async Gee.Set<int64?>
        filter_in_category(int64 folder_id,
                           InboxCategory category,
                           Gee.Collection<int64?> message_ids,
                           GLib.Cancellable? cancellable)
        throws GLib.Error {
        var found = new Gee.HashSet<int64?>(
            Collection.int64_hash_func, Collection.int64_equal_func
        );
        if (message_ids.is_empty) {
            return found;
        }
        string ids = join_ids(message_ids);
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare(
                "SELECT l.message_id " + IN_CATEGORY_SQL.printf(
                    Labels.category_sql("g.label_ids")
                ) + " AND l.message_id IN (" + ids + ")"
            );
            stmt.bind_rowid(0, folder_id);
            stmt.bind_int(1, (int) category);
            Db.Result result = stmt.exec(cancellable);
            while (!result.finished) {
                found.add(result.rowid_at(0));
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return found;
    }

    /**
     * Counts the messages in a folder for each category.
     *
     * The folder id is an ImapDB folder row id. The result has an
     * entry for every category.
     */
    public async Gee.Map<InboxCategory,CategoryCounts>
        count_categories(int64 folder_id, GLib.Cancellable? cancellable)
        throws GLib.Error {
        var counts = new Gee.HashMap<InboxCategory,CategoryCounts>();
        foreach (InboxCategory category in InboxCategory.all()) {
            counts.set(category, new CategoryCounts());
        }
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare(
                "SELECT %s AS category, COUNT(*), SUM(%s) ".printf(
                    Labels.category_sql("g.label_ids"),
                    Labels.has_label_sql("g.label_ids", Label.UNREAD)
                ) + """
                FROM MessageLocationTable l
                INNER JOIN GmailApiMessageTable g ON g.message_id = l.message_id
                WHERE l.folder_id = ? AND l.remove_marker = 0
                GROUP BY category
            """);
            stmt.bind_rowid(0, folder_id);
            Db.Result result = stmt.exec(cancellable);
            while (!result.finished) {
                CategoryCounts category = counts.get(
                    (InboxCategory) result.int_at(0)
                );
                category.total = result.int_at(1);
                category.unread = result.int_at(2);
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return counts;
    }

    /** Adds or updates a mapping. */
    public async void put(Entry entry, GLib.Cancellable? cancellable)
        throws GLib.Error {
        yield this.db.exec_transaction_async(Db.TransactionType.RW, (cx) => {
            Db.Statement stmt = cx.prepare("""
                INSERT OR REPLACE INTO GmailApiMessageTable
                    (gmail_id, message_id, internal_date, label_ids)
                    VALUES (?, ?, ?, ?)
            """);
            stmt.bind_string(0, entry.gmail_id);
            stmt.bind_rowid(1, entry.message_id);
            stmt.bind_int64(2, entry.internal_date);
            stmt.bind_string(3, entry.serialise_labels());
            stmt.exec(cancellable);
            return Db.TransactionOutcome.COMMIT;
        }, cancellable);
    }

    /** Removes mappings for the given Gmail ids. */
    public async void remove(Gee.Collection<string> gmail_ids,
                             GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (gmail_ids.is_empty) {
            return;
        }
        var list = new Gee.ArrayList<string>();
        list.add_all(gmail_ids);
        yield this.db.exec_transaction_async(Db.TransactionType.RW, (cx) => {
            Db.Statement stmt = cx.prepare(
                "DELETE FROM GmailApiMessageTable WHERE gmail_id=?"
            );
            foreach (string id in list) {
                stmt.reset(Db.ResetScope.SAVE_BINDINGS);
                stmt.bind_string(0, id);
                stmt.exec(cancellable);
            }
            return Db.TransactionOutcome.COMMIT;
        }, cancellable);
    }

    /**
     * Returns the ids of the folders containing a message.
     *
     * Folder ids are ImapDB folder row ids.
     */
    public async Gee.Set<int64?> get_folder_ids(int64 message_id,
                                                GLib.Cancellable? cancellable)
        throws GLib.Error {
        var ids = new Gee.HashSet<int64?>(
            Collection.int64_hash_func, Collection.int64_equal_func
        );
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare("""
                SELECT folder_id FROM MessageLocationTable
                WHERE message_id=? AND remove_marker=0
            """);
            stmt.bind_rowid(0, message_id);
            Db.Result result = stmt.exec(cancellable);
            while (!result.finished) {
                ids.add(result.rowid_at(0));
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return ids;
    }

    /**
     * Lists entries for messages received at or after the given time.
     *
     * The time is in ms since the Unix epoch. Pass 0 to list all.
     */
    public async Gee.Map<string,Entry> list_since(int64 internal_date,
                                                  GLib.Cancellable? cancellable)
        throws GLib.Error {
        var found = new Gee.HashMap<string,Entry>();
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare("""
                SELECT g.gmail_id, g.message_id, g.internal_date, g.label_ids
                FROM GmailApiMessageTable g
                INNER JOIN MessageTable m ON m.id = g.message_id
                WHERE g.internal_date >= ?
            """);
            stmt.bind_int64(0, internal_date);
            Db.Result result = stmt.exec(cancellable);
            while (!result.finished) {
                var entry = new Entry.from_row(result);
                found.set(entry.gmail_id, entry);
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return found;
    }

    /**
     * Lists Gmail ids of messages received before the given time.
     *
     * The time is in ms since the Unix epoch. No more than `max` are
     * returned, newest first.
     */
    public async Gee.List<string> list_before(int64 internal_date,
                                              int max,
                                              GLib.Cancellable? cancellable)
        throws GLib.Error {
        var ids = new Gee.ArrayList<string>();
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare("""
                SELECT g.gmail_id
                FROM GmailApiMessageTable g
                INNER JOIN MessageTable m ON m.id = g.message_id
                WHERE g.internal_date < ?
                ORDER BY g.internal_date DESC LIMIT ?
            """);
            stmt.bind_int64(0, internal_date);
            stmt.bind_int(1, max);
            Db.Result result = stmt.exec(cancellable);
            while (!result.finished) {
                ids.add(result.nonnull_string_at(0));
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return ids;
    }

    /** Returns the stored labels. */
    public async Gee.Collection<Label> list_labels(GLib.Cancellable? cancellable)
        throws GLib.Error {
        var labels = new Gee.ArrayList<Label>();
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Result result = cx.query("""
                SELECT label_id, name, is_system,
                       is_shown_on_email, background_color, text_color
                FROM GmailApiLabelTable
            """);
            while (!result.finished) {
                var label = new Label(
                    result.nonnull_string_at(0),
                    result.nonnull_string_at(1),
                    result.bool_at(2),
                    false
                );
                label.is_shown_on_email = result.bool_at(3);
                if (!result.is_null_at(4) && !result.is_null_at(5)) {
                    label.color = new EmailLabel.Color(
                        result.nonnull_string_at(4), result.nonnull_string_at(5)
                    );
                }
                labels.add(label);
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return labels;
    }

    /** Replaces the stored labels. */
    public async void set_labels(Gee.Collection<Label> labels,
                                 GLib.Cancellable? cancellable)
        throws GLib.Error {
        var list = new Gee.ArrayList<Label>();
        list.add_all(labels);
        yield this.db.exec_transaction_async(Db.TransactionType.RW, (cx) => {
            cx.exec("DELETE FROM GmailApiLabelTable", cancellable);
            Db.Statement stmt = cx.prepare("""
                INSERT INTO GmailApiLabelTable (
                    label_id, name, is_system,
                    is_shown_on_email, background_color, text_color
                ) VALUES (?, ?, ?, ?, ?, ?)
            """);
            foreach (Label label in list) {
                stmt.reset(Db.ResetScope.CLEAR_BINDINGS);
                stmt.bind_string(0, label.id);
                stmt.bind_string(1, label.name);
                stmt.bind_bool(2, label.is_system);
                stmt.bind_bool(3, label.is_shown_on_email);
                if (label.color != null) {
                    stmt.bind_string(4, label.color.background);
                    stmt.bind_string(5, label.color.text);
                }
                stmt.exec(cancellable);
            }
            return Db.TransactionOutcome.COMMIT;
        }, cancellable);
    }

    /** Returns the stored send-as addresses. */
    public async Gee.List<SendAsAddress>
        list_send_as(GLib.Cancellable? cancellable)
        throws GLib.Error {
        var addresses = new Gee.ArrayList<SendAsAddress>();
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Result result = cx.query("""
                SELECT address, display_name, signature, is_primary, is_default
                FROM GmailApiSendAsTable ORDER BY ordering
            """);
            while (!result.finished) {
                addresses.add(new SendAsAddress(
                    new RFC822.MailboxAddress(
                        result.string_at(1), result.nonnull_string_at(0)
                    ),
                    result.string_at(2),
                    result.bool_at(3),
                    result.bool_at(4)
                ));
                result.next(cancellable);
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return addresses;
    }

    /** Replaces the stored send-as addresses. */
    public async void set_send_as(Gee.Collection<SendAsAddress> addresses,
                                  GLib.Cancellable? cancellable)
        throws GLib.Error {
        var list = new Gee.ArrayList<SendAsAddress>();
        list.add_all(addresses);
        yield this.db.exec_transaction_async(Db.TransactionType.RW, (cx) => {
            cx.exec("DELETE FROM GmailApiSendAsTable", cancellable);
            Db.Statement stmt = cx.prepare("""
                INSERT INTO GmailApiSendAsTable (
                    address, display_name, signature, is_primary, is_default
                ) VALUES (?, ?, ?, ?, ?)
            """);
            foreach (SendAsAddress address in list) {
                stmt.reset(Db.ResetScope.CLEAR_BINDINGS);
                stmt.bind_string(0, address.mailbox.address);
                stmt.bind_string(1, address.mailbox.name);
                stmt.bind_string(2, address.signature);
                stmt.bind_bool(3, address.is_primary);
                stmt.bind_bool(4, address.is_default);
                stmt.exec(cancellable);
            }
            return Db.TransactionOutcome.COMMIT;
        }, cancellable);
    }

    private static string join_ids(Gee.Collection<int64?> ids) {
        var joined = new GLib.StringBuilder();
        foreach (int64? id in ids) {
            if (joined.len > 0) {
                joined.append_c(',');
            }
            joined.append(id.to_string());
        }
        return joined.str;
    }

}
