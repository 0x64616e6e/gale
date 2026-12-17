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

    /** A user label. */
    public class UserLabel {
        public string id;
        public string name;
        public string? background = null;
        public string? text = null;
        public string list_visibility = "labelShow";
        public string message_visibility = "show";

        public UserLabel(string id, string name) {
            this.id = id;
            this.name = name;
        }
    }

    public Gee.List<UserLabel> user_labels = new Gee.ArrayList<UserLabel>();
    /** Bodies of all batchModify requests. */
    public Gee.List<string> batch_modifies = new Gee.ArrayList<string>();
    /** Rejects batchModify requests with a client error. */
    public bool reject_modify = false;
    /** If true, the next batchModify request is held. */
    public bool hold_modify = false;
    /** The held batchModify request. */
    public Soup.ServerMessage? held = null;
    private string held_body = "";
    /** Message for which minimal requests are refused. */
    public string? refuse_minimal = null;
    /** If true, a null colour is ignored rather than clearing it. */
    public bool ignore_null_color = false;
    /** Signature of the primary send-as address. */
    public string send_as_signature = "";
    /** Verification status of the second send-as address, if not null. */
    public string? alias_status = null;
    /** Answers requests to list messages with a server error. */
    public bool fail_lists = false;
    /** Queries of all requests to list messages. */
    public Gee.List<string> list_queries = new Gee.ArrayList<string>();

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
        this.user_labels.add(new UserLabel("Label_1", "Work/Clients"));
        this.server = new Soup.Server("server-header", "fake-gmail");
        this.server.add_handler(null, handle);
        this.server.listen_local(0, Soup.ServerListenOptions.IPV4_ONLY);
        this.port = this.server.get_uris().data.get_port();
    }

    public void stop() {
        this.server.disconnect();
    }

    /** Carries out the held request. */
    public void release_held() {
        var msg = this.held;
        this.held = null;
        batch_modify(this.held_body);
        msg.set_status(204, null);
        msg.unpause();
    }

    private void batch_modify(string body) {
        var root = Json.from_string(body).get_object();
        var add_labels = string_array(root, "addLabelIds");
        var remove_labels = string_array(root, "removeLabelIds");
        foreach (string id in string_array(root, "ids")) {
            modify(id, add_labels, remove_labels);
        }
    }

    /** Rejects the held request. */
    public void reject_held() {
        var msg = this.held;
        this.held = null;
        respond(msg, 400, """{"error": {"message": "rejected"}}""");
        msg.unpause();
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
            var user = new GLib.StringBuilder();
            foreach (var label in this.user_labels) {
                user.append(",\n");
                user.append(label_json(label));
            }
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
                {"id": "CATEGORY_FORUMS", "name": "CATEGORY_FORUMS", "type": "system"}
            """ + user.str + "]}";
        }
        if (method == "POST" && rest == "labels") {
            var obj = Json.from_string(body).get_object();
            string name = obj.get_string_member("name");
            foreach (var label in this.user_labels) {
                if (label.name == name) {
                    respond(msg, 409, """{"error": {"message": "label exists"}}""");
                    return null;
                }
            }
            if (name.down() == "inbox/reserved") {
                respond(msg, 400, """{"error": {"message": "invalid name"}}""");
                return null;
            }
            var created = new UserLabel("Label_%d".printf(this.next_id++), name);
            update_label(created, obj);
            this.user_labels.add(created);
            return label_json(created);
        }
        if ((method == "PATCH" || method == "PUT") &&
            rest.has_prefix("labels/")) {
            string id = rest.substring("labels/".length);
            foreach (var label in this.user_labels) {
                if (label.id == id) {
                    var obj = Json.from_string(body).get_object();
                    if (method == "PUT") {
                        assert(obj.get_string_member("name") == label.name);
                        if (!obj.has_member("color")) {
                            label.background = null;
                        }
                    }
                    if (!(this.ignore_null_color && method == "PATCH")) {
                        update_label(label, obj);
                    }
                    return label_json(label);
                }
            }
            respond(msg, 404, """{"error": {"message": "no label"}}""");
            return null;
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
            if (this.alias_status != null) {
                builder.set_member_name("verificationStatus");
                builder.add_string_value(this.alias_status);
            }
            builder.end_object();
            builder.begin_object();
            builder.set_member_name("sendAsEmail");
            builder.add_string_value("test@example.com");
            builder.set_member_name("displayName");
            builder.add_string_value(this.send_as_name);
            builder.set_member_name("signature");
            builder.add_string_value(this.send_as_signature);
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
        if (method == "GET" && rest == "messages" && this.fail_lists) {
            respond(msg, 400, """{"error": {"message": "failed"}}""");
            return null;
        }
        if (method == "GET" && rest == "messages") {
            return list_messages(msg.get_uri().get_query() ?? "");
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
            this.batch_modifies.add(body);
            if (this.hold_modify) {
                this.hold_modify = false;
                this.held = msg;
                this.held_body = body;
                msg.pause();
                return null;
            }
            if (this.reject_modify) {
                respond(msg, 400, """{"error": {"message": "rejected"}}""");
                return null;
            }
            batch_modify(body);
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
                modify(message.id, { "TRASH" }, { "INBOX" });
                return message_json(message, "minimal");
            }
            if (method == "POST" && parts.length == 2 && parts[1] == "untrash") {
                modify(message.id, {}, { "TRASH" });
                return message_json(message, "minimal");
            }
            if (method == "GET" && parts.length == 1) {
                string format = query != null ? (query.get("format") ?? "full") : "full";
                if (format == "minimal" && message.id == this.refuse_minimal) {
                    respond(msg, 400, """{"error": {"message": "refused"}}""");
                    return null;
                }
                return message_json(message, format);
            }
        }
        respond(msg, 404, """{"error": {"message": "unknown request"}}""");
        return null;
    }

    private static string label_json(UserLabel label) {
        string color = "";
        if (label.background != null) {
            color = """, "color": {"backgroundColor": "%s", "textColor": "%s"}""".printf(
                label.background, label.text
            );
        }
        return """{"id": "%s", "name": "%s", "type": "user",
            "labelListVisibility": "%s", "messageListVisibility": "%s"%s}""".printf(
            label.id, label.name, label.list_visibility,
            label.message_visibility, color
        );
    }

    private static void update_label(UserLabel label, Json.Object obj) {
        if (obj.has_member("color")) {
            if (obj.get_null_member("color")) {
                label.background = null;
                label.text = null;
            } else {
                var color = obj.get_object_member("color");
                label.background = color.get_string_member("backgroundColor");
                label.text = color.get_string_member("textColor");
            }
        }
    }

    /** Determines if a message matches all supported search terms. */
    private static bool matches(Msg message, string terms) {
        foreach (string term in terms.split(" ")) {
            if (term.has_prefix("before:")) {
                if (message.internal_date / 1000 >=
                    int64.parse(term.substring("before:".length))) {
                    return false;
                }
            } else if (term.has_prefix("after:")) {
                if (message.internal_date / 1000 <
                    int64.parse(term.substring("after:".length))) {
                    return false;
                }
            } else if (term.has_prefix("-category:")) {
                string category = term.substring("-category:".length).up();
                if ("CATEGORY_" + category in message.labels) {
                    return false;
                }
            }
        }
        return true;
    }

    private string list_messages(string query) throws GLib.Error {
        this.list_queries.add(query);
        var labels = new Gee.ArrayList<string>();
        bool spam_trash = false;
        string? page = null;
        string terms = "";
        var iter = GLib.UriParamsIter(query);
        string? name;
        string? value;
        while (iter.next(out name, out value)) {
            switch (name) {
            case "labelIds":
                labels.add(value);
                break;
            case "includeSpamTrash":
                spam_trash = value == "true";
                break;
            case "pageToken":
                page = value;
                break;
            case "q":
                terms = value;
                break;
            }
        }

        var matching = new Gee.ArrayList<Msg>();
        foreach (var message in this.messages.values) {
            if (!message.labels.contains_all(labels) || !matches(message, terms)) {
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
        add_test("move_revoke", move_revoke);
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
        add_test("labels", labels);
        add_test("label_folders", label_folders);
        add_test("labels_refreshed", labels_refreshed);
        add_test("labels_restart", labels_restart);
        add_test("labels_upgrade", labels_upgrade);
        add_test("label_renamed", label_renamed);
        add_test("label_created_remotely", label_created_remotely);
        add_test("email_labels", email_labels);
        add_test("change_email_labels", change_email_labels);
        add_test("change_email_labels_committed", change_email_labels_committed);
        add_test("change_email_labels_rejected", change_email_labels_rejected);
        add_test("change_email_labels_invalid", change_email_labels_invalid);
        add_test("create_label", create_label);
        add_test("set_label_color", set_label_color);
        add_test("conversation_labels", conversation_labels);
        add_test("categories", categories);
        add_test("category_changes", category_changes);
        add_test("category_full_sync", category_full_sync);
        add_test("category_operations", category_operations);
        add_test("category_conversations", category_conversations);
        add_test("category_older_mail", category_older_mail);
        add_test("category_older_unread", category_older_unread);
        add_test("older_mail_gap", older_mail_gap);
        add_test("change_email_labels_rejected_late", change_email_labels_rejected_late);
        add_test("clear_label_color", clear_label_color);
        add_test("interrupted_sync", interrupted_sync);
        add_test("relabelled_old_mail", relabelled_old_mail);
        add_test("full_sync_older_mail", full_sync_older_mail);
        add_test("full_sync_trashed_labels", full_sync_trashed_labels);
        add_test("older_mail_bounded", older_mail_bounded);
        add_test("send_as", send_as);
        add_test("older_mail_retried", older_mail_retried);
        add_test("change_email_labels_revoke_committed", change_email_labels_revoke_committed);
        add_test("archive_revoke_restores", archive_revoke_restores);
        add_test("sync_while_changing", sync_while_changing);
        add_test("search_server", search_server);
        add_test("search_replaced", search_replaced);
        add_test("search_folders", search_folders);
        add_test("search_unlabelled", search_unlabelled);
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

    public void move_revoke() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        var ids = new Gee.ArrayList<EmailIdentifier>();
        foreach (var email in list(inbox)) {
            ids.add(email.id);
        }

        ((FolderSupport.Move) inbox).move_email_async.begin(
            ids,
            get_folder("Work", "Clients").path,
            null,
            this.async_completion
        );
        var revokable = ((FolderSupport.Move) inbox).move_email_async.end(
            async_result()
        );
        assert_equal<int?>(inbox.properties.email_total, 0);

        revokable.revoke_async.begin(null, this.async_completion);
        revokable.revoke_async.end(async_result());
        assert_equal<int?>(inbox.properties.email_total, 2);
        assert_false("Label_1" in this.server.messages.get("m1").labels);
        // Already had it before being moved
        assert_true("Label_1" in this.server.messages.get("m2").labels);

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

    public void label_folders() throws GLib.Error {
        sync();
        var labels = (AccountSupport.Labels) this.account;
        var folder = get_folder("Work", "Clients");
        var label = labels.get_label("Label_1");

        assert_true(labels.get_label_folder(label) == folder);
        assert_true(labels.get_folder_label(folder) == label);
        assert_equal(
            labels.get_folder_label(get_folder("INBOX")).id, "INBOX"
        );
        // Only made to contain the nested label, and not a label at all
        assert_null(labels.get_folder_label(get_folder("Work")));
        assert_null(labels.get_folder_label(get_folder("All Mail")));
    }

    public void change_email_labels_committed() throws GLib.Error {
        sync();
        var labels = (AccountSupport.Labels) this.account;
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        var ids = new Gee.ArrayList<EmailIdentifier>();
        foreach (var email in list(inbox)) {
            ids.add(email.id);
        }
        close_folder(inbox);

        labels.change_email_labels.begin(
            ids, Collection.single(labels.get_label("Label_1")), null, null,
            this.async_completion
        );
        var revokable = labels.change_email_labels.end(async_result());
        assert_true("Label_1" in this.server.messages.get("m1").labels);

        Geary.Revokable? committed = null;
        revokable.committed.connect((updated) => { committed = updated; });
        revokable.commit_async.begin(null, this.async_completion);
        revokable.commit_async.end(async_result());
        assert_false(revokable.valid);
        assert_non_null(committed);
        assert_true(committed.valid);

        committed.revoke_async.begin(null, this.async_completion);
        committed.revoke_async.end(async_result());
        assert_false("Label_1" in this.server.messages.get("m1").labels);
        // Already had it
        assert_true("Label_1" in this.server.messages.get("m2").labels);
        assert_false(committed.valid);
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

        // Done once: a name the user clears later is not refilled, even
        // after a restart
        this.config.replace_sender(
            0, new RFC822.MailboxAddress(null, "test@example.com")
        );
        sync();
        close_account();
        open_account();
        sync();
        assert_true(this.config.primary_mailbox.name == null);
        // Fetched again only since the account was re-opened
        assert_equal<int?>(this.server.send_as_requests, 2);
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

    public void labels() throws GLib.Error {
        var work = this.server.user_labels[0];
        work.background = "#16A766";
        work.text = "#ffffff";
        var hidden = new FakeGmail.UserLabel("Label_2", "Hidden");
        hidden.list_visibility = "labelHide";
        this.server.user_labels.add(hidden);
        var quiet = new FakeGmail.UserLabel("Label_3", "quiet");
        quiet.message_visibility = "hide";
        this.server.user_labels.add(quiet);
        this.server.user_labels.add(new FakeGmail.UserLabel("Label_4", "Alpha"));

        int changed = 0;
        this.account.labels_changed.connect(() => { changed++; });
        sync();
        assert_equal<int?>(changed, 1);

        // Neither hidden nor system labels, sorted ignoring case
        var all = this.account.list_labels();
        assert_equal<int?>(all.size, 3);
        assert_equal(all[0].name, "Alpha");
        assert_equal(all[1].name, "quiet");
        assert_equal(all[2].name, "Work/Clients");
        assert_equal(all[2].display_name, "Clients");
        assert_equal(all[2].id, "Label_1");
        assert_true(all[2].is_user_label);
        assert_equal(all[2].color.background, "#16a766");
        assert_equal(all[2].color.text, "#ffffff");
        assert_null(all[0].color);
        assert_true(all[0].is_shown_on_email);
        assert_false(all[1].is_shown_on_email);

        assert_true(this.account.get_label("Label_1") == all[2]);
        assert_null(this.account.get_label("Label_2"));
        assert_false(this.account.get_label("INBOX").is_user_label);

        // Nothing changed
        this.account.synchronizer.details_max_age = 0;
        sync();
        assert_equal<int?>(changed, 1);
    }

    public void labels_refreshed() throws GLib.Error {
        sync();
        var label = this.account.get_label("Label_1");
        int changed = 0;
        this.account.labels_changed.connect(() => { changed++; });

        // Not in the history, so found only by the regular refresh
        this.server.user_labels[0].background = "#4986e7";
        this.server.user_labels[0].text = "#ffffff";
        sync();
        assert_equal<int?>(changed, 0);
        this.account.synchronizer.details_max_age = 0;
        sync();
        assert_equal<int?>(changed, 1);
        assert_equal(label.color.background, "#4986e7");
        assert_true(this.account.get_label("Label_1") == label);

        this.server.user_labels.clear();
        sync();
        assert_equal<int?>(changed, 2);
        assert_true(this.account.list_labels().is_empty);
        assert_null(this.account.get_label("Label_1"));
        // Still has the label's id, but it means nothing now
        assert_true(labels_of(get_email("m2").id).is_empty);
    }

    public void labels_restart() throws GLib.Error {
        this.server.user_labels[0].background = "#4986e7";
        this.server.user_labels[0].text = "#ffffff";
        this.server.user_labels[0].message_visibility = "hide";
        sync();
        close_account();

        // There as soon as the account has opened
        this.account = new_account();
        int at_opened = 0;
        this.account.opened.connect(() => {
            at_opened = this.account.list_labels().size;
        });
        this.account.open_async.begin(null, this.async_completion);
        this.account.open_async.end(async_result());
        assert_equal<int?>(at_opened, 1);
        var label = this.account.list_labels()[0];
        assert_equal(label.name, "Work/Clients");
        assert_equal(label.color.background, "#4986e7");
        assert_false(label.is_shown_on_email);
        assert_equal<int?>(labels_of(get_email("m2").id).size, 1);

        // Counts are also there before the first sync
        assert_equal<int?>(
            get_category(PRIMARY).properties.email_unread, 1
        );
    }

    public void labels_upgrade() throws GLib.Error {
        sync();
        close_account();

        // Restore the tables to what they were like in version 1
        var db = new Geary.Db.Database.persistent(
            this.tmp_dir.get_child("geary.db")
        );
        db.open.begin(NONE, null, this.async_completion);
        db.open.end(async_result());
        db.exec("DROP TABLE GmailApiSendAsTable");
        db.exec("DROP TABLE GmailApiLabelTable");
        db.exec("""
            CREATE TABLE GmailApiLabelTable (
                label_id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                is_system INTEGER NOT NULL DEFAULT 0
            )
        """);
        db.exec("""
            INSERT INTO GmailApiLabelTable (label_id, name, is_system) VALUES
                ('INBOX', 'INBOX', 1), ('Label_1', 'Work/Clients', 0)
        """);
        db.exec("DELETE FROM GmailApiStateTable WHERE key='schema_version'");
        // Messages without a body had no preview, so were not listed
        db.exec(
            "UPDATE MessageTable SET preview = NULL, fields = fields & ~%d ".printf(
                Email.Field.PREVIEW
            ) + "WHERE subject = 'Message m1'"
        );
        db.close();

        this.server.user_labels[0].background = "#4986e7";
        this.server.user_labels[0].text = "#ffffff";
        this.server.history_requests = 0;
        open_account(false);
        var label = this.account.list_labels()[0];
        assert_equal(label.name, "Work/Clients");
        assert_true(label.is_shown_on_email);
        assert_null(label.color);
        assert_equal<int?>(get_folder("INBOX").properties.email_total, 2);
        assert_equal(subjects(get_folder("INBOX")), "m2 m1");

        // Colours are picked up at once, without another full sync
        int lists = this.server.list_queries.size;
        this.account.synchronizer.start();
        sync();
        assert_equal(label.color.background, "#4986e7");
        assert_equal<int?>(this.server.list_queries.size, lists);
        assert_equal<int?>(this.account.list_send_as_addresses().size, 2);
    }

    public void label_renamed() throws GLib.Error {
        sync();
        this.server.user_labels[0].name = "Renamed";
        this.account.synchronizer.details_max_age = 0;
        sync();
        assert_equal(this.account.get_label("Label_1").name, "Renamed");
        // Mail must not be lost with the old folder
        assert_equal<int?>(get_folder("Renamed").properties.email_total, 1);
        assert_equal(list(get_folder("Renamed"))[0].subject.to_string(), "Message m2");
    }

    public void label_created_remotely() throws GLib.Error {
        sync();
        this.server.user_labels.add(new FakeGmail.UserLabel("Label_9", "New"));
        this.server.modify("m1", { "Label_9" }, {});
        sync();
        assert_equal(labels_of(get_email("m1").id)[0].name, "New");
        assert_equal<int?>(get_folder("New").properties.email_total, 1);
    }

    public void email_labels() throws GLib.Error {
        this.server.user_labels.add(new FakeGmail.UserLabel("Label_2", "Alpha"));
        this.server.modify("m2", { "Label_2" }, {});
        sync();
        var m1 = get_email("m1").id;
        var m2 = get_email("m2").id;

        var ids = new Gee.ArrayList<EmailIdentifier>();
        ids.add(m1);
        ids.add(m2);
        ids.add(new Mock.EmailIdentifer(1));
        this.account.get_email_labels.begin(ids, null, this.async_completion);
        var labels = this.account.get_email_labels.end(async_result());
        assert_equal<int?>(labels.size, 2);
        assert_equal<int?>(labels.get(m1).size, 0);
        assert_equal<int?>(labels.get(m2).size, 2);
        assert_equal(labels.get(m2)[0].name, "Alpha");
        assert_equal(labels.get(m2)[1].name, "Work/Clients");

        var changed = new Gee.HashMap<EmailIdentifier,Gee.List<EmailLabel>>();
        int signals = 0;
        this.account.email_labels_changed.connect((map) => {
            changed.set_all(map);
            signals++;
        });
        this.server.modify("m1", { "Label_1" }, {});
        this.server.modify("m2", {}, { "Label_2" });
        this.server.add("m5", 1700000500, { "INBOX", "Label_1" });
        sync();
        assert_equal<int?>(signals, 1);
        assert_equal<int?>(changed.size, 2);
        assert_equal(changed.get(m1)[0].name, "Work/Clients");
        assert_equal<int?>(changed.get(m2).size, 1);

        // Neither flags nor system labels count
        this.server.modify("m1", {}, { "UNREAD" });
        this.server.modify("m1", { "IMPORTANT" }, {});
        sync();
        assert_equal<int?>(signals, 1);
    }

    public void change_email_labels() throws GLib.Error {
        this.server.user_labels.add(new FakeGmail.UserLabel("Label_2", "Alpha"));
        this.server.user_labels.add(new FakeGmail.UserLabel("Label_3", "Beta"));
        this.server.modify("m1", { "Label_2" }, {});
        sync();
        var m1 = get_email("m1").id;
        var m2 = get_email("m2").id;
        var ids = new Gee.ArrayList<EmailIdentifier>();
        ids.add(m1);
        ids.add(m2);
        var add = new Gee.ArrayList<EmailLabel>();
        add.add(this.account.get_label("Label_2"));
        add.add(this.account.get_label("Label_3"));
        var remove = new Gee.ArrayList<EmailLabel>();
        remove.add(this.account.get_label("Label_1"));
        int signals = 0;
        this.account.email_labels_changed.connect((map) => { signals += map.size; });

        // No folder is open
        this.account.change_email_labels.begin(
            ids, add, remove, null, this.async_completion
        );
        var revokable = this.account.change_email_labels.end(async_result());
        assert_non_null(revokable);
        assert_equal<int?>(signals, 2);
        assert_equal<int?>(this.server.batch_modifies.size, 1);
        var body = Json.from_string(this.server.batch_modifies[0]).get_object();
        assert_equal<uint?>(body.get_array_member("ids").get_length(), 2);
        assert_equal<uint?>(body.get_array_member("addLabelIds").get_length(), 2);
        assert_equal<uint?>(body.get_array_member("removeLabelIds").get_length(), 1);
        assert_equal<int?>(labels_of(m1).size, 2);
        assert_equal<int?>(labels_of(m2).size, 2);
        assert_false("Label_1" in this.server.messages.get("m2").labels);
        assert_equal<int?>(get_folder("Alpha").properties.email_total, 2);
        assert_equal<int?>(get_folder("Work", "Clients").properties.email_total, 0);

        // Undo restores what each had: m1 already had Label_2, and only
        // m2 had Label_1
        revokable.revoke_async.begin(null, this.async_completion);
        revokable.revoke_async.end(async_result());
        assert_false(revokable.valid);
        assert_true("Label_2" in this.server.messages.get("m1").labels);
        assert_false("Label_1" in this.server.messages.get("m1").labels);
        assert_false("Label_3" in this.server.messages.get("m1").labels);
        assert_false("Label_2" in this.server.messages.get("m2").labels);
        assert_true("Label_1" in this.server.messages.get("m2").labels);
        assert_equal(labels_of(m1)[0].name, "Alpha");
        assert_equal(labels_of(m2)[0].name, "Work/Clients");
        assert_true("INBOX" in this.server.messages.get("m1").labels);

        // Nothing to do, so no request
        int requests = this.server.batch_modifies.size;
        this.account.change_email_labels.begin(
            Collection.single(m2), null, add, null, this.async_completion
        );
        assert_null(this.account.change_email_labels.end(async_result()));
        assert_equal<int?>(this.server.batch_modifies.size, requests);
    }

    public void change_email_labels_rejected() throws GLib.Error {
        sync();
        var m1 = get_email("m1").id;
        var seen = new Gee.ArrayList<int?>();
        this.account.email_labels_changed.connect((map) => {
            seen.add(map.get(m1).size);
        });
        this.server.reject_modify = true;
        this.account.change_email_labels.begin(
            Collection.single(m1),
            Collection.single(this.account.get_label("Label_1")),
            null, null, this.async_completion
        );
        try {
            this.account.change_email_labels.end(async_result());
            assert_not_reached();
        } catch (ApiError.BAD_REQUEST err) {
            // expected
        }
        // Applied at once, then undone
        assert_equal<int?>(seen.size, 2);
        assert_equal<int?>(seen[0], 1);
        assert_equal<int?>(seen[1], 0);
        assert_true(labels_of(m1).is_empty);
        assert_equal<int?>(get_folder("Work", "Clients").properties.email_total, 1);
    }

    public void change_email_labels_invalid() throws GLib.Error {
        sync();
        var invalid = new EmailLabel[] {
            new EmailLabel("Label_1", "Work/Clients", true),
            this.account.get_label("TRASH"),
            this.account.get_label("SENT")
        };
        foreach (var label in invalid) {
            this.account.change_email_labels.begin(
                Collection.single(get_email("m1").id),
                Collection.single(label),
                null, null, this.async_completion
            );
            try {
                this.account.change_email_labels.end(async_result());
                assert_not_reached();
            } catch (EngineError.BAD_PARAMETERS err) {
                // expected
            }
        }
        assert_true(this.server.batch_modifies.is_empty);
    }

    public void create_label() throws GLib.Error {
        sync();
        int changed = 0;
        this.account.labels_changed.connect(() => { changed++; });
        this.account.create_label.begin(
            " Work/New ", this.account.list_label_colors()[1], null,
            this.async_completion
        );
        var label = this.account.create_label.end(async_result());
        assert_equal(label.name, "Work/New");
        assert_equal(label.display_name, "New");
        assert_equal(label.color.background, "#b6cff5");
        assert_equal<int?>(this.server.user_labels.size, 2);
        assert_equal(this.server.user_labels[1].background, "#b6cff5");
        assert_true(label in this.account.list_labels());
        assert_equal<int?>(changed, 1);
        assert_equal<int?>(get_folder("Work", "New").properties.email_total, 0);

        // Usable at once
        this.account.change_email_labels.begin(
            Collection.single(get_email("m1").id), Collection.single(label),
            null, null, this.async_completion
        );
        this.account.change_email_labels.end(async_result());
        assert_equal<int?>(get_folder("Work", "New").properties.email_total, 1);

        foreach (string name in new string[] {
                "work/new", "", "  ", "a//b", "/a", "Inbox/Reserved"
            }) {
            this.account.create_label.begin(name, null, null, this.async_completion);
            try {
                this.account.create_label.end(async_result());
                assert_not_reached();
            } catch (EngineError.ALREADY_EXISTS err) {
                assert_equal(name, "work/new");
            } catch (EngineError.BAD_PARAMETERS err) {
                assert_false(name == "work/new");
            }
        }

        // Exists on the server, but not known here yet
        this.server.user_labels.add(new FakeGmail.UserLabel("Label_8", "Other"));
        this.account.create_label.begin("Other", null, null, this.async_completion);
        try {
            this.account.create_label.end(async_result());
            assert_not_reached();
        } catch (EngineError.ALREADY_EXISTS err) {
            // expected
        }
    }

    public void set_label_color() throws GLib.Error {
        sync();
        var label = this.account.get_label("Label_1");
        int changed = 0;
        this.account.labels_changed.connect(() => { changed++; });
        this.account.set_label_color.begin(
            label, this.account.list_label_colors()[0], null, this.async_completion
        );
        this.account.set_label_color.end(async_result());
        assert_equal(label.color.background, "#e7e7e7");
        assert_equal(this.server.user_labels[0].text, "#464646");
        assert_equal<int?>(changed, 1);
        // Mail is not affected
        assert_equal<int?>(get_folder("Work", "Clients").properties.email_total, 1);

        this.account.set_label_color.begin(label, null, null, this.async_completion);
        this.account.set_label_color.end(async_result());
        assert_null(label.color);
        assert_null(this.server.user_labels[0].background);

        this.account.set_label_color.begin(
            this.account.get_label("INBOX"), null, null, this.async_completion
        );
        try {
            this.account.set_label_color.end(async_result());
            assert_not_reached();
        } catch (EngineError.BAD_PARAMETERS err) {
            // expected
        }
    }

    public void conversation_labels() throws GLib.Error {
        this.server.user_labels.add(new FakeGmail.UserLabel("Label_2", "Alpha"));
        reply_to("r1", "m2", 1700000400, { "INBOX", "Label_2" });
        sync();
        var monitor = start_monitor(get_folder("INBOX"));
        assert_equal<int?>(monitor.size, 2);
        var conversation = monitor.get_by_email_identifier(get_email("m2").id);
        assert_equal<int?>(conversation.get_count(), 2);

        // There as soon as it is loaded, from all of its email
        var labels = conversation.get_labels();
        assert_equal<int?>(labels.size, 2);
        assert_equal(labels[0].name, "Alpha");
        assert_equal(labels[1].name, "Work/Clients");
        var m2 = conversation.get_email_by_id(get_email("m2").id);
        assert_equal<int?>(m2.labels.size, 1);

        int signals = 0;
        int others = 0;
        conversation.labels_changed.connect(() => { signals++; });
        monitor.conversation_labels_changed.connect((changed) => {
            if (changed != conversation) {
                others++;
            }
        });
        this.server.modify("m2", {}, { "Label_1" });
        sync();
        assert_equal<int?>(signals, 1);
        assert_equal<int?>(others, 0);
        assert_equal<int?>(conversation.get_labels().size, 1);

        // Presentation changed
        this.server.user_labels[1].background = "#4986e7";
        this.server.user_labels[1].text = "#ffffff";
        this.account.synchronizer.details_max_age = 0;
        sync();
        wait_for(() => signals == 2);
        assert_equal<int?>(signals, 2);
        assert_equal(conversation.get_labels()[0].color.background, "#4986e7");

        // Label removed
        this.server.user_labels.remove_at(1);
        sync();
        wait_for(() => signals == 3);
        assert_true(conversation.get_labels().is_empty);
        stop_monitor(monitor);
    }

    public void categories() throws GLib.Error {
        assert_null(this.account.get_category_folder(PRIMARY));
        this.server.add("p1", 1700000600, { "INBOX", "UNREAD", "CATEGORY_PERSONAL" }, false);
        this.server.add("s1", 1700000700, { "INBOX", "UNREAD", "CATEGORY_SOCIAL" }, false);
        this.server.add("s2", 1700000800, { "INBOX", "CATEGORY_SOCIAL" }, false);
        this.server.add("s3", 1700000900, { "INBOX", "TRASH", "CATEGORY_SOCIAL" }, false);
        this.server.add("u1", 1700000900, { "INBOX", "CATEGORY_UPDATES" }, false);
        sync();

        var primary = get_category(PRIMARY);
        var social = get_category(SOCIAL);
        assert_true(primary.category == InboxCategory.PRIMARY);
        assert_true(primary.inbox == get_folder("INBOX"));
        assert_true(
            InboxCategoryFolder.get_actual_folder(primary) == primary.inbox
        );
        assert_true(
            InboxCategoryFolder.get_actual_folder(primary.inbox) == primary.inbox
        );
        assert_null(InboxCategoryFolder.get_actual_folder(null));
        assert_equal<int?>(primary.used_as, Geary.Folder.SpecialUse.INBOX);
        assert_false(primary.path.equal_to(primary.inbox.path));
        assert_true(this.account.get_folder(primary.path) == primary);
        assert_false(primary in this.account.list_folders());

        // m1 and m2 have no category. m3 is not in the inbox, and s3 is
        // in the trash
        assert_equal(subjects(primary), "p1 m2 m1");
        assert_equal(subjects(social), "s2 s1");
        assert_equal(subjects(get_category(UPDATES)), "u1");
        assert_equal(subjects(get_category(FORUMS)), "");
        assert_equal<int?>(primary.properties.email_total, 3);
        assert_equal<int?>(primary.properties.email_unread, 2);
        assert_equal<int?>(social.properties.email_total, 2);
        assert_equal<int?>(social.properties.email_unread, 1);
        assert_equal<int?>(get_category(FORUMS).properties.email_total, 0);

        // Listing in parts, from an email, and in the other direction
        open_folder(social);
        var all = list(social);
        assert_equal(subjects_for(social, all[0].id, 10, NONE), "s1");
        assert_equal(subjects_for(social, all[0].id, 1, INCLUDING_ID), "s2");
        assert_equal(subjects_for(social, all[1].id, 10, OLDEST_TO_NEWEST), "s2");
        assert_equal(subjects_for(social, null, 10, OLDEST_TO_NEWEST), "s1 s2");
        assert_equal(subjects_for(social, all[1].id, 10, NONE), "");
        close_folder(social);

        var ids = new Gee.ArrayList<EmailIdentifier>();
        ids.add(get_email("m1").id);
        ids.add(get_email("s1").id);
        ids.add(get_email("m3").id);
        this.account.get_email_categories.begin(ids, null, this.async_completion);
        var map = this.account.get_email_categories.end(async_result());
        assert_true(map.get(ids[0]) == InboxCategory.PRIMARY);
        assert_true(map.get(ids[1]) == InboxCategory.SOCIAL);
        assert_true(map.get(ids[2]) == InboxCategory.SOCIAL);
        social.contains_identifiers.begin(ids, null, this.async_completion);
        var contained = social.contains_identifiers.end(async_result());
        assert_equal<int?>(contained.size, 1);
        assert_true(Collection.first(contained).equal_to(ids[1]));
    }

    public void category_changes() throws GLib.Error {
        this.server.add("s1", 1700000700, { "INBOX", "UNREAD", "CATEGORY_SOCIAL" }, false);
        sync();
        var log = new Gee.ArrayList<string>();
        foreach (InboxCategory category in InboxCategory.all()) {
            log_changes(get_category(category), log);
        }

        // New mail
        this.server.add("f1", 1700000800, { "INBOX", "UNREAD", "CATEGORY_FORUMS" });
        sync();
        assert_equal(take(log), "FORUMS+1");
        assert_equal<int?>(get_category(FORUMS).properties.email_unread, 1);

        // Moved to another category
        this.server.modify("s1", { "CATEGORY_PROMOTIONS" }, {});
        this.server.modify("s1", {}, { "CATEGORY_SOCIAL" });
        sync();
        assert_equal(take(log), "PROMOTIONS*1 SOCIAL-1");
        assert_equal(subjects(get_category(SOCIAL)), "");
        assert_equal(subjects(get_category(PROMOTIONS)), "s1");
        assert_equal<int?>(get_category(SOCIAL).properties.email_unread, 0);
        assert_equal<int?>(get_category(PROMOTIONS).properties.email_unread, 1);
        assert_equal<int?>(get_folder("INBOX").properties.email_total, 4);

        // Read, archived, moved back to the inbox and deleted
        this.server.modify("s1", {}, { "UNREAD" });
        sync();
        assert_equal(take(log), "");
        assert_equal<int?>(get_category(PROMOTIONS).properties.email_unread, 0);
        this.server.modify("s1", {}, { "INBOX" });
        sync();
        assert_equal(take(log), "PROMOTIONS-1");
        this.server.modify("s1", { "INBOX" }, { "CATEGORY_PROMOTIONS" });
        sync();
        assert_equal(take(log), "PRIMARY*1");
        this.server.remove_message("s1");
        sync();
        assert_equal(take(log), "PRIMARY-1");
        assert_equal(subjects(get_category(PRIMARY)), "m2 m1");

        // Outside of the inbox
        this.server.modify("m3", {}, { "CATEGORY_SOCIAL" });
        sync();
        assert_equal(take(log), "");
    }

    public void category_full_sync() throws GLib.Error {
        this.server.add("s1", 1700000700, { "INBOX", "CATEGORY_SOCIAL" }, false);
        sync();
        var log = new Gee.ArrayList<string>();
        log_changes(get_category(PRIMARY), log);
        log_changes(get_category(SOCIAL), log);
        log_changes(get_category(UPDATES), log);

        // No history for these changes, so listing labels must do
        this.server.modify("m1", { "CATEGORY_UPDATES" }, {});
        this.server.modify("s1", {}, { "CATEGORY_SOCIAL" });
        this.server.min_history_id = this.server.history_id + 1;
        sync();
        assert_equal(take(log), "PRIMARY*1 PRIMARY-1 SOCIAL-1 UPDATES*1");
        assert_equal(subjects(get_category(PRIMARY)), "s1 m2");
        assert_equal(subjects(get_category(UPDATES)), "m1");

        // Nothing else changed
        this.server.min_history_id = this.server.history_id + 1;
        this.server.history_id += 2;
        this.server.min_history_id = this.server.history_id;
        sync();
        assert_equal(take(log), "");
    }

    public void category_operations() throws GLib.Error {
        this.server.add("s1", 1700000700, { "INBOX", "UNREAD", "CATEGORY_SOCIAL" }, false);
        sync();
        var social = get_category(SOCIAL);
        var log = new Gee.ArrayList<string>();
        log_changes(social, log);
        int flags_changed = 0;
        social.email_flags_changed.connect((map) => {
            foreach (var flags in map.values) {
                assert_false(flags.is_unread());
                flags_changed++;
            }
        });
        open_folder(social);
        var id = list(social)[0].id;

        ((FolderSupport.Mark) social).mark_email_async.begin(
            Collection.single(id), null, new EmailFlags.with(EmailFlags.UNREAD),
            null, this.async_completion
        );
        ((FolderSupport.Mark) social).mark_email_async.end(async_result());
        assert_equal<int?>(social.properties.email_unread, 0);
        assert_equal<int?>(flags_changed, 1);

        ((FolderSupport.Archive) social).archive_email_async.begin(
            Collection.single(id), null, this.async_completion
        );
        var revokable = ((FolderSupport.Archive) social).archive_email_async.end(
            async_result()
        );
        assert_equal(take(log), "SOCIAL-1");
        assert_false("INBOX" in this.server.messages.get("s1").labels);
        revokable.revoke_async.begin(null, this.async_completion);
        revokable.revoke_async.end(async_result());
        assert_equal(take(log), "SOCIAL*1");

        ((FolderSupport.Move) social).move_email_async.begin(
            Collection.single(id), get_folder("Trash").path,
            null, this.async_completion
        );
        ((FolderSupport.Move) social).move_email_async.end(async_result());
        assert_equal(take(log), "SOCIAL-1");
        assert_true("TRASH" in this.server.messages.get("s1").labels);
        close_folder(social);
        assert_equal<int?>(
            get_folder("INBOX").get_open_state(), Geary.Folder.OpenState.CLOSED
        );
    }

    public void category_conversations() throws GLib.Error {
        // A conversation with a message in each of two categories
        this.server.add("s1", 1700000700, { "INBOX", "CATEGORY_SOCIAL" }, false);
        reply_to("r1", "s1", 1700000800, { "INBOX", "CATEGORY_SOCIAL" });
        reply_to("r2", "s1", 1700000900, { "INBOX" });
        this.server.add("s2", 1700000950, { "INBOX", "CATEGORY_SOCIAL" }, false);
        sync();
        var monitor = start_monitor(get_category(SOCIAL));
        assert_equal<int?>(monitor.size, 2, "step 1");
        var conversation = monitor.get_by_email_identifier(get_email("s1").id);
        assert_equal<int?>(conversation.get_count(), 3, "step 2");
        assert_true(conversation.is_in_base_folder(get_email("s1").id));
        assert_false(conversation.is_in_base_folder(get_email("r2").id));
        assert_null(monitor.get_by_email_identifier(get_email("m1").id));

        // New mail in this category, and in another
        this.server.add("s3", 1700001000, { "INBOX", "CATEGORY_SOCIAL" });
        this.server.add("p3", 1700001001, { "INBOX" });
        sync();
        wait_for(() => monitor.size == 3);
        assert_equal<int?>(monitor.size, 3, "step 3");

        // Gone only once no message is left in the category, even
        // though others are still in the inbox
        this.server.modify("s1", {}, { "CATEGORY_SOCIAL" });
        sync();
        settle();
        assert_equal<int?>(monitor.size, 3, "step 4");
        this.server.modify("r1", {}, { "CATEGORY_SOCIAL" });
        sync();
        wait_for(() => monitor.size == 2);
        assert_equal<int?>(monitor.size, 2, "step 5");
        assert_null(monitor.get_by_email_identifier(get_email("s1").id));

        // Back again
        this.server.modify("r1", { "CATEGORY_SOCIAL" }, {});
        sync();
        wait_for(() => monitor.size == 3);
        conversation = monitor.get_by_email_identifier(get_email("s1").id);
        assert_equal<int?>(conversation.get_count(), 3, "step 6");

        // Deleted and archived
        this.server.remove_message("s3");
        this.server.modify("s2", {}, { "INBOX" });
        sync();
        wait_for(() => monitor.size == 1);
        assert_equal<int?>(monitor.size, 1, "step 7");
        stop_monitor(monitor);
    }

    public void category_older_mail() throws GLib.Error {
        // Most mail within the window is in other categories
        use_window(30);
        int64 now = GLib.get_real_time() / GLib.TimeSpan.SECOND;
        const int DAY = 86400;
        for (int i = 0; i < 30; i++) {
            this.server.add(
                "promo%d".printf(i), now - i * 1000, { "INBOX", "CATEGORY_PROMOTIONS" }, false
            );
        }
        this.server.add("s0", now - DAY, { "INBOX", "CATEGORY_SOCIAL" }, false);
        this.server.add("p0", now - DAY, { "INBOX" }, false);
        for (int i = 0; i < 25; i++) {
            this.server.add(
                "olds%d".printf(i), now - (40 + i) * DAY, { "INBOX", "CATEGORY_SOCIAL" }, false
            );
            this.server.add(
                "oldp%d".printf(i), now - (40 + i) * DAY - 1, { "INBOX" }, false
            );
            this.server.add(
                "olda%d".printf(i), now - (40 + i) * DAY - 2, { "CATEGORY_SOCIAL" }, false
            );
        }
        sync();
        // Nothing from before the window yet
        var social = get_category(SOCIAL);
        assert_equal<int?>(get_folder("INBOX").properties.email_total, 32);
        assert_equal<int?>(social.properties.email_total, 1);

        // Enough to fill the window is fetched, but no more
        var monitor = start_monitor(social, 5);
        wait_for(() => monitor.size >= 5);
        assert_true(monitor.size >= 5);
        assert_true(monitor.can_load_more);
        assert_true(monitor.size < 26);
        // Scrolling gets the rest, 25 from before the window, then stops
        monitor.min_window_count = 100;
        wait_for(() => monitor.size == 26 && !monitor.can_load_more);
        assert_equal<int?>(monitor.size, 26);
        assert_false(monitor.can_load_more);
        assert_equal<int?>(social.properties.email_total, 26);
        // None in other categories were downloaded for it
        assert_equal<int?>(get_category(PRIMARY).properties.email_total, 1);
        stop_monitor(monitor);

        // Gmail has no label for primary, so this is different
        monitor = start_monitor(get_category(PRIMARY), 100);
        wait_for(() => monitor.size == 28 && !monitor.can_load_more);
        // Includes the messages added by set_up()
        assert_equal<int?>(monitor.size, 28);
        assert_equal<int?>(get_category(PRIMARY).properties.email_total, 28);
        stop_monitor(monitor);
    }

    public void category_older_unread() throws GLib.Error {
        // m1 is unread, and from before the window
        use_window(30);
        int64 now = GLib.get_real_time() / GLib.TimeSpan.SECOND;
        this.server.add("s1", now - 10, { "INBOX", "UNREAD", "CATEGORY_SOCIAL" }, false);
        this.server.add("s2", 1700000700, { "INBOX", "UNREAD", "CATEGORY_SOCIAL" }, false);
        this.server.add("s3", 1700000800, { "INBOX", "UNREAD", "CATEGORY_SOCIAL" }, false);
        this.server.add("s4", 1700000900, { "UNREAD", "CATEGORY_SOCIAL" }, false);
        sync();
        var social = get_category(SOCIAL);
        var primary = get_category(PRIMARY);
        assert_equal<int?>(social.properties.email_total, 1);
        assert_equal<int?>(social.properties.email_unread, 3);
        assert_equal<int?>(primary.properties.email_total, 0);
        assert_equal<int?>(primary.properties.email_unread, 1);

        // Kept correct by the history when changed elsewhere
        int lists = this.server.list_queries.size;
        this.server.modify("s2", {}, { "UNREAD" });
        sync();
        assert_equal<int?>(social.properties.email_unread, 2);
        this.server.remove_message("s3");
        sync();
        assert_equal<int?>(social.properties.email_unread, 1);
        assert_equal<int?>(this.server.list_queries.size, lists);

        // Fetching older mail does not count it twice
        open_folder(primary);
        assert_equal<int?>(list(primary).size, 2);
        close_folder(primary);
        assert_equal<int?>(primary.properties.email_unread, 1);
        // Nor for the inbox, which has s1, m1 and no others by now
        assert_equal<int?>(get_folder("INBOX").properties.email_unread, 2);
    }

    public void older_mail_gap() throws GLib.Error {
        // Paging also works for the whole inbox, and does not skip mail
        // if much older mail happens to be stored already
        use_window(30);
        int64 now = GLib.get_real_time() / GLib.TimeSpan.SECOND;
        this.server.add("n1", now - 10, { "INBOX" }, false);
        this.server.add("n2", now - 50 * 86400, { "INBOX" }, false);
        this.server.add("n3", now - 60 * 86400, { "INBOX" }, false);
        sync();
        var inbox = get_folder("INBOX");
        assert_equal<int?>(inbox.properties.email_total, 1);
        this.server.modify("m1", { "STARRED" }, {});
        sync();
        assert_equal<int?>(inbox.properties.email_total, 2);

        var monitor = start_monitor(inbox, 100);
        wait_for(() => monitor.size == 5 && !monitor.can_load_more);
        assert_equal<int?>(monitor.size, 5);
        assert_equal<int?>(inbox.properties.email_total, 5);
        stop_monitor(monitor);
    }

    public void change_email_labels_rejected_late() throws GLib.Error {
        sync();
        var m1 = get_email("m1").id;
        this.server.hold_modify = true;
        this.account.change_email_labels.begin(
            Collection.single(m1),
            Collection.single(this.account.get_label("Label_1")),
            null, null, this.async_completion
        );
        wait_for(() => this.server.held != null);
        assert_equal<int?>(labels_of(m1).size, 1);

        // Another change is made and synced in the meantime
        var inbox = (FolderSupport.Mark) get_folder("INBOX");
        open_folder(inbox);
        inbox.mark_email_async.begin(
            Collection.single(m1), null, new EmailFlags.with(EmailFlags.UNREAD),
            null, this.async_completion
        );
        inbox.mark_email_async.end(async_result());
        sync();

        this.server.reject_held();
        try {
            this.account.change_email_labels.end(async_result());
            assert_not_reached();
        } catch (ApiError.BAD_REQUEST err) {
            // expected
        }
        // Only the rejected change is undone
        assert_true(labels_of(m1).is_empty);
        assert_false(get_email("m1").email_flags.is_unread());
        close_folder(inbox);
    }

    public void clear_label_color() throws GLib.Error {
        this.server.user_labels[0].background = "#4986e7";
        this.server.user_labels[0].text = "#ffffff";
        this.server.ignore_null_color = true;
        sync();
        var label = this.account.get_label("Label_1");
        assert_non_null(label.color);
        this.account.set_label_color.begin(
            label, null, null, this.async_completion
        );
        this.account.set_label_color.end(async_result());
        assert_null(label.color);
        assert_null(this.server.user_labels[0].background);
    }

    public void interrupted_sync() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        int removed = 0;
        inbox.email_removed.connect((ids) => { removed += ids.size; });
        // The removal is stored before finding that the other change
        // can't be obtained, so must still be notified
        this.server.remove_message("m2");
        this.server.modify("m1", { "Label_1" }, {});
        this.server.refuse_minimal = "m1";
        sync();
        assert_equal<int?>(removed, 1);
        assert_equal<int?>(inbox.properties.email_total, 1);
        assert_equal<int?>(labels_of(get_email("m1").id).size, 1);
    }

    public void relabelled_old_mail() throws GLib.Error {
        use_window(30);
        sync();
        var inbox = get_folder("INBOX");
        int appended = 0;
        int inserted = 0;
        inbox.email_appended.connect((ids) => { appended += ids.size; });
        inbox.email_inserted.connect((ids) => { inserted += ids.size; });
        // Not new mail, even though it wasn't known
        this.server.modify("m1", { "Label_1" }, {});
        sync();
        assert_equal<int?>(appended, 0);
        assert_equal<int?>(inserted, 1);
        this.server.add(
            "n1", GLib.get_real_time() / GLib.TimeSpan.SECOND, { "INBOX" }
        );
        sync();
        assert_equal<int?>(appended, 1);
    }

    public void full_sync_older_mail() throws GLib.Error {
        use_window(30);
        sync();
        // Store some from before the window
        var inbox = get_folder("INBOX");
        assert_equal<int?>(list(inbox).size, 2);
        assert_equal(subjects(get_category(PRIMARY)), "m2 m1");

        this.server.modify("m1", { "CATEGORY_SOCIAL", "Label_1" }, {});
        this.server.remove_message("m2");
        this.server.min_history_id = this.server.history_id + 1;
        sync();
        assert_equal(subjects(get_category(PRIMARY)), "");
        assert_equal(subjects(get_category(SOCIAL)), "m1");
        assert_equal<int?>(labels_of(get_email("m1").id).size, 1);
        assert_equal<int?>(inbox.properties.email_total, 1);
    }

    public void full_sync_trashed_labels() throws GLib.Error {
        this.server.modify("m4", { "Label_1" }, {});
        sync();
        var trash = get_folder("Trash");
        var id = list(trash)[0].id;
        assert_equal<int?>(labels_of(id).size, 1);
        int changed = 0;
        this.account.email_labels_changed.connect(() => { changed++; });
        this.server.min_history_id = this.server.history_id + 1;
        sync();
        assert_equal<int?>(labels_of(id).size, 1);
        assert_equal<int?>(changed, 0);
    }

    public void older_mail_bounded() throws GLib.Error {
        // A single stored message is much older than all the others, so
        // mail that is fetched is never older than what is listed
        use_window(30);
        int64 now = GLib.get_real_time() / GLib.TimeSpan.SECOND;
        for (int i = 0; i < 70; i++) {
            this.server.add(
                "o%d".printf(i), now - (40 + i) * 86400, { "INBOX" }, false
            );
        }
        sync();
        this.server.modify("m1", { "STARRED" }, {});
        sync();
        var inbox = get_folder("INBOX");
        assert_equal<int?>(inbox.properties.email_total, 1);

        var monitor = start_monitor(inbox, 10);
        wait_for(() => monitor.size >= 10);
        settle();
        assert_true(monitor.size >= 10);
        assert_true(inbox.properties.email_total < 50);
        assert_true(monitor.can_load_more);
        // Still gets the rest if wanted
        monitor.min_window_count = 100;
        wait_for(() => monitor.size == 72 && !monitor.can_load_more);
        assert_equal<int?>(monitor.size, 72);
        stop_monitor(monitor);
    }

    public void send_as() throws GLib.Error {
        assert_true(this.account.list_send_as_addresses().is_empty);
        this.server.send_as_signature = "<b>Regards</b>";
        int changed = 0;
        this.account.send_as_addresses_changed.connect(() => { changed++; });
        sync();
        assert_equal<int?>(changed, 1);
        var addresses = this.account.list_send_as_addresses();
        assert_equal<int?>(addresses.size, 2);
        assert_equal(addresses[0].mailbox.address, "test@example.com");
        assert_equal(addresses[0].mailbox.name, "Test Person");
        assert_equal(addresses[0].signature, "<b>Regards</b>");
        assert_true(addresses[0].is_primary);
        assert_true(addresses[0].is_default);
        assert_equal(addresses[1].mailbox.address, "alias@example.com");
        assert_null(addresses[1].signature);
        assert_false(addresses[1].is_primary);
        assert_false(addresses[1].is_default);

        // Only offered, not used
        assert_equal<int?>(this.config.sender_mailboxes.size, 1);
        assert_equal(this.config.signature, "");
        assert_false(this.config.use_signature);

        this.account.synchronizer.details_max_age = 0;
        sync();
        assert_equal<int?>(changed, 1);
        this.server.alias_status = "pending";
        sync();
        assert_equal<int?>(changed, 2);
        assert_equal<int?>(this.account.list_send_as_addresses().size, 1);

        close_account();
        this.server.stop();
        open_account(false);
        addresses = this.account.list_send_as_addresses();
        assert_equal<int?>(addresses.size, 1);
        assert_equal(addresses[0].mailbox.name, "Test Person");
        assert_equal(addresses[0].signature, "<b>Regards</b>");
        assert_true(addresses[0].is_primary);
    }

    public void older_mail_retried() throws GLib.Error {
        use_window(30);
        int64 now = GLib.get_real_time() / GLib.TimeSpan.SECOND;
        this.server.add("n1", now - 10, { "INBOX" }, false);
        this.server.add("n2", now - 50 * 86400, { "INBOX" }, false);
        this.server.add("n3", now - 60 * 86400, { "INBOX" }, false);
        sync();
        var inbox = get_folder("INBOX");

        this.server.fail_lists = true;
        var monitor = start_monitor(inbox, 100);
        wait_for(() => !monitor.can_load_more);
        assert_equal<int?>(monitor.size, 1);

        // Without selecting the folder again
        this.server.fail_lists = false;
        sync();
        wait_for(() => monitor.size == 5);
        assert_equal<int?>(monitor.size, 5);
        stop_monitor(monitor);
    }

    public void change_email_labels_revoke_committed() throws GLib.Error {
        sync();
        var m1 = get_email("m1").id;
        var m2 = get_email("m2").id;
        var ids = new Gee.ArrayList<EmailIdentifier>();
        ids.add(m1);
        ids.add(m2);
        this.account.change_email_labels.begin(
            ids, Collection.single(this.account.get_label("Label_1")), null,
            null, this.async_completion
        );
        var revokable = this.account.change_email_labels.end(async_result());

        Geary.Revokable? committed = null;
        revokable.committed.connect((updated) => { committed = updated; });
        revokable.commit_async.begin(null, this.async_completion);
        revokable.commit_async.end(async_result());
        assert_false(revokable.valid);
        assert_non_null(committed);

        committed.revoke_async.begin(null, this.async_completion);
        committed.revoke_async.end(async_result());
        assert_false(committed.valid);
        assert_false("Label_1" in this.server.messages.get("m1").labels);
        // It had that already
        assert_true("Label_1" in this.server.messages.get("m2").labels);

        // Committing that one is final
        Geary.Revokable? last = committed;
        this.account.change_email_labels.begin(
            ids, Collection.single(this.account.get_label("Label_1")), null,
            null, this.async_completion
        );
        revokable = this.account.change_email_labels.end(async_result());
        revokable.committed.connect((updated) => { committed = updated; });
        revokable.commit_async.begin(null, this.async_completion);
        revokable.commit_async.end(async_result());
        committed.committed.connect((updated) => { last = updated; });
        committed.commit_async.begin(null, this.async_completion);
        committed.commit_async.end(async_result());
        assert_null(last);
    }

    public void sync_while_changing() throws GLib.Error {
        sync();
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        var m1 = get_email("m1").id;

        // Make the server list it as changed, then sync while a local
        // change is applied here, but not there yet
        this.server.modify("m1", { "STARRED" }, {});
        this.server.hold_modify = true;
        ((FolderSupport.Archive) inbox).archive_email_async.begin(
            Collection.single(m1), null, this.async_completion
        );
        wait_for(() => this.server.held != null);
        assert_true("INBOX" in this.server.messages.get("m1").labels);
        assert_equal<int?>(list(inbox).size, 1, "applied locally");
        sync();
        assert_equal<int?>(list(inbox).size, 1, "put back by a sync");

        this.server.release_held();
        var revokable = ((FolderSupport.Archive) inbox).archive_email_async.end(
            async_result()
        );
        assert_non_null(revokable);

        // Nothing is missed because of that
        sync();
        assert_equal<int?>(list(inbox).size, 1, "put back after the change");
        assert_true(get_email("m1").email_flags.is_flagged());

        revokable.revoke_async.begin(null, this.async_completion);
        revokable.revoke_async.end(async_result());
        assert_true("INBOX" in this.server.messages.get("m1").labels);
        assert_equal<int?>(list(inbox).size, 2);
        close_folder(inbox);
    }

    public void archive_revoke_restores() throws GLib.Error {
        // Both are in the conversation being moved to the label, but only
        // one isn't there yet
        sync();
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        var ids = new Gee.ArrayList<EmailIdentifier>();
        foreach (var email in list(inbox)) {
            ids.add(email.id);
        }
        assert_equal<int?>(ids.size, 2);
        ((FolderSupport.Move) inbox).move_email_async.begin(
            ids, get_folder("Work", "Clients").path, null, this.async_completion
        );
        var revokable = ((FolderSupport.Move) inbox).move_email_async.end(
            async_result()
        );
        assert_true("Label_1" in this.server.messages.get("m1").labels);
        assert_false("INBOX" in this.server.messages.get("m2").labels);
        revokable.revoke_async.begin(null, this.async_completion);
        revokable.revoke_async.end(async_result());
        assert_false("Label_1" in this.server.messages.get("m1").labels);
        assert_true("Label_1" in this.server.messages.get("m2").labels);
        assert_true("INBOX" in this.server.messages.get("m1").labels);
        assert_true("INBOX" in this.server.messages.get("m2").labels);
        close_folder(inbox);
    }

    public void search_server() throws GLib.Error {
        use_window(30);
        int64 now = GLib.get_real_time() / GLib.TimeSpan.SECOND;
        this.server.add("n1", now - 10, { "INBOX" }, false);
        for (int i = 0; i < 5; i++) {
            this.server.add(
                "o%d".printf(i), now - (50 + i) * 86400, { "INBOX" }, false
            );
        }
        sync();
        var folder = new_search_folder();
        // Finds all that aren't in the trash
        var query = new_query(new SearchQuery.EmailTextTerm(FROM, EXACT, "alice"));
        folder.update_query(query);
        wait_for(() => folder.properties.email_total > 0);
        // Local results don't wait for the server
        assert_equal<int?>(folder.properties.email_total, 1);
        assert_true(folder.is_searching_remote);
        wait_for(() => !folder.is_searching_remote);
        // A page of the fake server's
        assert_equal<int?>(folder.properties.email_total, 3);
        assert_true(folder.may_have_older_email);
        assert_true(
            "from%3A%22alice%22%20before%3A" in
            this.server.list_queries.last()
        );
        assert_true(
            "includeSpamTrash=false" in this.server.list_queries.last()
        );

        // The rest is fetched if the list wants more
        var monitor = start_monitor(folder, 100);
        wait_for(() => monitor.size == 9 && !folder.may_have_older_email);
        assert_equal<int?>(monitor.size, 9);
        assert_false(folder.may_have_older_email);
        stop_monitor(monitor);

        // Nothing is asked if offline
        int requests = this.server.list_queries.size;
        this.account.synchronizer.stop();
        this.account.incoming.stop.begin(null, this.async_completion);
        this.account.incoming.stop.end(async_result());
        folder.update_query(
            new_query(new SearchQuery.EmailTextTerm(SUBJECT, EXACT, "o1"))
        );
        wait_for(() => folder.properties.email_total == 1);
        assert_equal<int?>(folder.properties.email_total, 1);
        assert_false(folder.is_searching_remote);
        assert_equal<int?>(this.server.list_queries.size, requests);
        folder.clear_query();
    }

    public void search_replaced() throws GLib.Error {
        sync();
        var folder = new_search_folder();
        folder.update_query(
            new_query(new SearchQuery.EmailTextTerm(FROM, EXACT, "alice"))
        );
        wait_for(() => folder.properties.email_total == 3);
        assert_equal<int?>(folder.properties.email_total, 3);
        // There is no limit to what is stored, so no need to ask
        assert_false(folder.is_searching_remote);

        folder.update_query(
            new_query(new SearchQuery.EmailTextTerm(FROM, EXACT, "nobody"))
        );
        assert_true(folder.is_searching_local);
        wait_for(() => !folder.is_searching_local);
        assert_false(folder.is_searching_local);
        assert_equal<int?>(folder.properties.email_total, 0);

        // Also told when finished if there were no results before
        bool is_notified = false;
        folder.notify["is-searching-local"].connect(() => {
            is_notified = !folder.is_searching_local;
        });
        folder.update_query(
            new_query(new SearchQuery.EmailTextTerm(FROM, EXACT, "somebody"))
        );
        wait_for(() => is_notified);
        assert_true(is_notified);
        folder.clear_query();
        assert_false(folder.is_searching_local);
    }

    public void search_folders() throws GLib.Error {
        sync();
        var folder = new_search_folder();

        folder.update_query(
            new_query(
                new SearchQuery.EmailFolderTerm(
                    Collection.single(get_folder("Work", "Clients").path)
                )
            )
        );
        wait_for(() => folder.properties.email_total == 1);
        assert_equal<int?>(folder.properties.email_total, 1);

        // Not searched otherwise
        folder.update_query(
            new_query(new SearchQuery.EmailTextTerm(SUBJECT, EXACT, "m4"))
        );
        wait_for(() => folder.properties.email_total == 0);
        settle();
        assert_equal<int?>(folder.properties.email_total, 0);
        folder.update_query(
            new_query(
                new SearchQuery.EmailFolderTerm(
                    Collection.single(get_folder("Trash").path)
                )
            )
        );
        wait_for(() => folder.properties.email_total == 1);
        assert_equal<int?>(folder.properties.email_total, 1);
        folder.update_query(
            new_query(new SearchQuery.EmailFolderTerm.anywhere())
        );
        wait_for(() => folder.properties.email_total == 4);
        assert_equal<int?>(folder.properties.email_total, 4);
        folder.clear_query();
    }

    public void search_unlabelled() throws GLib.Error {
        sync();
        var folder = new_search_folder();
        folder.update_query(
            new_query(new SearchQuery.EmailTextTerm(SUBJECT, EXACT, "m2"))
        );
        wait_for(() => folder.properties.email_total == 1);
        assert_equal<int?>(folder.properties.email_total, 1);

        // Still there if it is only removed from one folder
        var labels = (AccountSupport.Labels) this.account;
        var m2 = Collection.single(get_email("m2").id);
        labels.change_email_labels.begin(
            m2, null, Collection.single(labels.get_label("Label_1")),
            null, this.async_completion
        );
        var revokable = labels.change_email_labels.end(async_result());
        settle();
        assert_equal<int?>(folder.properties.email_total, 1);
        revokable.revoke_async.begin(null, this.async_completion);
        revokable.revoke_async.end(async_result());
        settle();
        assert_equal<int?>(folder.properties.email_total, 1);

        // But not when moved to somewhere that isn't searched, even if
        // it is still in others
        var inbox = get_folder("INBOX");
        open_folder(inbox);
        ((FolderSupport.Move) inbox).move_email_async.begin(
            m2, get_folder("Trash").path, null, this.async_completion
        );
        ((FolderSupport.Move) inbox).move_email_async.end(async_result());
        wait_for(() => folder.properties.email_total == 0);
        assert_equal<int?>(folder.properties.email_total, 0);
        close_folder(inbox);
        folder.clear_query();
    }

    private App.SearchFolder new_search_folder() {
        var folder = new App.SearchFolder(
            this.account, this.account.local_folder_root
        );
        // It doesn't know about those from before it was created
        this.account.folders_available_unavailable(
            Geary.Account.sort_by_path(this.account.list_folders()), null
        );
        return folder;
    }

    private SearchQuery new_query(SearchQuery.Term term) throws GLib.Error {
        var terms = new Gee.ArrayList<SearchQuery.Term>();
        terms.add(term);
        return this.account.new_search_query(terms, "");
    }

    /** Re-creates the account with a limited download window. */
    private void use_window(int days) throws GLib.Error {
        close_account();
        this.config.prefetch_period_days = days;
        open_account();
    }

    private InboxCategoryFolder get_category(InboxCategory category) {
        return this.account.get_category_folder(category);
    }

    private void reply_to(string id, string parent, int64 date, string[] labels) {
        var reply = this.server.add(id, date, labels, false);
        reply.raw = "In-Reply-To: <%s@example.com>\r\n".printf(parent) + reply.raw;
    }

    private Email get_email(string id) throws GLib.Error {
        foreach (var email in list(get_folder("All Mail"))) {
            if (email.subject.to_string() == "Message " + id) {
                return email;
            }
        }
        throw new EngineError.NOT_FOUND("No message %s", id);
    }

    private Gee.List<EmailLabel> labels_of(EmailIdentifier id)
        throws GLib.Error {
        this.account.get_email_labels.begin(
            Collection.single(id), null, this.async_completion
        );
        return this.account.get_email_labels.end(async_result()).get(id);
    }

    /** Returns the ids of a folder's messages. */
    private string subjects(Geary.Folder folder) throws GLib.Error {
        return join_subjects(list(folder, LOCAL_ONLY));
    }

    private string subjects_for(Geary.Folder folder,
                                EmailIdentifier? initial_id,
                                int count,
                                Geary.Folder.ListFlags flags)
        throws GLib.Error {
        folder.list_email_by_id_async.begin(
            initial_id, count, Email.Field.SUBJECT, flags, null,
            this.async_completion
        );
        return join_subjects(folder.list_email_by_id_async.end(async_result()));
    }

    private static string join_subjects(Gee.List<Email>? emails) {
        string[] ids = {};
        if (emails != null) {
            foreach (var email in emails) {
                ids += email.subject.to_string().replace("Message ", "");
            }
        }
        return string.joinv(" ", ids);
    }

    /** Logs a category's signals: + appended, * inserted, - removed. */
    private static void log_changes(InboxCategoryFolder folder,
                                    Gee.List<string> log) {
        string name = folder.category.to_string().replace(
            "GEARY_INBOX_CATEGORY_", ""
        );
        folder.email_appended.connect((ids) => {
            log.add("%s+%d".printf(name, ids.size));
        });
        folder.email_inserted.connect((ids) => {
            log.add("%s*%d".printf(name, ids.size));
        });
        folder.email_removed.connect((ids) => {
            log.add("%s-%d".printf(name, ids.size));
        });
    }

    private static string take(Gee.List<string> log) {
        log.sort();
        string all = string.joinv(" ", log.to_array());
        log.clear();
        return all;
    }

    private App.ConversationMonitor start_monitor(Geary.Folder folder,
                                                  int window = 50)
        throws GLib.Error {
        var monitor = new App.ConversationMonitor(
            folder, Email.Field.SUBJECT, window
        );
        monitor.start_monitoring.begin(NONE, null, this.async_completion);
        monitor.start_monitoring.end(async_result());
        wait_for(() => monitor.size > 0);
        settle();
        return monitor;
    }

    private void stop_monitor(App.ConversationMonitor monitor)
        throws GLib.Error {
        monitor.stop_monitoring.begin(null, this.async_completion);
        monitor.stop_monitoring.end(async_result());
    }

    /** Gives operations in progress time to finish. */
    private void settle() {
        int64 until = GLib.get_monotonic_time() + 200 * GLib.TimeSpan.MILLISECOND;
        wait_for(() => GLib.get_monotonic_time() > until);
    }

    private GmailApi.Account new_account() throws GLib.Error {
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
        var account = new GmailApi.Account(this.config, local, endpoint);
        account.client.base_url = this.server.base_url;
        account.client.token_source = new MediatorTokenSource(this.config);
        return account;
    }

    private void open_account(bool start = true) throws GLib.Error {
        this.account = new_account();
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
