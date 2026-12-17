/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Checks the Gmail backend against the real Gmail API.
 *
 * This is never run by the test suite, see run-live.sh. It uses two
 * existing accounts that the app has already signed in to, with new
 * databases that only load the last day of email.
 *
 * It only ever changes messages that have a random token made for
 * the run in their subject, and labels it has created. These are put
 * in the trash and deleted when done. It does not print anything
 * about other email except how many there are.
 */
namespace Live {

    private bool is_clean_up_only = false;
    private const int TRASH_ROUNDS = 8;
    private const int TIMEOUT_SEC = 120;

    private int failures = 0;
    private string run_token;

    private void check(bool ok, string what) {
        stdout.printf("%s  %s\n", ok ? "ok  " : "FAIL", what);
        stdout.flush();
        if (!ok) {
            failures++;
        }
    }

    private void note(string text) {
        stdout.printf("      %s\n", text);
        stdout.flush();
    }

    private async void sleep(uint msec) {
        GLib.Timeout.add(msec, () => {
            sleep.callback();
            return GLib.Source.REMOVE;
        });
        yield;
    }

    private async void close(Geary.Folder folder) {
        try {
            yield folder.close_async(null);
        } catch (GLib.Error err) {
            check(false, "close a folder: " + err.message);
        }
    }

    private async void delete_label(Box box, string id) {
        try {
            yield box.account.client.call(
                "DELETE", "labels/" + GLib.Uri.escape_string(id),
                null, null, null
            );
            note("deleted the test label");
        } catch (GLib.Error err) {
            check(false, "delete the test label: " + err.message);
        }
    }

    private class Mediator : GLib.Object, Geary.CredentialsMediator {

        public async bool load_token(Geary.AccountInformation account,
                                     Geary.ServiceInformation service,
                                     GLib.Cancellable? cancellable)
            throws GLib.Error {
            return false;
        }

        public async bool prompt_token(Geary.AccountInformation account,
                                       Geary.ServiceInformation service,
                                       GLib.Cancellable? cancellable)
            throws GLib.Error {
            return false;
        }

    }

    /**
     * Uses the sign-ins of an installed build of the app.
     *
     * These are only read. Nothing is saved or removed, so this can't
     * sign the app out.
     */
    private class ReadOnlyTokenStore :
        GLib.Object, Geary.GmailApi.RefreshTokenStore {

        private Secret.Schema schema;
        private string client_id;

        public ReadOnlyTokenStore(string schema, string client_id) {
            this.client_id = client_id;
            this.schema = new Secret.Schema(
                schema, Secret.SchemaFlags.NONE,
                "account", Secret.SchemaAttributeType.STRING,
                "client", Secret.SchemaAttributeType.STRING
            );
        }

        public async string? load(string key, GLib.Cancellable? cancellable)
            throws GLib.Error {
            return yield Secret.password_lookup(
                this.schema, cancellable,
                "account", key, "client", this.client_id
            );
        }

        public async void save(string key,
                               string token,
                               GLib.Cancellable? cancellable)
            throws GLib.Error {
        }

        public async void clear(string key, GLib.Cancellable? cancellable)
            throws GLib.Error {
        }

    }

    private class Box : GLib.Object {

        public string name;
        public Geary.AccountInformation info;
        public Geary.GmailApi.Account account;
        private GLib.File dir;

        public Box(string name, string id, string address, GLib.File dir) {
            this.name = name;
            this.dir = dir;
            this.info = new Geary.AccountInformation(
                id, Geary.ServiceProvider.GMAIL, new Mediator(),
                new Geary.RFC822.MailboxAddress(null, address)
            );
            this.info.incoming.credentials =
                new Geary.Credentials(OAUTH2, address);
            this.info.outgoing.credentials =
                new Geary.Credentials(OAUTH2, address);
            this.info.prefetch_period_days = 1;
            this.account = create();
        }

        private Geary.GmailApi.Account create() {
            var local = new Geary.ImapDB.Account(
                this.info, this.dir,
                GLib.File.new_for_path(Config.SOURCE_ROOT_DIR).get_child("sql")
            );
            var account = new Geary.GmailApi.Account(
                this.info, local, Geary.GmailApi.RestClient.new_endpoint()
            );
            string schema = GLib.Environment.get_variable("GALE_LIVE_SCHEMA")
                ?? "org.gnome.Geary.GmailApi.RefreshToken";
            try {
                var client = Geary.GmailApi.OAuthClient.load_default();
                var oauth = new Geary.GmailApi.OAuthTokenSource(
                    client,
                    new ReadOnlyTokenStore(schema, client.client_id),
                    this.info.id,
                    this.info.primary_mailbox.address
                );
                // There is nobody to sign in
                oauth.sign_in_timeout_sec = 3;
                account.client.token_source = oauth;
            } catch (GLib.Error err) {
                check(false, "load the OAuth client: " + err.message);
            }
            return account;
        }

        public async void reopen() throws GLib.Error {
            yield this.account.close_async(null);
            this.account = create();
            yield this.account.open_async(null);
        }

        public async void sync() throws GLib.Error {
            // Connects in the background after opening
            for (int i = 0; i < 100 && !this.account.is_online; i++) {
                yield sleep(200);
            }
            yield this.account.synchronizer.sync_now(null);
        }

        public Geary.Folder? inbox {
            owned get {
                return this.account.get_special_folder(INBOX);
            }
        }

        /** Finds a message of this run in a folder by its subject. */
        public async Geary.Email? find(Geary.Folder folder, string subject)
            throws GLib.Error {
            if (!subject.contains(run_token)) {
                return null;
            }
            yield folder.open_async(NONE, null);
            try {
                var found = yield folder.list_email_by_id_async(
                    null, 50,
                    ENVELOPE | FLAGS | PROPERTIES | BODY | HEADER,
                    LOCAL_ONLY, null
                );
                if (found != null) {
                    foreach (var email in found) {
                        if (email.subject != null &&
                            email.subject.value == subject) {
                            return email;
                        }
                    }
                }
            } finally {
                yield close(folder);
            }
            return null;
        }

        public async Geary.Email? wait_for(Geary.Folder folder, string subject)
            throws GLib.Error {
            int64 end = GLib.get_monotonic_time() +
                TIMEOUT_SEC * GLib.TimeSpan.SECOND;
            while (GLib.get_monotonic_time() < end) {
                yield sync();
                var email = yield find(folder, subject);
                if (email != null) {
                    return email;
                }
                yield sleep(3000);
            }
            return null;
        }

        /** Returns Gmail's label ids for one of this run's messages. */
        public async Gee.Set<string> remote_labels(Geary.Email email)
            throws GLib.Error {
            var labels = new Gee.HashSet<string>();
            var db_id = (Geary.ImapDB.EmailIdentifier) email.id;
            var ids = new Gee.ArrayList<int64?>();
            ids.add(db_id.message_id);
            var entries = yield this.account.store.get_by_message_ids(ids, null);
            foreach (var entry in entries.values) {
                var node = yield this.account.client.call(
                    "GET", "messages/" + GLib.Uri.escape_string(entry.gmail_id),
                    { "format", "minimal" }, null, null
                );
                var message = new Geary.GmailApi.Message.from_json(
                    node.get_object()
                );
                labels.add_all(message.label_ids);
            }
            return labels;
        }

        public async Json.Object? remote_label(string id) throws GLib.Error {
            var node = yield this.account.client.call(
                "GET", "labels/" + GLib.Uri.escape_string(id), null, null, null
            );
            return node.get_object();
        }

        /** Returns the Gmail ids of messages found by the server. */
        public async Gee.Set<string> search(string query) throws GLib.Error {
            var ids = new Gee.HashSet<string>();
            var root = yield this.account.client.call(
                "GET", "messages", { "q", query, "maxResults", "50" }, null, null
            );
            if (root != null && root.get_object().has_member("messages")) {
                foreach (var node in root.get_object()
                         .get_array_member("messages").get_elements()) {
                    ids.add(node.get_object().get_string_member("id"));
                }
            }
            return ids;
        }

        /** Moves all of this run's messages to the trash. */
        public async int trash_run_messages() throws GLib.Error {
            var root = yield this.account.client.call(
                "GET", "messages",
                { "q", "subject:" + run_token, "maxResults", "50" }, null, null
            );
            int trashed = 0;
            if (root != null && root.get_object().has_member("messages")) {
                foreach (var node in root.get_object()
                         .get_array_member("messages").get_elements()) {
                    string id = node.get_object().get_string_member("id");
                    string path = "messages/" + GLib.Uri.escape_string(id);
                    // Don't rely on Gmail's search alone
                    var message = yield this.account.client.call(
                        "GET", path,
                        { "format", "metadata", "metadataHeaders", "Subject" },
                        null, null
                    );
                    var headers = message.get_object()
                        .get_object_member("payload").get_array_member("headers");
                    bool ours = false;
                    foreach (var header in headers.get_elements()) {
                        ours |= header.get_object()
                            .get_string_member("value").contains(run_token);
                    }
                    if (ours) {
                        yield this.account.client.call(
                            "POST", path + "/trash", null, null, null
                        );
                        trashed++;
                    }
                }
            }
            return trashed;
        }

    }

    private async Geary.Email? send(Box from, Box to, string subject,
                                    string html, Geary.Email? reply_to)
        throws GLib.Error {
        var composed = new Geary.ComposedEmail(
            new GLib.DateTime.now_local(),
            new Geary.RFC822.MailboxAddresses.single(from.info.primary_mailbox)
        ).set_to(
            new Geary.RFC822.MailboxAddresses.single(to.info.primary_mailbox)
        ).set_subject(subject);
        if (reply_to != null && reply_to.message_id != null) {
            var ids = new Geary.RFC822.MessageIDList.single(reply_to.message_id);
            composed.set_in_reply_to(ids);
            composed.set_references(ids);
        }
        composed.body_text = "Automated test message, safe to delete.\n";
        composed.body_html = html;
        yield ((Geary.Smtp.ClientService) from.account.outgoing)
            .send_email(composed, null);
        return yield to.wait_for(to.inbox, subject);
    }

    private async void run(Box a, Box b) throws GLib.Error {
        foreach (var box in new Box[] { a, b }) {
            yield box.account.open_async(null);
            yield box.sync();
            check(box.inbox != null, "%s: signed in and synced".printf(box.name));
            note("%d folders, %d user labels, %d send-as addresses".printf(
                box.account.list_folders().size,
                box.account.list_labels().size,
                box.account.list_send_as_addresses().size
            ));
            check(
                box.account.list_send_as_addresses().size > 0,
                "%s: has a send-as address".printf(box.name)
            );
            // Compare category unread counts with Gmail's own labels
            foreach (var category in Geary.InboxCategory.all()) {
                var folder = box.account.get_category_folder(category);
                if (folder == null) {
                    check(false, "%s: category folder".printf(box.name));
                    continue;
                }
                note("%-28s %d unread, %d stored".printf(
                    category.to_string().replace("GEARY_INBOX_CATEGORY_", ""),
                    folder.properties.email_unread, folder.properties.email_total
                ));
            }
        }

        // Labels

        // With a space and a parent, since these are hard to search for
        string label_name = "gale-live-test/big " + run_token;
        var colors = b.account.list_label_colors();
        var label = yield b.account.create_label(label_name, colors[0], null);
        try {
            var remote = yield b.remote_label(label.id);
            check(
                remote.has_member("color") && label.color != null &&
                label.color.equal_to(colors[0]),
                "create a label with a colour"
            );
            int bad = 0;
            foreach (var color in colors) {
                try {
                    yield b.account.set_label_color(label, color, null);
                } catch (GLib.Error err) {
                    bad++;
                    note("%s on %s: %s".printf(
                        color.text, color.background, err.message
                    ));
                }
            }
            check(bad == 0, "Gmail accepts all %d colours offered".printf(
                colors.size
            ));
            yield b.account.set_label_color(label, null, null);
            remote = yield b.remote_label(label.id);
            check(!remote.has_member("color"), "Gmail cleared the colour");
            check(
                b.account.get_label(label.id).color == null,
                "the colour is cleared locally"
            );
            bool rejected = false;
            try {
                yield b.account.create_label(label_name, null, null);
            } catch (Geary.EngineError.ALREADY_EXISTS err) {
                rejected = true;
            }
            check(rejected, "a duplicate label is reported as such");

            // Sending, categories and threading

            string subject = "Gale live test " + run_token;
            var received = yield send(
                a, b, subject, "<p>Automated <b>test</b> message, žluťoučký 🫖</p>", null
            );
            check(received != null, "a message sent from %s reaches %s".printf(a.name, b.name));
            if (received == null) {
                return;
            }
            string? html = received.get_message().get_html_body(null);
            bool intact = html != null && html.contains("žluťoučký 🫖");
            check(intact, "its HTML body is intact");
            if (!intact) {
                note(html ?? "(no HTML body)");
                note(received.body.buffer.to_string());
            }
            check(received.email_flags.is_unread(), "it is unread");
            var ids = Geary.Collection.single(received.id);
            var categories = yield b.account.get_email_categories(ids, null);
            var category = categories.get(received.id);
            note("Gmail put it in " + category.to_string());
            check(
                (yield b.find(b.account.get_category_folder(category), subject)) != null,
                "it is listed in that category"
            );

            var reply = yield send(
                b, a, "Re: " + subject, "<p>Automated reply</p>", received
            );
            check(reply != null, "a reply sent from %s reaches %s".printf(b.name, a.name));
            if (reply != null) {
                check(
                    reply.in_reply_to != null &&
                    received.message_id.equal_to(reply.in_reply_to[0]),
                    "the reply refers to the message"
                );
            }

            // Changing labels, and undoing that

            var labels = Geary.Collection.single(b.account.get_label(label.id));
            var undo = yield b.account.change_email_labels(ids, labels, null, null);
            check(
                label.id in (yield b.remote_labels(received)),
                "Gmail has the added label"
            );
            yield undo.revoke_async(null);
            check(
                !(label.id in (yield b.remote_labels(received))),
                "undo removes it from Gmail"
            );
            yield b.account.change_email_labels(ids, labels, null, null);

            // The form that the search folder uses
            bool is_found = false;
            string received_id = yield gmail_id(b, received);
            for (int i = 0; i < 10 && !is_found; i++) {
                yield sleep(2000);
                is_found = received_id in (
                    yield b.search("label:\"%s\"".printf(label_name))
                );
            }
            check(is_found, "Gmail finds it by its label's quoted name");

            var inbox = b.inbox;
            yield inbox.open_async(NONE, null);
            try {
                var unread = new Geary.EmailFlags();
                unread.add(Geary.EmailFlags.UNREAD);
                yield ((Geary.FolderSupport.Mark) inbox).mark_email_async(
                    ids, null, unread, null
                );
                check(
                    !("UNREAD" in (yield b.remote_labels(received))),
                    "marking it read reaches Gmail"
                );
                var archive = yield ((Geary.FolderSupport.Archive) inbox)
                    .archive_email_async(ids, null);
                check(
                    !("INBOX" in (yield b.remote_labels(received))),
                    "archiving it reaches Gmail"
                );
                yield archive.revoke_async(null);
                check(
                    "INBOX" in (yield b.remote_labels(received)),
                    "undo puts it back in the inbox"
                );

                // Several times and without pauses, since a sync that is
                // already running must not get in the way
                int lost = 0;
                for (int i = 0; i < TRASH_ROUNDS; i++) {
                    var trash = yield ((Geary.FolderSupport.Move) inbox)
                        .move_email_async(
                            ids, b.account.get_special_folder(TRASH).path, null
                        );
                    if (trash == null) {
                        lost++;
                        note("round %d: already in the trash locally".printf(i));
                        break;
                    }
                    var trashed = yield b.remote_labels(received);
                    if (i == 0) {
                        check("TRASH" in trashed, "trashing it reaches Gmail");
                        note("Gmail %s the inbox label".printf(
                            "INBOX" in trashed ? "keeps" : "removes"
                        ));
                    }
                    yield trash.revoke_async(null);
                    var restored = yield b.remote_labels(received);
                    if (!("INBOX" in restored) || "TRASH" in restored ||
                        !(label.id in restored)) {
                        lost++;
                        note("round %d: %s, after undo: %s".printf(
                            i,
                            string.joinv(" ", trashed.to_array()),
                            string.joinv(" ", restored.to_array())
                        ));
                    }
                }
                check(
                    lost == 0,
                    "undo puts it back in the inbox, with its label"
                );
            } finally {
                yield close(inbox);
            }

            // A change made elsewhere

            yield b.account.client.call(
                "POST", "messages/" + GLib.Uri.escape_string(
                    yield gmail_id(b, received)
                ) + "/modify", null,
                Json.from_string("""{"addLabelIds": ["STARRED"], "removeLabelIds": ["%s"]}"""
                    .printf(label.id)),
                null
            );
            yield sleep(2000);
            yield b.sync();
            var now = yield b.find(b.inbox, subject);
            check(
                now != null && now.email_flags.is_flagged(),
                "a star added elsewhere is synced"
            );
            var email_labels = yield b.account.get_email_labels(ids, null);
            check(
                email_labels.get(received.id).is_empty,
                "a label removed elsewhere is synced"
            );

            int size = b.account.list_labels().size;
            yield b.reopen();
            check(
                b.account.list_labels().size == size && size > 0,
                "labels are there at once after a restart"
            );
        } finally {
            yield delete_label(b, label.id);
        }
    }

    private async string gmail_id(Box box, Geary.Email email)
        throws GLib.Error {
        var ids = new Gee.ArrayList<int64?>();
        ids.add(((Geary.ImapDB.EmailIdentifier) email.id).message_id);
        var entries = yield box.account.store.get_by_message_ids(ids, null);
        foreach (var entry in entries.values) {
            return entry.gmail_id;
        }
        throw new Geary.EngineError.NOT_FOUND("No Gmail id");
    }

    private async void run_and_clean_up(Box a, Box b) {
        try {
            if (is_clean_up_only) {
                yield a.account.open_async(null);
                yield b.account.open_async(null);
                yield b.sync();
                foreach (var label in b.account.list_labels()) {
                    if (label.name.has_prefix("gale-live-test/") &&
                        label.name.has_suffix(run_token)) {
                        yield delete_label(b, label.id);
                    }
                }
            } else {
                yield run(a, b);
            }
        } catch (GLib.Error err) {
            check(false, "stopped by an error: " + err.message);
        }
        foreach (var box in new Box[] { a, b }) {
            try {
                int trashed = yield box.trash_run_messages();
                note("%s: moved %d test messages to the trash".printf(
                    box.name, trashed
                ));
                yield box.account.close_async(null);
            } catch (GLib.Error err) {
                check(false, "%s: clean up: %s".printf(box.name, err.message));
            }
        }
    }

    public int main(string[] args) {
        GLib.Intl.setlocale(LocaleCategory.ALL, "");
        if (args.length != 6) {
            stderr.printf("Usage: %s DIR ID-A ADDRESS-A ID-B ADDRESS-B\n", args[0]);
            return 2;
        }
        Geary.RFC822.init();
        Geary.HTML.init();
        Geary.Logging.init();
        GLib.Log.set_writer_func(Geary.Logging.default_log_writer);
        if (GLib.Environment.get_variable("GALE_LIVE_DEBUG") == "1") {
            Geary.Logging.log_to(GLib.stderr);
        }
        run_token = "gt%08x%08x".printf(
            GLib.Random.next_int(), GLib.Random.next_int()
        );
        // To remove what is left of a run that crashed
        string? old_token = GLib.Environment.get_variable("GALE_LIVE_CLEAN_UP");
        if (old_token != null) {
            if (!GLib.Regex.match_simple("^gt[0-9a-f]{16}$", old_token)) {
                stderr.printf("Not the id of a run: %s\n", old_token);
                return 2;
            }
            run_token = old_token;
            is_clean_up_only = true;
        }
        var dir = GLib.File.new_for_path(args[1]);
        var a = new Box("A", args[2], args[3], dir.get_child("a"));
        var b = new Box("B", args[4], args[5], dir.get_child("b"));
        var loop = new GLib.MainLoop();
        run_and_clean_up.begin(a, b, (obj, res) => {
            run_and_clean_up.end(res);
            loop.quit();
        });
        loop.run();
        stdout.printf("%d failed\n", failures);
        return failures == 0 ? 0 : 1;
    }

}
