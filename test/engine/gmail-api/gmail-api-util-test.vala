/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

class Geary.GmailApi.UtilTest : TestCase {

    private const string RAW = """From: Alice <alice@example.com>
To: test@example.com
Subject: Hello
Message-ID: <hello@example.com>
Date: Mon, 2 Nov 2026 10:00:00 +0000

Hi there!
""";


    public UtilTest() {
        base("Geary.GmailApi.UtilTest");
        add_test("base64url_round_trip", base64url_round_trip);
        add_test("base64url_decode_padding", base64url_decode_padding);
        add_test("base64url_large", base64url_large);
        add_test("uid_for_internal_date", uid_for_internal_date_test);
        add_test("window_query", window_query_test);
        add_test("build_query", build_query);
        add_test("label_paths", label_paths);
        add_test("label_materialised", label_materialised);
        add_test("folders_for_labels", folders_for_labels);
        add_test("flags_for_labels", flags_for_labels);
        add_test("labels_for_flag_change", labels_for_flag_change_test);
        add_test("label_change_apply", label_change_apply);
        add_test("move_change", move_change);
        add_test("search_query", search_query);
        add_test("message_from_json", message_from_json);
        add_test("message_to_email", message_to_email);
        add_test("message_without_body", message_without_body);
        add_test("label_from_json", label_from_json);
        add_test("label_names", label_names);
        add_test("category_for", category_for_test);
        add_test("palette", palette);
        add_test("parse_send_as", parse_send_as);
        add_test("is_loopback_url", is_loopback_url);
    }

    public void base64url_large() throws GLib.Error {
        // Raw messages can be many MB; this must be linear time
        uint8[] data = new uint8[8 * 1024 * 1024];
        for (int i = 0; i < data.length; i++) {
            data[i] = (uint8) (i * 7);
        }
        int64 start = GLib.get_monotonic_time();
        string encoded = base64url_encode(data);
        uint8[] decoded = base64url_decode(encoded);
        int64 elapsed_ms = (GLib.get_monotonic_time() - start) / 1000;
        assert_equal<int?>(decoded.length, data.length);
        assert_true(GLib.Memory.cmp(decoded, data, data.length) == 0);
        assert_true(elapsed_ms < 5000, "took %lldms".printf(elapsed_ms));
    }

    public void base64url_round_trip() throws GLib.Error {
        // Bytes chosen so standard base64 contains '+' and '/'
        uint8[] data = { 0xfb, 0xff, 0xfe, 0x3e, 0x3f, 0x00, 0x41 };
        string encoded = base64url_encode(data);
        assert_false("+" in encoded);
        assert_false("/" in encoded);
        assert_false("=" in encoded);
        uint8[] decoded = base64url_decode(encoded);
        assert_equal<int?>(decoded.length, data.length);
        for (int i = 0; i < data.length; i++) {
            assert_equal<int?>(decoded[i], data[i]);
        }
    }

    public void base64url_decode_padding() throws GLib.Error {
        assert_equal((string) base64url_decode("SGk"), "Hi");
        assert_equal((string) base64url_decode("SGk="), "Hi");
        assert_equal((string) base64url_decode("SGVsbG8_\nPz8-"), "Hello???>");
    }

    public void uid_for_internal_date_test() throws GLib.Error {
        assert_equal<int64?>(uid_for_internal_date(1700000000123), 1700000000);
        assert_equal<int64?>(uid_for_internal_date(0), Imap.UID.MIN);
        assert_equal<int64?>(uid_for_internal_date(-5000), Imap.UID.MIN);
        assert_true(uid_for_internal_date(int64.MAX) <= Imap.UID.MAX);
    }

    public void window_query_test() throws GLib.Error {
        var now = new GLib.DateTime.from_unix_utc(1700000000);
        assert_null(window_query(-1, now));
        assert_equal(window_query(0, now), "after:1700000000");
        assert_equal(window_query(1, now), "after:%s".printf((1700000000 - 86400).to_string()));
    }

    public void build_query() throws GLib.Error {
        assert_equal(RestClient.build_query(null), "");
        assert_equal(RestClient.build_query({}), "");
        assert_equal(
            RestClient.build_query({ "labelIds", "INBOX", "q", "after:1 a&b=c" }),
            "?labelIds=INBOX&q=after%3A1%20a%26b%3Dc"
        );
    }

    public void label_paths() throws GLib.Error {
        assert_equal(
            string.joinv("|", new Label("INBOX", "INBOX", true, false).to_path_components()),
            "INBOX"
        );
        assert_equal(
            string.joinv("|", new Label("SENT", "SENT", true, false).to_path_components()),
            "Sent"
        );
        assert_equal(
            string.joinv("|", new Label("Label_1", "Work/Clients/ACME", false, false).to_path_components()),
            "Work|Clients|ACME"
        );
        assert_equal(
            string.joinv("|", new Label("Label_2", "/odd//name/", false, false).to_path_components()),
            "odd|name"
        );
    }

    public void label_materialised() throws GLib.Error {
        assert_true(new Label("INBOX", "INBOX", true, false).is_materialised());
        assert_true(new Label("TRASH", "TRASH", true, false).is_materialised());
        assert_false(new Label("UNREAD", "UNREAD", true, false).is_materialised());
        // Inbox categories are hidden, Important is listed
        foreach (string category in new string[] {
                "CATEGORY_PERSONAL", "CATEGORY_SOCIAL", "CATEGORY_PROMOTIONS",
                "CATEGORY_UPDATES", "CATEGORY_FORUMS"
            }) {
            var label = new Label(category, category, true, false);
            assert_true(label.is_category, category);
            assert_false(label.is_materialised(), category);
        }
        assert_true(new Label("IMPORTANT", "IMPORTANT", true, false).is_materialised());
        // A user label that happens to be named like a category is
        // the user's own and is listed
        var user = new Label("Label_40", "Promotions", false, false);
        assert_false(user.is_category);
        assert_true(user.is_materialised());
        assert_false(new Label("CHAT", "CHAT", true, false).is_materialised());
        assert_true(new Label("Label_1", "Work", false, false).is_materialised());
        assert_false(new Label("Label_2", "Hidden", false, true).is_materialised());
    }

    public void folders_for_labels() throws GLib.Error {
        var materialised = new Gee.HashSet<string>();
        materialised.add_all_array({
            Label.INBOX, Label.TRASH, Label.SPAM, Label.ALL_MAIL, "Label_1"
        });

        var inbox = Labels.folders_for(
            new Gee.ArrayList<string>.wrap({ "INBOX", "UNREAD", "Label_1", "CATEGORY_SOCIAL" }),
            materialised
        );
        assert_equal<int?>(inbox.size, 3);
        assert_true(Label.INBOX in inbox);
        assert_true("Label_1" in inbox);
        assert_true(Label.ALL_MAIL in inbox);

        var archived = Labels.folders_for(
            new Gee.ArrayList<string>.wrap({ "Label_9" }), materialised
        );
        assert_equal<int?>(archived.size, 1);
        assert_true(Label.ALL_MAIL in archived);

        // Trashed messages only appear in Trash, even if labelled
        var trashed = Labels.folders_for(
            new Gee.ArrayList<string>.wrap({ "TRASH", "INBOX", "Label_1" }),
            materialised
        );
        assert_equal<int?>(trashed.size, 1);
        assert_true(Label.TRASH in trashed);

        var spam = Labels.folders_for(
            new Gee.ArrayList<string>.wrap({ "SPAM", "UNREAD" }), materialised
        );
        assert_equal<int?>(spam.size, 1);
        assert_true(Label.SPAM in spam);
    }

    public void flags_for_labels() throws GLib.Error {
        var unread = Labels.flags_for(
            new Gee.ArrayList<string>.wrap({ "INBOX", "UNREAD" })
        );
        assert_true(unread.is_unread());
        assert_false(unread.is_flagged());

        var read_starred = Labels.flags_for(
            new Gee.ArrayList<string>.wrap({ "STARRED" })
        );
        assert_false(read_starred.is_unread());
        assert_true(read_starred.is_flagged());

        var draft = Labels.flags_for(
            new Gee.ArrayList<string>.wrap({ "DRAFT" })
        );
        assert_true(draft.contains(EmailFlags.DRAFT));
    }

    public void labels_for_flag_change_test() throws GLib.Error {
        var add = new Gee.HashSet<string>();
        var remove = new Gee.HashSet<string>();
        Labels.labels_for_flag_change(
            new EmailFlags.with(EmailFlags.FLAGGED),
            new EmailFlags.with(EmailFlags.UNREAD),
            add, remove
        );
        assert_equal<int?>(add.size, 1);
        assert_true(Label.STARRED in add);
        assert_equal<int?>(remove.size, 1);
        assert_true(Label.UNREAD in remove);
    }

    public void label_change_apply() throws GLib.Error {
        var labels = new Gee.ArrayList<string>.wrap({ "INBOX", "UNREAD" });
        var archive = new LabelChange.add_remove(null, Label.INBOX);
        var archived = archive.apply(labels);
        assert_false(Label.INBOX in archived);
        assert_true(Label.UNREAD in archived);
        var restored = archive.inverse(labels).apply(archived);
        assert_true(Label.INBOX in restored);

        var trash = new LabelChange();
        trash.trash = true;
        var trashed = trash.apply(labels);
        assert_true(Label.TRASH in trashed);
        assert_true(trash.inverse(labels).untrash);
        assert_false(Label.TRASH in trash.inverse(labels).apply(trashed));

        var untrash = new LabelChange();
        untrash.untrash = true;
        assert_false(Label.TRASH in untrash.apply(trashed));
    }

    public void move_change() throws GLib.Error {
        var to_trash = Folder.move_change(Label.INBOX, Label.TRASH);
        assert_true(to_trash.trash);
        assert_true(to_trash.to_add.is_empty);

        var to_label = Folder.move_change(Label.INBOX, "Label_1");
        assert_true("Label_1" in to_label.to_add);
        assert_true(Label.INBOX in to_label.to_remove);

        var archive = Folder.move_change(Label.INBOX, Label.ALL_MAIL);
        assert_true(archive.to_add.is_empty);
        assert_true(Label.INBOX in archive.to_remove);

        var from_all = Folder.move_change(Label.ALL_MAIL, Label.INBOX);
        assert_true(Label.INBOX in from_all.to_add);
        assert_true(from_all.to_remove.is_empty);

        var from_sent = Folder.move_change(Label.SENT, "Label_1");
        assert_true("Label_1" in from_sent.to_add);
        assert_true(from_sent.to_remove.is_empty);

        var from_trash = Folder.move_change(Label.TRASH, Label.INBOX);
        assert_true(from_trash.untrash);
        assert_true(Label.INBOX in from_trash.to_add);
        assert_true(from_trash.to_remove.is_empty);

        var to_spam = Folder.move_change(Label.INBOX, Label.SPAM);
        assert_true(Label.SPAM in to_spam.to_add);
        assert_true(Label.INBOX in to_spam.to_remove);

        var not_spam = Folder.move_change(Label.SPAM, Label.INBOX);
        assert_true(Label.INBOX in not_spam.to_add);
        assert_true(Label.SPAM in not_spam.to_remove);
    }

    public void message_without_body() throws GLib.Error {
        string raw = RAW.replace("Hi there!", "");
        var message = new Message.from_json(Json.from_string(
            """{"id": "abc", "labelIds": [], "raw": "%s"}""".printf(
                base64url_encode(raw.data)
            )
        ).get_object());
        var email = message.to_email(
            new ImapDB.EmailIdentifier.no_message_id(new Imap.UID(1))
        );
        // Otherwise it would never be shown
        assert_true(email.fields.fulfills(Email.Field.ALL));
        assert_equal(email.get_preview_as_string(), "");
    }

    public void label_from_json() throws GLib.Error {
        var full = new Label.from_json(Json.from_string("""{
            "id": "Label_1", "name": "Work", "type": "user",
            "labelListVisibility": "labelShowIfUnread",
            "messageListVisibility": "hide",
            "color": {"backgroundColor": "#4A86E8", "textColor": "#ffffff"}
        }""").get_object());
        assert_false(full.is_system);
        assert_false(full.is_hidden);
        assert_false(full.is_shown_on_email);
        assert_equal(full.color.background, "#4a86e8");
        assert_equal(full.color.text, "#ffffff");

        foreach (string color in new string[] {
                "", """, "color": null""", """, "color": {"textColor": "#ffffff"}"""
            }) {
            var plain = new Label.from_json(Json.from_string(
                """{"id": "Label_1", "name": "Work"%s}""".printf(color)
            ).get_object());
            assert_null(plain.color);
            assert_true(plain.is_shown_on_email);
        }
    }

    public void label_names() throws GLib.Error {
        assert_equal(new EmailLabel("1", "Work", true).display_name, "Work");
        assert_equal(new EmailLabel("1", "Work/Big/ACME", true).display_name, "ACME");
        assert_equal(new EmailLabel("1", "Work/", true).display_name, "Work");
        assert_equal(new EmailLabel("1", "/", true).display_name, "/");

        // Sorted by name ignoring case, but never equal
        var a = new EmailLabel("1", "alpha", true);
        var b = new EmailLabel("2", "Beta", true);
        assert_true(a.compare_to(b) < 0);
        assert_true(b.compare_to(a) > 0);
        assert_true(a.compare_to(a) == 0);
        assert_true(a.compare_to(new EmailLabel("3", "Alpha", true)) != 0);
    }

    public void category_for_test() throws GLib.Error {
        assert_true(category_of({}) == InboxCategory.PRIMARY);
        assert_true(category_of({ "INBOX", "UNREAD" }) == InboxCategory.PRIMARY);
        assert_true(category_of({ "CATEGORY_PERSONAL" }) == InboxCategory.PRIMARY);
        assert_true(category_of({ "CATEGORY_SOCIAL" }) == InboxCategory.SOCIAL);
        assert_true(category_of({ "CATEGORY_PROMOTIONS" }) == InboxCategory.PROMOTIONS);
        assert_true(category_of({ "CATEGORY_UPDATES" }) == InboxCategory.UPDATES);
        assert_true(category_of({ "CATEGORY_FORUMS" }) == InboxCategory.FORUMS);
        // Should not happen, but a message must be in only one
        assert_true(
            category_of({ "CATEGORY_FORUMS", "CATEGORY_SOCIAL" }) == InboxCategory.SOCIAL
        );
    }

    private InboxCategory category_of(string[] labels) {
        return Labels.category_for(new Gee.ArrayList<string>.wrap(labels));
    }

    public void palette() throws GLib.Error {
        var colors = Labels.palette();
        assert_equal<int?>(colors.size, 24);
        foreach (var color in colors) {
            assert_true(GLib.Regex.match_simple("^#[0-9a-f]{6}$", color.background));
            assert_true(GLib.Regex.match_simple("^#[0-9a-f]{6}$", color.text));
            assert_false(color.background == color.text);
        }
    }

    public void parse_send_as() throws GLib.Error {
        var addresses = Synchronizer.parse_send_as(Json.from_string("""{"sendAs": [
            {"sendAsEmail": "a@example.com", "displayName": " A ", "signature": "<b>A</b>",
             "verificationStatus": "accepted", "isDefault": true},
            {"sendAsEmail": "b@example.com", "verificationStatus": "pending"},
            {"sendAsEmail": "c@example.com", "displayName": "", "signature": " "},
            {"displayName": "No address"},
            {"sendAsEmail": "p@example.com", "isPrimary": true}
        ]}"""));
        assert_equal<int?>(addresses.size, 3);
        assert_equal(addresses[0].mailbox.address, "p@example.com");
        assert_true(addresses[0].is_primary);
        assert_false(addresses[0].is_default);
        assert_equal(addresses[1].mailbox.address, "a@example.com");
        assert_equal(addresses[1].mailbox.name, "A");
        assert_equal(addresses[1].signature, "<b>A</b>");
        assert_true(addresses[1].is_default);
        assert_equal(addresses[2].mailbox.address, "c@example.com");
        assert_null(addresses[2].mailbox.name);
        assert_null(addresses[2].signature);

        assert_true(Synchronizer.parse_send_as(null).is_empty);
        assert_true(Synchronizer.parse_send_as(Json.from_string("{}")).is_empty);
        assert_true(Synchronizer.parse_send_as(Json.from_string("[]")).is_empty);
    }

    public void is_loopback_url() throws GLib.Error {
        // Access tokens are sent to this, so be strict
        foreach (string url in new string[] {
                "http://127.0.0.1/",
                "http://127.0.0.1:8080/",
                "http://127.0.0.1:8080/path/"
            }) {
            assert_true(RestClient.is_loopback_url(url), url);
        }
        foreach (string url in new string[] {
                "",
                "/",
                "127.0.0.1:8080/",
                "http://127.0.0.1:8080",
                "http://127.0.0.1:8080/path",
                "https://127.0.0.1:8080/",
                "ftp://127.0.0.1/",
                "http://localhost:8080/",
                "http://[::1]:8080/",
                "http://127.0.0.2/",
                "http://0.0.0.0/",
                "http://gmail.googleapis.com/",
                "http://127.0.0.1.example.com/",
                "http://user@127.0.0.1:8080/",
                "http://user:password@127.0.0.1:8080/",
                "http://127.0.0.1:8080@example.com/",
                "http://example.com/http://127.0.0.1/",
                "http://example.com?http://127.0.0.1/",
                "http://example.com#@127.0.0.1/"
            }) {
            assert_false(RestClient.is_loopback_url(url), url);
        }
    }

    public void message_from_json() throws GLib.Error {
        var parser = new Json.Parser();
        parser.load_from_data("""{
            "id": "18c0ffee",
            "threadId": "18c0ffee",
            "labelIds": ["INBOX", "UNREAD"],
            "internalDate": "1700000000123",
            "historyId": "4242",
            "sizeEstimate": 321,
            "raw": "%s"
        }""".printf(base64url_encode(RAW.data)));
        var message = new Message.from_json(parser.get_root().get_object());
        assert_equal(message.id, "18c0ffee");
        assert_equal(message.thread_id, "18c0ffee");
        assert_equal<int?>(message.label_ids.size, 2);
        assert_equal<int64?>(message.internal_date, 1700000000123);
        assert_equal<int64?>(message.history_id, 4242);
        assert_equal<int64?>(message.size_estimate, 321);
        assert_non_null(message.raw);
        assert_equal(message.raw.to_string(), RAW);
        assert_true(message.to_flags().is_unread());
    }

    public void message_to_email() throws GLib.Error {
        var parser = new Json.Parser();
        parser.load_from_data("""{
            "id": "abc",
            "labelIds": ["INBOX", "STARRED"],
            "internalDate": "1700000000000",
            "raw": "%s"
        }""".printf(base64url_encode(RAW.data)));
        var message = new Message.from_json(parser.get_root().get_object());
        var email = message.to_email(
            new ImapDB.EmailIdentifier.no_message_id(new Imap.UID(1700000000))
        );
        assert_true(email.fields.fulfills(Email.Field.ALL));
        assert_equal(email.subject.to_string(), "Hello");
        assert_false(email.email_flags.is_unread());
        assert_true(email.email_flags.is_flagged());
        assert_equal<int64?>(email.properties.date_received.to_unix(), 1700000000);

        var minimal = new Message.from_json(
            Json.from_string("""{"id": "def", "labelIds": []}""").get_object()
        );
        try {
            minimal.to_email(
                new ImapDB.EmailIdentifier.no_message_id(new Imap.UID(1))
            );
            assert_not_reached();
        } catch (ApiError.BAD_REQUEST err) {
            // expected
        }
    }

    public void search_query() throws GLib.Error {
        var root = new FolderRoot("root", false);
        var work = root.get_child("Work").get_child("Big Project");
        var trash = root.get_child("Trash");
        Search.LabelForFolder label_for = (path) => {
            if (path.equal_to(work)) {
                return new Label("Label_1", "Work/Big Project", false, false);
            }
            if (path.equal_to(trash)) {
                return new Label("TRASH", "TRASH", true, false);
            }
            return null;
        };

        var terms = new Gee.ArrayList<SearchQuery.Term>();
        assert_null(Search.to_query(terms, label_for));

        terms.add(new SearchQuery.EmailTextTerm(ALL, EXACT, "big \"plans\""));
        terms.add(new SearchQuery.EmailTextTerm(FROM, EXACT, "jane@example.com"));
        assert_equal(
            Search.to_query(terms, label_for),
            "\"big  plans\" from:\"jane@example.com\""
        );

        terms.clear();
        var to = new SearchQuery.EmailTextTerm.disjunction(
            TO, EXACT, new Gee.ArrayList<string>.wrap({ "a@x.com", "b@x.com" })
        );
        to.is_negated = true;
        terms.add(to);
        terms.add(new SearchQuery.EmailAttachmentTerm());
        var read = new SearchQuery.EmailFlagTerm(EmailFlags.UNREAD);
        read.is_negated = true;
        terms.add(read);
        terms.add(new SearchQuery.EmailFlagTerm(EmailFlags.FLAGGED));
        assert_equal(
            Search.to_query(terms, label_for),
            "-{to:\"a@x.com\" to:\"b@x.com\"} has:attachment -is:unread is:starred"
        );

        terms.clear();
        var date = new GLib.DateTime.from_unix_utc(1700000000);
        terms.add(new SearchQuery.EmailDateTerm(BEFORE, date));
        terms.add(new SearchQuery.EmailDateTerm(SINCE, date));
        terms.add(new SearchQuery.EmailSizeTerm(true, 1024));
        assert_equal(
            Search.to_query(terms, label_for),
            "before:1700000000 after:1699999999 larger:1024"
        );

        terms.clear();
        terms.add(new SearchQuery.EmailFolderTerm(Collection.single(work)));
        terms.add(new SearchQuery.EmailFolderTerm(Collection.single(trash)));
        assert_equal(
            Search.to_query(terms, label_for),
            "label:\"Work/Big Project\" in:trash"
        );

        // Any one of these without an equivalent makes it useless
        var unknown = new SearchQuery.EmailFolderTerm(
            Collection.single(root.get_child("Other"))
        );
        terms.add(unknown);
        assert_null(Search.to_query(terms, label_for));

        // But excluding it makes no difference
        unknown.is_negated = true;
        assert_equal(
            Search.to_query(terms, label_for),
            "label:\"Work/Big Project\" in:trash"
        );

        terms.clear();
        var inner = new Gee.ArrayList<SearchQuery.Term>();
        inner.add(new SearchQuery.EmailTextTerm(SUBJECT, EXACT, "a"));
        inner.add(new SearchQuery.EmailTextTerm(SUBJECT, EXACT, "b"));
        terms.add(new SearchQuery.GroupTerm(true, inner));
        var all = new SearchQuery.GroupTerm(false, inner);
        all.is_negated = true;
        terms.add(all);
        assert_equal(
            Search.to_query(terms, label_for),
            "{subject:\"a\" subject:\"b\"} -(subject:\"a\" subject:\"b\")"
        );
    }

}
