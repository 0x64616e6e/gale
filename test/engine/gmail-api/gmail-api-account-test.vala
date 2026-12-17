/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/** Provides a fixed OAuth2 token. */
private class Geary.GmailApi.TestMediator : GLib.Object, CredentialsMediator {

    public int loads = 0;

    public async bool load_token(AccountInformation account,
                                 ServiceInformation service,
                                 GLib.Cancellable? cancellable)
        throws GLib.Error {
        this.loads++;
        service.credentials = service.credentials.copy_with_token("test-token");
        return true;
    }

    public async bool prompt_token(AccountInformation account,
                                   ServiceInformation service,
                                   GLib.Cancellable? cancellable)
        throws GLib.Error {
        return false;
    }

}


/**
 * A minimal in-memory implementation of the Gmail REST API.
 *
 * Supports just enough for the backend: profile, labels, messages
 * (list, get, batchModify, trash, untrash, batchDelete, send),
 * drafts and history.
 */
private class Geary.GmailApi.FakeGmail : GLib.Object {

    public class Msg {
        public string id;
        public Gee.Set<string> labels = new Gee.HashSet<string>();
        public int64 internal_date;
        public string raw;
    }

    private const int PAGE_SIZE = 2;

    /** Requests for label details (counts). */
    public int label_requests = 0;
    /** Unread messages per label not visible in message listings. */
    public Gee.Map<string,int> extra_unread = new Gee.HashMap<string,int>();
    /** Display name of the primary send-as address. */
    public string send_as_name = "Test Person";
    /** Requests for history. */
    public int history_requests = 0;
    /** Requests for the send-as settings. */
    public int send_as_requests = 0;

    public Soup.Server server;
    public int port;
    public Gee.Map<string,Msg> messages = new Gee.HashMap<string,Msg>();
    public Gee.List<string> sent = new Gee.ArrayList<string>();
    public Gee.Map<string,string> drafts = new Gee.HashMap<string,string>();
    public int64 history_id = 100;
    public int64 min_history_id = 0;
    public int requests = 0;
    public bool reject_tokens = false;
    public string? last_auth = null;

    private Gee.List<Json.Node> history = new Gee.ArrayList<Json.Node>();
    private int next_id = 1000;


    public FakeGmail() throws GLib.Error {
        this.server = new Soup.Server("server-header", "fake-gmail");
        this.server.add_handler(null, handle);
        this.server.listen_local(0, Soup.ServerListenOptions.IPV4_ONLY);
        this.port = this.server.get_uris().data.get_port();
    }

    public void stop() {
        this.server.disconnect();
    }

    public string base_url {
        owned get { return "http://127.0.0.1:%d/".printf(this.port); }
    }

    public Msg add(string id, int64 internal_secs, string[] labels, bool record = true) {
        var msg = new Msg();
        msg.id = id;
        msg.internal_date = internal_secs * 1000;
        foreach (string label in labels) {
            msg.labels.add(label);
        }
        msg.raw = make_raw(id);
        this.messages.set(id, msg);
        if (record) {
            record_change("messagesAdded", msg, null);
        }
        return msg;
    }

    public void modify(string id, string[] add, string[] remove) {
        Msg msg = this.messages.get(id);
        foreach (string label in add) {
            msg.labels.add(label);
        }
        foreach (string label in remove) {
            msg.labels.remove(label);
        }
        record_change(
            add.length > 0 ? "labelsAdded" : "labelsRemoved",
            msg,
            add.length > 0 ? add : remove
        );
    }

    public void remove_message(string id) {
        Msg msg = this.messages.get(id);
        this.messages.unset(id);
        record_change("messagesDeleted", msg, null);
    }

    public static string make_raw(string id) {
        return (
            "From: Alice <alice@example.com>\r\n" +
            "To: test@example.com\r\n" +
            "Subject: Message %s\r\n".printf(id) +
            "Message-ID: <%s@example.com>\r\n".printf(id) +
            "Date: Mon, 2 Nov 2026 10:00:00 +0000\r\n" +
            "\r\n" +
            "Body of %s\r\n".printf(id)
        );
    }

    private void record_change(string type, Msg msg, string[]? labels) {
        this.history_id++;
        var builder = new Json.Builder();
        builder.begin_object();
        builder.set_member_name("id");
        builder.add_string_value(this.history_id.to_string());
        builder.set_member_name(type);
        builder.begin_array();
        builder.begin_object();
        builder.set_member_name("message");
        builder.begin_object();
        builder.set_member_name("id");
        builder.add_string_value(msg.id);
        // Like Gmail, the message's current labels
        builder.set_member_name("labelIds");
        builder.begin_array();
        foreach (string label in msg.labels) {
            builder.add_string_value(label);
        }
        builder.end_array();
        builder.end_object();
        if (labels != null) {
            builder.set_member_name("labelIds");
            builder.begin_array();
            foreach (string label in labels) {
                builder.add_string_value(label);
            }
            builder.end_array();
        }
        builder.end_object();
        builder.end_array();
        builder.end_object();
        this.history.add(builder.get_root());
    }

    private void handle(Soup.Server server,
                        Soup.ServerMessage msg,
                        string path,
                        GLib.HashTable<string,string>? query) {
        this.requests++;
        this.last_auth = msg.get_request_headers().get_one("Authorization");
        if (this.reject_tokens || this.last_auth != "Bearer test-token") {
            respond(msg, 401, """{"error": {"message": "bad token"}}""");
            return;
        }
        string method = msg.get_method();
        string? body = null;
        var request_body = msg.get_request_body().flatten();
        if (request_body.get_size() > 0) {
            body = (string) request_body.get_data();
        }
        try {
            string? response = route(method, path, query, body, msg);
            if (response != null) {
                respond(msg, 200, response);
            }
        } catch (GLib.Error err) {
            respond(msg, 500, """{"error": {"message": "%s"}}""".printf(err.message));
        }
    }

    private string? route(string method,
                          string path,
                          GLib.HashTable<string,string>? query,
                          string? body,
                          Soup.ServerMessage msg)
        throws GLib.Error {
        const string API = "/gmail/v1/users/me/";
        const string UPLOAD = "/upload/gmail/v1/users/me/";
        if (path.has_prefix(UPLOAD)) {
            string rest = path.substring(UPLOAD.length);
            if (method == "POST" && rest == "messages/send") {
                this.sent.add(body);
                var sent = add("sent%d".printf(this.next_id++), 1800000000, { "SENT" });
                sent.raw = body;
                return """{"id": "%s", "labelIds": ["SENT"]}""".printf(sent.id);
            }
            if (method == "POST" && rest == "drafts") {
                var draft = add("draft%d".printf(this.next_id++), 1800000000, { "DRAFT" });
                draft.raw = body;
                string draft_id = "r%d".printf(this.next_id++);
                this.drafts.set(draft_id, draft.id);
                return """{"id": "%s", "message": {"id": "%s"}}""".printf(draft_id, draft.id);
            }
        }
        if (!path.has_prefix(API)) {
            respond(msg, 404, """{"error": {"message": "not found"}}""");
            return null;
        }
        string rest = path.substring(API.length);
        if (method == "GET" && rest == "profile") {
            return """{"emailAddress": "test@example.com", "historyId": "%s"}""".printf(
                this.history_id.to_string()
            );
        }
        if (method == "GET" && rest == "labels") {
            return """{"labels": [
                {"id": "INBOX", "name": "INBOX", "type": "system"},
                {"id": "SENT", "name": "SENT", "type": "system"},
                {"id": "DRAFT", "name": "DRAFT", "type": "system"},
                {"id": "SPAM", "name": "SPAM", "type": "system"},
                {"id": "TRASH", "name": "TRASH", "type": "system"},
                {"id": "STARRED", "name": "STARRED", "type": "system"},
                {"id": "UNREAD", "name": "UNREAD", "type": "system"},
                {"id": "IMPORTANT", "name": "IMPORTANT", "type": "system"},
                {"id": "CATEGORY_PERSONAL", "name": "CATEGORY_PERSONAL", "type": "system"},
                {"id": "CATEGORY_SOCIAL", "name": "CATEGORY_SOCIAL", "type": "system"},
                {"id": "CATEGORY_PROMOTIONS", "name": "CATEGORY_PROMOTIONS", "type": "system"},
                {"id": "CATEGORY_UPDATES", "name": "CATEGORY_UPDATES", "type": "system"},
                {"id": "CATEGORY_FORUMS", "name": "CATEGORY_FORUMS", "type": "system"},
                {"id": "Label_1", "name": "Work/Clients", "type": "user"}
            ]}""";
        }
        if (method == "GET" && rest == "settings/sendAs") {
            this.send_as_requests++;
            var builder = new Json.Builder();
            builder.begin_object();
            builder.set_member_name("sendAs");
            builder.begin_array();
            builder.begin_object();
            builder.set_member_name("sendAsEmail");
            builder.add_string_value("alias@example.com");
            builder.set_member_name("displayName");
            builder.add_string_value("Alias Name");
            builder.set_member_name("isDefault");
            builder.add_boolean_value(false);
            builder.end_object();
            builder.begin_object();
            builder.set_member_name("sendAsEmail");
            builder.add_string_value("test@example.com");
            builder.set_member_name("displayName");
            builder.add_string_value(this.send_as_name);
            builder.set_member_name("isPrimary");
            builder.add_boolean_value(true);
            builder.set_member_name("isDefault");
            builder.add_boolean_value(true);
            builder.end_object();
            builder.end_array();
            builder.end_object();
            return Json.to_string(builder.get_root(), false);
        }
        if (method == "GET" && rest.has_prefix("labels/")) {
            this.label_requests++;
            string label = rest.substring("labels/".length);
            int total = 0;
            int unread = 0;
            foreach (var stored in this.messages.values) {
                if (label in stored.labels) {
                    total++;
                    if ("UNREAD" in stored.labels) {
                        unread++;
                    }
                }
            }
            unread += this.extra_unread.has_key(label) ? this.extra_unread.get(label) : 0;
            return """{"id": "%s", "messagesTotal": %d, "messagesUnread": %d}""".printf(
                label, total, unread
            );
        }
        if (method == "GET" && rest == "messages") {
            return list_messages(query);
        }
        if (method == "GET" && rest == "drafts") {
            var builder = new Json.Builder();
            builder.begin_object();
            builder.set_member_name("drafts");
            builder.begin_array();
            foreach (var entry in this.drafts.entries) {
                builder.begin_object();
                builder.set_member_name("id");
                builder.add_string_value(entry.key);
                builder.set_member_name("message");
                builder.begin_object();
                builder.set_member_name("id");
                builder.add_string_value(entry.value);
                builder.end_object();
                builder.end_object();
            }
            builder.end_array();
            builder.end_object();
            return Json.to_string(builder.get_root(), false);
        }
        if (method == "DELETE" && rest.has_prefix("drafts/")) {
            string draft_id = rest.substring("drafts/".length);
            string? message_id = this.drafts.get(draft_id);
            if (message_id == null) {
                respond(msg, 404, """{"error": {"message": "no draft"}}""");
                return null;
            }
            this.drafts.unset(draft_id);
            remove_message(message_id);
            msg.set_status(204, null);
            return null;
        }
        if (method == "GET" && rest == "history") {
            this.history_requests++;
            int64 start = int64.parse(query.get("startHistoryId"));
            if (start < this.min_history_id) {
                respond(msg, 404, """{"error": {"message": "history expired"}}""");
                return null;
            }
            var builder = new Json.Builder();
            builder.begin_object();
            builder.set_member_name("historyId");
            builder.add_string_value(this.history_id.to_string());
            builder.set_member_name("history");
            builder.begin_array();
            foreach (var record in this.history) {
                int64 id = int64.parse(record.get_object().get_string_member("id"));
                if (id > start) {
                    builder.add_value(record.copy());
                }
            }
            builder.end_array();
            builder.end_object();
            return Json.to_string(builder.get_root(), false);
        }
        if (method == "POST" && rest == "messages/batchModify") {
            var root = Json.from_string(body).get_object();
            var add_labels = string_array(root, "addLabelIds");
            var remove_labels = string_array(root, "removeLabelIds");
            foreach (string id in string_array(root, "ids")) {
                modify(id, add_labels, remove_labels);
            }
            msg.set_status(204, null);
            return null;
        }
        if (method == "POST" && rest == "messages/batchDelete") {
            var root = Json.from_string(body).get_object();
            foreach (string id in string_array(root, "ids")) {
                if (this.messages.has_key(id)) {
                    remove_message(id);
                }
            }
            msg.set_status(204, null);
            return null;
        }
        if (rest.has_prefix("messages/")) {
            string[] parts = rest.substring("messages/".length).split("/");
            Msg? message = this.messages.get(parts[0]);
            if (message == null) {
                respond(msg, 404, """{"error": {"message": "no message"}}""");
                return null;
            }
            if (method == "POST" && parts.length == 2 && parts[1] == "trash") {
                modify(message.id, { "TRASH" }, {});
                return message_json(message, "minimal");
            }
            if (method == "POST" && parts.length == 2 && parts[1] == "untrash") {
                modify(message.id, {}, { "TRASH" });
                return message_json(message, "minimal");
            }
            if (method == "GET" && parts.length == 1) {
                string format = query != null ? (query.get("format") ?? "full") : "full";
                return message_json(message, format);
            }
        }
        respond(msg, 404, """{"error": {"message": "unknown request"}}""");
        return null;
    }

    private string list_messages(GLib.HashTable<string,string>? query) {
        string? label = query != null ? query.get("labelIds") : null;
        bool spam_trash = query != null && query.get("includeSpamTrash") == "true";
        string? page = query != null ? query.get("pageToken") : null;

        var matching = new Gee.ArrayList<Msg>();
        foreach (var message in this.messages.values) {
            if (label != null && !(label in message.labels)) {
                continue;
            }
            if (!spam_trash &&
                ("SPAM" in message.labels || "TRASH" in message.labels)) {
                continue;
            }
            matching.add(message);
        }
        // Newest first, like Gmail
        matching.sort((a, b) => {
                return a.internal_date > b.internal_date ? -1 :
                    (a.internal_date < b.internal_date ? 1 : strcmp(a.id, b.id));
            });

        int start = page != null ? int.parse(page) : 0;
        int end = int.min(start + PAGE_SIZE, matching.size);
        var builder = new Json.Builder();
        builder.begin_object();
        builder.set_member_name("messages");
        builder.begin_array();
        for (int i = start; i < end; i++) {
            builder.begin_object();
            builder.set_member_name("id");
            builder.add_string_value(matching[i].id);
            builder.set_member_name("threadId");
            builder.add_string_value(matching[i].id);
            builder.end_object();
        }
        builder.end_array();
        if (end < matching.size) {
            builder.set_member_name("nextPageToken");
            builder.add_string_value(end.to_string());
        }
        builder.end_object();
        return Json.to_string(builder.get_root(), false);
    }

    private string message_json(Msg message, string format) {
        var builder = new Json.Builder();
        builder.begin_object();
        builder.set_member_name("id");
        builder.add_string_value(message.id);
        builder.set_member_name("threadId");
        builder.add_string_value(message.id);
        builder.set_member_name("labelIds");
        builder.begin_array();
        foreach (string label in message.labels) {
            builder.add_string_value(label);
        }
        builder.end_array();
        builder.set_member_name("internalDate");
        builder.add_string_value(message.internal_date.to_string());
        builder.set_member_name("historyId");
        builder.add_string_value(this.history_id.to_string());
        builder.set_member_name("sizeEstimate");
        builder.add_int_value(message.raw.length);
        if (format == "raw") {
            builder.set_member_name("raw");
            builder.add_string_value(base64url_encode(message.raw.data));
        }
        if (format == "metadata") {
            builder.set_member_name("payload");
            builder.begin_object();
            builder.set_member_name("headers");
            builder.begin_array();
            foreach (string line in message.raw.split("\r\n")) {
                if (line.has_prefix("From: ")) {
                    builder.begin_object();
                    builder.set_member_name("name");
                    builder.add_string_value("From");
                    builder.set_member_name("value");
                    builder.add_string_value(line.substring("From: ".length));
                    builder.end_object();
                }
            }
            builder.end_array();
            builder.end_object();
        }
        builder.end_object();
        return Json.to_string(builder.get_root(), false);
    }

    private static string[] string_array(Json.Object obj, string member) {
        string[] values = {};
        if (obj.has_member(member)) {
            foreach (var node in obj.get_array_member(member).get_elements()) {
                values += node.get_string();
            }
        }
        return values;
    }

    private static void respond(Soup.ServerMessage msg, uint status, string body) {
        msg.set_status(status, null);
        msg.set_response("application/json", Soup.MemoryUse.COPY, body.data);
    }

}


class Geary.GmailApi.AccountTest : TestCase {


    private GLib.File? tmp_dir = null;
    private FakeGmail? server = null;
    private AccountInformation? config = null;
    private TestMediator? mediator = null;
    private GmailApi.Account? account = null;


    public AccountTest() {
        base("Geary.GmailApi.AccountTest");
        add_test("full_sync", full_sync);
        add_test("paging_and_nested_labels", paging_and_nested_labels);
        add_test("mark_and_archive", mark_and_archive);
        add_test("archive_revoke", archive_revoke);
        add_test("trash_revoke_committed", trash_revoke_committed);
        add_test("trash_and_delete", trash_and_delete);
        add_test("incremental_sync", incremental_sync);
        add_test("server_unread_counts", server_unread_counts);
        add_test("sender_name_from_send_as", sender_name_from_send_as);
        add_test("sender_name_from_sent_mail", sender_name_from_sent_mail);
        add_test("sender_name_none", sender_name_none);
        add_test("sender_name_kept", sender_name_kept);
        add_test("send_as_name_selection", send_as_name_selection);
        add_test("poll_intervals", poll_intervals);
        add_test("active_syncs_at_once", active_syncs_at_once);
        add_test("quiet_poll", quiet_poll);
        add_test("counts_for_changed_labels", counts_for_changed_labels);
        add_test("history_expired", history_expired);
        add_test("remote_failure_reverts", remote_failure_reverts);
        add_test("token_refresh", token_refresh);
        add_test("drafts", drafts);
        add_test("send", send);
        add_test("restart_offline_folders", restart_offline_folders);
    }

    public override void set_up() throws GLib.Error {
        this.tmp_dir = GLib.File.new_for_path(
            GLib.DirUtils.make_tmp("geary-gmail-api-test-XXXXXX")
        );
        this.server = new FakeGmail();
        this.server.add("m1", 1700000100, { "INBOX", "UNREAD" }, false);
        this.server.add("m2", 1700000200, { "INBOX", "STARRED", "Label_1" }, false);
        this.server.add("m3", 1700000300, { "CATEGORY_SOCIAL" }, false);
        this.server.add("m4", 1700000050, { "TRASH" }, false);

        this.mediator = new TestMediator();
        this.config = new AccountInformation(
            "test",
            ServiceProvider.GMAIL,
            this.mediator,
            new RFC822.MailboxAddress(null, "test@example.com")
        );
        this.config.incoming.credentials = new Credentials(OAUTH2, "test@example.com");
        this.config.outgoing.credentials = new Credentials(OAUTH2, "test@example.com");
        this.config.prefetch_period_days = -1;

        open_account();
    }

    public override void tear_down() throws GLib.Error {
        close_account();
        this.server.stop();
        this.server = null;
        this.config = null;
        delete_file(this.tmp_dir);
        this.tmp_dir = null;
    }

    public void full_sync() throws GLib.Error {
        sync();

        var inbox = get_folder("INBOX");
        assert_equal<int?>(inbox.used_as, Geary.Folder.SpecialUse.INBOX);
        assert_equal<int?>(inbox.properties.email_total, 2);
        assert_equal<int?>(inbox.properties.email_unread, 1);
        assert_true(inbox is FolderSupport.Archive);

        var all_mail = get_folder("All Mail");
        assert_equal<int?>(all_mail.used_as, Geary.Folder.SpecialUse.ALL_MAIL);
        assert_equal<int?>(all_mail.properties.email_total, 3);
        assert_equal<int?>(all_mail.properties.email_unread, 1);
        assert_false(all_mail is FolderSupport.Archive);

        var trash = get_folder("Trash");
        assert_equal<int?>(trash.used_as, Geary.Folder.SpecialUse.TRASH);
        assert_equal<int?>(trash.properties.email_total, 1);
        assert_true(trash is FolderSupport.Empty);

        var starred = get_folder("Starred");
        assert_equal<int?>(starred.properties.email_total, 1);

        assert_true(get_folder("Drafts") is FolderSupport.Create);
        assert_equal<int?>(get_folder("Sent").used_as, Geary.Folder.SpecialUse.SENT);
        assert_equal<int?>(get_folder("Sent").properties.email_total, 0);

        // Category labels are not shown
        foreach (var folder in this.account.list_folders()) {
            assert_false(folder.path.name.has_prefix("CATEGORY"));
        }

        // Newest first, all fields available locally
        var emails = list(inbox);
        assert_equal<int?>(emails.size, 2);
        assert_equal(emails[0].subject.to_string(), "Message m2");
        assert_equal(emails[1].subject.to_string(), "Message m1");
        assert_true(emails[1].email_flags.is_unread());
        assert_true(emails[0].email_flags.is_flagged());
        assert_true(emails[0].fields.fulfills(Email.Field.ALL));

        // Same message in two folders is the same email
        var all = list(all_mail);
        bool found = false;
        foreach (var email in all) {
            if (email.id.equal_to(emails[0].id)) {
                found = true;
            }
        }
        assert_true(found);
    }

    public void paging_and_nested_labels() throws GLib.Error {
        for (int i = 0; i < 7; i++) {
            this.server.add("p%d".printf(i), 1600000000 + i, { "INBOX" }, false);
        }
        sync();

        assert_equal<int?>(get_folder("INBOX").properties.email_total, 9);

        var parent = get_folder("Work");
        assert_null(((GmailApi.Folder) parent).label_id);
        assert_true(parent.properties.has_children.is_certain());
        var nested = get_folder("Work", "Clients");
        assert_equal(((GmailApi.Folder) nested).label_id, "Label_1");
        assert_equal<int?>(nested.properties.email_total, 1);
        assert_true(nested is FolderSupport.Archive);
    }

    public void mark_and_archive() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        var emails = list(inbox);
        var m1 = emails[1];
        var m2 = emails[0];

        var flags_changed = new Gee.ArrayList<EmailIdentifier>();
        inbox.email_flags_changed.connect((map) => { flags_changed.add_all(map.keys); });

        ((FolderSupport.Mark) inbox).mark_email_async.begin(
            Collection.single(m1.id),
            null,
            new EmailFlags.with(EmailFlags.UNREAD),
            null,
            this.async_completion
        );
        ((FolderSupport.Mark) inbox).mark_email_async.end(async_result());
        assert_false("UNREAD" in this.server.messages.get("m1").labels);
        assert_equal<int?>(inbox.properties.email_unread, 0);
        wait_for(() => get_folder("All Mail").properties.email_unread == 0);
        assert_equal<int?>(flags_changed.size, 1);

        ((FolderSupport.Mark) inbox).mark_email_async.begin(
            Collection.single(m1.id),
            new EmailFlags.with(EmailFlags.FLAGGED),
            null,
            null,
            this.async_completion
        );
        ((FolderSupport.Mark) inbox).mark_email_async.end(async_result());
        assert_true("STARRED" in this.server.messages.get("m1").labels);
        assert_equal<int?>(get_folder("Starred").properties.email_total, 2);

        var removed = new Gee.ArrayList<EmailIdentifier>();
        inbox.email_removed.connect((ids) => { removed.add_all(ids); });
        ((FolderSupport.Archive) inbox).archive_email_async.begin(
            Collection.single(m2.id),
            null,
            this.async_completion
        );
        var revokable = ((FolderSupport.Archive) inbox).archive_email_async.end(
            async_result()
        );
        assert_non_null(revokable);
        assert_false("INBOX" in this.server.messages.get("m2").labels);
        assert_true("Label_1" in this.server.messages.get("m2").labels);
        assert_equal<int?>(inbox.properties.email_total, 1);
        assert_equal<int?>(removed.size, 1);
        assert_equal<int?>(get_folder("All Mail").properties.email_total, 3);

        close_folder(inbox);
    }

    public void archive_revoke() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        var m2 = list(inbox)[0];

        ((FolderSupport.Archive) inbox).archive_email_async.begin(
            Collection.single(m2.id),
            null,
            this.async_completion
        );
        var revokable = ((FolderSupport.Archive) inbox).archive_email_async.end(
            async_result()
        );
        assert_equal<int?>(inbox.properties.email_total, 1);

        revokable.revoke_async.begin(null, this.async_completion);
        revokable.revoke_async.end(async_result());
        assert_true("INBOX" in this.server.messages.get("m2").labels);
        assert_equal<int?>(inbox.properties.email_total, 2);
        assert_false(revokable.valid);

        close_folder(inbox);
    }

    // The client commits right after executing a command, and undoes
    // it using the revokable it gets from that
    public void trash_revoke_committed() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        var m2 = list(inbox)[0];

        ((FolderSupport.Move) inbox).move_email_async.begin(
            Collection.single(m2.id),
            get_folder("Trash").path,
            null,
            this.async_completion
        );
        var revokable = ((FolderSupport.Move) inbox).move_email_async.end(
            async_result()
        );

        Geary.Revokable? committed = null;
        revokable.committed.connect((updated) => { committed = updated; });
        revokable.commit_async.begin(null, this.async_completion);
        revokable.commit_async.end(async_result());
        assert_false(revokable.valid);
        assert_non_null(committed);
        assert_true(committed.valid);
        assert_true("TRASH" in this.server.messages.get("m2").labels);

        committed.revoke_async.begin(null, this.async_completion);
        committed.revoke_async.end(async_result());
        assert_false("TRASH" in this.server.messages.get("m2").labels);
        assert_true("INBOX" in this.server.messages.get("m2").labels);
        assert_equal<int?>(inbox.properties.email_total, 2);
        assert_false(committed.valid);

        close_folder(inbox);
    }

    public void trash_and_delete() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        var trash = get_folder("Trash");
        open_folder(inbox);
        var m1 = list(inbox)[1];

        ((FolderSupport.Move) inbox).move_email_async.begin(
            Collection.single(m1.id),
            trash.path,
            null,
            this.async_completion
        );
        ((FolderSupport.Move) inbox).move_email_async.end(async_result());
        assert_true("TRASH" in this.server.messages.get("m1").labels);
        assert_equal<int?>(inbox.properties.email_total, 1);
        assert_equal<int?>(trash.properties.email_total, 2);
        assert_equal<int?>(get_folder("All Mail").properties.email_total, 2);
        close_folder(inbox);

        open_folder(trash);
        var trashed = list(trash);
        assert_equal<int?>(trashed.size, 2);
        ((FolderSupport.Remove) trash).remove_email_async.begin(
            Collection.single(trashed[0].id),
            null,
            this.async_completion
        );
        ((FolderSupport.Remove) trash).remove_email_async.end(async_result());
        assert_equal<int?>(this.server.messages.size, 3);
        assert_equal<int?>(trash.properties.email_total, 1);

        ((FolderSupport.Empty) trash).empty_folder_async.begin(
            null, this.async_completion
        );
        ((FolderSupport.Empty) trash).empty_folder_async.end(async_result());
        assert_equal<int?>(this.server.messages.size, 2);
        assert_equal<int?>(trash.properties.email_total, 0);
        close_folder(trash);
    }

    public void incremental_sync() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        open_folder(inbox);

        var appended = new Gee.ArrayList<EmailIdentifier>();
        var locally_appended = new Gee.ArrayList<EmailIdentifier>();
        inbox.email_appended.connect((ids) => { appended.add_all(ids); });
        inbox.email_locally_appended.connect((ids) => { locally_appended.add_all(ids); });

        int before = this.server.requests - this.server.label_requests;
        this.server.add("m5", 1700000500, { "INBOX", "UNREAD" });
        this.server.modify("m1", { "STARRED" }, {});
        this.server.modify("m2", {}, { "INBOX" });
        this.server.remove_message("m3");
        sync();

        // Only history, one minimal fetch per changed message, and
        // one raw fetch for the new one, not a full re-list
        assert_true(
            this.server.requests - this.server.label_requests - before <= 5
        );

        assert_equal<int?>(inbox.properties.email_total, 2);
        assert_equal<int?>(inbox.properties.email_unread, 2);
        assert_equal<int?>(appended.size, 1);
        assert_equal<int?>(locally_appended.size, 1);
        var emails = list(inbox);
        assert_equal(emails[0].subject.to_string(), "Message m5");
        assert_equal(emails[1].subject.to_string(), "Message m1");
        assert_true(emails[1].email_flags.is_flagged());

        var all_mail = get_folder("All Mail");
        assert_equal<int?>(all_mail.properties.email_total, 3);
        foreach (var email in list(all_mail)) {
            assert_false(email.subject.to_string() == "Message m3");
        }
        assert_equal<int?>(get_folder("Starred").properties.email_total, 2);
        close_folder(inbox);

        // Categories are not folders; Important is
        foreach (var folder in this.account.list_folders()) {
            assert_false("CATEGORY" in folder.path.to_string());
        }
        assert_true(get_folder("Important") != null);
    }

    public void sender_name_from_send_as() throws GLib.Error {
        int changed = 0;
        this.config.changed.connect(() => { changed++; });
        sync();
        assert_equal(this.config.primary_mailbox.name, "Test Person");
        assert_equal(this.config.primary_mailbox.address, "test@example.com");
        assert_equal<int?>(changed, 1);
        assert_equal<int?>(this.server.send_as_requests, 1);

        // Done once: a name the user clears later is not refilled,
        // and the settings are not fetched again, even after a restart
        this.config.replace_sender(
            0, new RFC822.MailboxAddress(null, "test@example.com")
        );
        sync();
        close_account();
        open_account();
        sync();
        assert_true(this.config.primary_mailbox.name == null);
        assert_equal<int?>(this.server.send_as_requests, 1);
    }

    public void sender_name_from_sent_mail() throws GLib.Error {
        // Gmail leaves the send-as name empty when it uses the Google
        // account's name, so the name on sent mail is used
        this.server.send_as_name = "";
        var older = this.server.add("s1", 1700000400, { "SENT" }, false);
        older.raw = older.raw.replace(
            "From: Alice <alice@example.com>", "From: Sent Name <Test@Example.com>"
        );
        // Newest sent mail, but from an alias: skipped
        var alias = this.server.add("s2", 1700000500, { "SENT" }, false);
        alias.raw = alias.raw.replace(
            "From: Alice <alice@example.com>", "From: Alias Name <alias@example.com>"
        );
        sync();
        assert_equal(this.config.primary_mailbox.name, "Sent Name");
        assert_equal(this.config.primary_mailbox.address, "test@example.com");
    }

    public void sender_name_none() throws GLib.Error {
        // No name anywhere: the account is left without one
        this.server.send_as_name = "";
        int changed = 0;
        this.config.changed.connect(() => { changed++; });
        sync();
        assert_true(this.config.primary_mailbox.name == null);
        assert_equal<int?>(changed, 0);
    }

    public void sender_name_kept() throws GLib.Error {
        this.config.replace_sender(
            0, new RFC822.MailboxAddress("Chosen Name", "test@example.com")
        );
        int changed = 0;
        this.config.changed.connect(() => { changed++; });
        sync();
        assert_equal(this.config.primary_mailbox.name, "Chosen Name");
        assert_equal<int?>(changed, 0);
    }

    public void send_as_name_selection() throws GLib.Error {
        var parser = new Json.Parser();
        // Primary wins over default
        parser.load_from_data("""{"sendAs": [
            {"sendAsEmail": "a@example.com", "displayName": "Default", "isDefault": true},
            {"sendAsEmail": "b@example.com", "displayName": "Primary", "isPrimary": true}
        ]}""");
        assert_equal(
            Synchronizer.find_primary_send_as_name(parser.get_root(), "x@example.com"),
            "Primary"
        );
        // An empty primary name falls back to the default one
        parser.load_from_data("""{"sendAs": [
            {"sendAsEmail": "a@example.com", "displayName": "Default", "isDefault": true},
            {"sendAsEmail": "b@example.com", "displayName": "  ", "isPrimary": true}
        ]}""");
        assert_equal(
            Synchronizer.find_primary_send_as_name(parser.get_root(), "x@example.com"),
            "Default"
        );
        // No name anywhere
        parser.load_from_data("""{"sendAs": [
            {"sendAsEmail": "b@example.com", "isPrimary": true}
        ]}""");
        assert_true(
            Synchronizer.find_primary_send_as_name(parser.get_root(), "b@example.com") == null
        );
        parser.load_from_data("""{}""");
        assert_true(
            Synchronizer.find_primary_send_as_name(parser.get_root(), "b@example.com") == null
        );
    }

    public void server_unread_counts() throws GLib.Error {
        // Gmail has more unread mail than is stored locally, e.g.
        // older than the download window
        this.server.extra_unread.set("INBOX", 10);
        sync();
        var inbox = get_folder("INBOX");
        assert_equal<int?>(inbox.properties.email_total, 2);
        assert_equal<int?>(inbox.properties.email_unread, 11);

        // Local changes apply on top at once
        open_folder(inbox);
        var emails = list(inbox);
        Email? unread = null;
        foreach (var email in emails) {
            if (email.email_flags.is_unread()) {
                unread = email;
            }
        }
        ((FolderSupport.Mark) inbox).mark_email_async.begin(
            Geary.Collection.single(unread.id),
            null,
            new EmailFlags.with(EmailFlags.UNREAD),
            null,
            this.async_completion
        );
        ((FolderSupport.Mark) inbox).mark_email_async.end(async_result());
        assert_equal<int?>(inbox.properties.email_unread, 10);
        close_folder(inbox);
    }

    public void poll_intervals() throws GLib.Error {
        var synchronizer = this.account.synchronizer;
        assert_equal<uint?>(synchronizer.poll_interval, Synchronizer.POLL_INTERVAL_SEC);
        this.account.set_user_active(true);
        assert_equal<uint?>(
            synchronizer.poll_interval, Synchronizer.ACTIVE_POLL_INTERVAL_SEC
        );
        // Failures back off, up to a maximum
        synchronizer.consecutive_failures = 2;
        assert_equal<uint?>(
            synchronizer.poll_interval, Synchronizer.ACTIVE_POLL_INTERVAL_SEC * 4
        );
        synchronizer.consecutive_failures = 20;
        assert_equal<uint?>(
            synchronizer.poll_interval, Synchronizer.MAX_POLL_INTERVAL_SEC
        );
        synchronizer.consecutive_failures = 0;
        this.account.set_user_active(false);
        assert_equal<uint?>(synchronizer.poll_interval, Synchronizer.POLL_INTERVAL_SEC);
    }

    public void active_syncs_at_once() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        assert_equal<int?>(inbox.properties.email_total, 2);
        this.account.synchronizer.min_active_sync_gap = 0;

        // Becoming active picks up new mail without waiting for a poll
        this.server.add("m5", 1700000500, { "INBOX", "UNREAD" });
        this.account.set_user_active(true);
        wait_for(() => inbox.properties.email_total == 3);
        assert_equal<int?>(inbox.properties.email_total, 3);

        // Already active: no extra sync
        int history = this.server.history_requests;
        this.account.set_user_active(true);
        wait_for(() => false);
        assert_equal<int?>(this.server.history_requests, history);
    }

    public void quiet_poll() throws GLib.Error {
        sync();
        int progress = 0;
        this.account.background_progress.start.connect(() => { progress++; });
        int requests = this.server.requests;
        sync();
        // Just the history request: no counts, no progress shown
        assert_equal<int?>(this.server.requests - requests, 1);
        assert_equal<int?>(progress, 0);

        this.server.add("m5", 1700000500, { "INBOX" });
        sync();
        assert_equal<int?>(progress, 1);
    }

    public void counts_for_changed_labels() throws GLib.Error {
        sync();
        int before = this.server.label_requests;
        // m2 is in INBOX, STARRED and Label_1
        this.server.modify("m2", { "UNREAD" }, {});
        sync();
        // Counts are fetched only for the labels of the changed
        // message, not for every folder
        assert_equal<int?>(this.server.label_requests - before, 3);
        assert_equal<int?>(get_folder("INBOX").properties.email_unread, 2);
    }

    public void history_expired() throws GLib.Error {
        sync();
        this.server.add("m5", 1700000500, { "INBOX" });
        this.server.remove_message("m1");
        this.server.min_history_id = this.server.history_id + 1;
        sync();
        var inbox = get_folder("INBOX");
        assert_equal<int?>(inbox.properties.email_total, 2);
        assert_equal<int?>(inbox.properties.email_unread, 0);
    }

    public void remote_failure_reverts() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        var m2 = list(inbox)[0];

        this.server.reject_tokens = true;
        ((FolderSupport.Archive) inbox).archive_email_async.begin(
            Collection.single(m2.id),
            null,
            this.async_completion
        );
        try {
            ((FolderSupport.Archive) inbox).archive_email_async.end(async_result());
            assert_not_reached();
        } catch (ApiError.AUTHENTICATION_FAILED err) {
            // expected
        }
        assert_equal<int?>(inbox.properties.email_total, 2);
        assert_true("INBOX" in this.server.messages.get("m2").labels);
        close_folder(inbox);
    }

    public void token_refresh() throws GLib.Error {
        sync();
        int loads = this.mediator.loads;
        // Simulate an expired cached token
        this.account.client.reset_token();
        sync();
        assert_equal<int?>(this.mediator.loads, loads + 1);
        assert_equal(this.server.last_auth, "Bearer test-token");
    }

    public void drafts() throws GLib.Error {
        sync();
        var drafts = (FolderSupport.Create) get_folder("Drafts");
        open_folder(drafts);
        var message = new RFC822.Message.from_buffer(
            new Memory.StringBuffer(FakeGmail.make_raw("d1"))
        );
        drafts.create_email_async.begin(
            message, null, null, null, this.async_completion
        );
        EmailIdentifier? id = drafts.create_email_async.end(async_result());
        assert_non_null(id);
        assert_equal<int?>(this.server.drafts.size, 1);
        assert_equal<int?>(drafts.properties.email_total, 1);

        ((FolderSupport.Remove) drafts).remove_email_async.begin(
            Collection.single(id), null, this.async_completion
        );
        ((FolderSupport.Remove) drafts).remove_email_async.end(async_result());
        assert_equal<int?>(this.server.drafts.size, 0);
        assert_equal<int?>(drafts.properties.email_total, 0);
        close_folder(drafts);
    }

    public void send() throws GLib.Error {
        sync();
        var smtp = (Smtp.ClientService) this.account.outgoing;
        var sent_signal = 0;
        smtp.email_sent.connect(() => { sent_signal++; });

        var composed = new ComposedEmail(
            new GLib.DateTime.now_local(),
            new RFC822.MailboxAddresses.single(
                new RFC822.MailboxAddress(null, "test@example.com")
            )
        ).set_to(
            new RFC822.MailboxAddresses.single(
                new RFC822.MailboxAddress(null, "bob@example.com")
            )
        ).set_bcc(
            new RFC822.MailboxAddresses.single(
                new RFC822.MailboxAddress(null, "secret@example.com")
            )
        ).set_subject("Sent via API");
        composed.body_text = "Hello Bob";

        smtp.send_email.begin(composed, null, this.async_completion);
        smtp.send_email.end(async_result());

        wait_for(() => this.server.sent.size == 1 && sent_signal == 1);
        assert_equal<int?>(this.server.sent.size, 1);
        string raw = this.server.sent[0];
        assert_true("Subject: Sent via API" in raw);
        assert_true("bob@example.com" in raw);
        // Bcc must be passed to Gmail so it can deliver it
        assert_true("secret@example.com" in raw);

        // Sent mail is synced back down
        wait_for(() => get_folder("Sent").properties.email_total == 1);
        assert_equal<int?>(get_folder("Sent").properties.email_total, 1);
    }

    public void restart_offline_folders() throws GLib.Error {
        sync();
        close_account();
        this.server.stop();

        // Folders and mail are available before the server is
        // reached
        open_account(false);
        var inbox = get_folder("INBOX");
        assert_equal<int?>(inbox.properties.email_total, 2);
        open_folder(inbox);
        assert_equal<int?>(
            list(inbox, Geary.Folder.ListFlags.LOCAL_ONLY).size, 2
        );
        close_folder(inbox);
    }

    private void open_account(bool start = true) throws GLib.Error {
        var local = new ImapDB.Account(
            this.config,
            this.tmp_dir,
            GLib.File.new_for_path(Config.SOURCE_ROOT_DIR).get_child("sql")
        );
        var endpoint = new Endpoint(
            new GLib.NetworkAddress("127.0.0.1", (uint16) this.server.port),
            TlsNegotiationMethod.NONE,
            5
        );
        this.account = new GmailApi.Account(this.config, local, endpoint);
        this.account.client.base_url = this.server.base_url;
        this.account.client.token_source = new MediatorTokenSource(this.config);
        this.account.open_async.begin(null, this.async_completion);
        this.account.open_async.end(async_result());
        if (start) {
            this.account.synchronizer.start();
        }
    }

    private void close_account() throws GLib.Error {
        if (this.account != null) {
            this.account.close_async.begin(null, this.async_completion);
            this.account.close_async.end(async_result());
            this.account = null;
        }
    }

    private void sync() throws GLib.Error {
        this.account.synchronizer.sync_now.begin(null, this.async_completion);
        this.account.synchronizer.sync_now.end(async_result());
    }

    private Geary.Folder get_folder(string name, string? child = null)
        throws GLib.Error {
        FolderPath path = this.account.local.imap_folder_root.get_child(name);
        if (child != null) {
            path = path.get_child(child);
        }
        return this.account.get_folder(path);
    }

    private void open_folder(Geary.Folder folder) throws GLib.Error {
        folder.open_async.begin(NONE, null, this.async_completion);
        folder.open_async.end(async_result());
    }

    private void close_folder(Geary.Folder folder) throws GLib.Error {
        folder.close_async.begin(null, this.async_completion);
        folder.close_async.end(async_result());
    }

    private Gee.List<Email> list(Geary.Folder folder,
                                 Geary.Folder.ListFlags flags = NONE)
        throws GLib.Error {
        bool opened = false;
        if (folder.get_open_state() == CLOSED) {
            open_folder(folder);
            opened = true;
        }
        folder.list_email_by_id_async.begin(
            null, 100, Email.Field.ALL, flags, null, this.async_completion
        );
        Gee.List<Email>? list = folder.list_email_by_id_async.end(async_result());
        if (opened) {
            close_folder(folder);
        }
        return list ?? new Gee.ArrayList<Email>();
    }

    private void wait_for(owned GLib.SourceFunc condition) {
        int64 deadline = GLib.get_monotonic_time() + 5 * GLib.TimeSpan.SECOND;
        uint tick = GLib.Timeout.add(20, () => GLib.Source.CONTINUE);
        while (!condition() && GLib.get_monotonic_time() < deadline) {
            GLib.MainContext.default().iteration(true);
        }
        GLib.Source.remove(tick);
    }

}
