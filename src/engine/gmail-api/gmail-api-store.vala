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
    public const string SENDER_NAME_CHECKED = "sender_name_checked";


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


    private ImapDB.Database db;


    public Store(ImapDB.Database db) {
        this.db = db;
    }

    /** Creates this store's tables, if needed. */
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
            return Db.TransactionOutcome.COMMIT;
        }, cancellable);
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
        var list = new Gee.ArrayList<int64?>();
        list.add_all(message_ids);
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Statement stmt = cx.prepare("""
                SELECT gmail_id, message_id, internal_date, label_ids
                FROM GmailApiMessageTable WHERE message_id=?
            """);
            foreach (int64? id in list) {
                stmt.reset(Db.ResetScope.SAVE_BINDINGS);
                stmt.bind_rowid(0, id);
                Db.Result result = stmt.exec(cancellable);
                if (!result.finished) {
                    found.set(id, new Entry.from_row(result));
                }
            }
            return Db.TransactionOutcome.DONE;
        }, cancellable);
        return found;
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

    /** Returns the stored labels. */
    public async Gee.Collection<Label> list_labels(GLib.Cancellable? cancellable)
        throws GLib.Error {
        var labels = new Gee.ArrayList<Label>();
        yield this.db.exec_transaction_async(Db.TransactionType.RO, (cx) => {
            Db.Result result = cx.query(
                "SELECT label_id, name, is_system FROM GmailApiLabelTable"
            );
            while (!result.finished) {
                labels.add(new Label(
                    result.nonnull_string_at(0),
                    result.nonnull_string_at(1),
                    result.bool_at(2),
                    false
                ));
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
                INSERT INTO GmailApiLabelTable (label_id, name, is_system)
                VALUES (?, ?, ?)
            """);
            foreach (Label label in list) {
                stmt.reset(Db.ResetScope.CLEAR_BINDINGS);
                stmt.bind_string(0, label.id);
                stmt.bind_string(1, label.name);
                stmt.bind_bool(2, label.is_system);
                stmt.exec(cancellable);
            }
            return Db.TransactionOutcome.COMMIT;
        }, cancellable);
    }

}
