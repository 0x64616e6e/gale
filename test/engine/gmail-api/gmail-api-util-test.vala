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
        add_test("label_change_apply_inverse", label_change_apply_inverse);
        add_test("move_change", move_change);
        add_test("message_from_json", message_from_json);
        add_test("message_to_email", message_to_email);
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

    public void label_change_apply_inverse() throws GLib.Error {
        var labels = new Gee.ArrayList<string>.wrap({ "INBOX", "UNREAD" });
        var archive = new LabelChange.add_remove(null, Label.INBOX);
        var archived = archive.apply(labels);
        assert_false(Label.INBOX in archived);
        assert_true(Label.UNREAD in archived);
        var restored = archive.inverse().apply(archived);
        assert_true(Label.INBOX in restored);

        var trash = new LabelChange();
        trash.trash = true;
        var trashed = trash.apply(labels);
        assert_true(Label.TRASH in trashed);
        assert_true(trash.inverse().untrash);
        assert_false(Label.TRASH in trash.inverse().apply(trashed));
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

}
