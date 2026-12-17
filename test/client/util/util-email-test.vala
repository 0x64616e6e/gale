/*
 * Copyright 2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Util.Email.Test : TestCase {


    /** An account with folders like those of real accounts. */
    private class FolderSource : Mock.Account {


        private Gee.List<Geary.Folder> folders =
            new Gee.ArrayList<Geary.Folder>();


        public FolderSource(Geary.AccountInformation config) {
            base(config);
            var root = new Geary.FolderRoot("#test", false);
            add_folder(root.get_child("INBOX"), INBOX);
            add_folder(root.get_child("Bulk"), JUNK);
            add_folder(root.get_child("Receipts"));
            add_folder(root.get_child("Big Project"));
            add_folder(root.get_child("Clients"));
            add_folder(root.get_child("Work"));
            add_folder(root.get_child("Work").get_child("Clients"));
            add_folder(root.get_child("Work").get_child("New Clients"));
            add_folder(root.get_child("2025").get_child("Travel"));
            add_folder(root.get_child("2026").get_child("Travel"));
        }

        public override Gee.Collection<Geary.Folder> list_folders() {
            return this.folders;
        }

        private void add_folder(Geary.FolderPath path,
                                Geary.Folder.SpecialUse use = NONE) {
            this.folders.add(new Mock.Folder(this, null, path, use, null));
        }

    }


    private Application.Configuration? config = null;
    private Geary.AccountInformation? account = null;


    public Test() {
        base("Util.Email.Test");
        add_test("null_originator", null_originator);
        add_test("from_originator", from_originator);
        add_test("sender_originator", sender_originator);
        add_test("reply_to_originator", reply_to_originator);
        add_test("reply_to_via_originator", reply_to_via_originator);
        add_test("plain_via_originator", plain_via_originator);
        add_test("empty_search_query", empty_search_query);
        add_test("plain_search_terms", plain_search_terms);
        add_test("continuation_search_terms", continuation_search_terms);
        add_test("i18n_search_terms", i18n_search_terms);
        add_test("multiple_search_terms", multiple_search_terms);
        add_test("quoted_search_terms", quoted_search_terms);
        add_test("text_op_terms", text_op_terms);
        add_test("text_op_single_me_terms", text_op_single_me_terms);
        add_test("text_op_multiple_me_terms", text_op_multiple_me_terms);
        add_test("boolean_op_terms", boolean_op_terms);
        add_test("invalid_op_terms", invalid_op_terms);
        add_test("merge_senders", merge_senders_test);
        add_test("default_sender", default_sender);
        add_test("sender_for_reply", sender_for_reply);
        add_test("search_tokens", search_tokens);
        add_test("search_token_groups", search_token_groups);
        add_test("replace_search_token", replace_search_token);
        add_test("quote_search_value", quote_search_value);
        add_test("has_attachment_terms", has_attachment_terms);
        add_test("flag_synonym_terms", flag_synonym_terms);
        add_test("date_terms", date_terms);
        add_test("age_terms", age_terms);
        add_test("size_terms", size_terms);
        add_test("folder_terms", folder_terms);
        add_test("folder_terms_without_source", folder_terms_without_source);
        add_test("negated_terms", negated_terms);
        add_test("alternative_terms", alternative_terms);
        add_test("group_terms", group_terms);
        add_test("supported_tokens", supported_tokens);
    }

    public override void set_up() {
        this.config = new Application.Configuration(Application.Client.SCHEMA_ID);
        this.account = new Geary.AccountInformation(
            "test",
            OTHER,
            new Mock.CredentialsMediator(),
            new Geary.RFC822.MailboxAddress("test", "test@example.com")
        );
    }

    public override void tear_down() {
        this.config = null;
        this.account = null;
    }

    public void merge_senders_test() throws GLib.Error {
        this.account.append_sender(
            new Geary.RFC822.MailboxAddress(null, "Alias@example.com")
        );
        var merged = merge_senders(
            this.account.sender_mailboxes, new_service_senders()
        );
        assert_equal<int?>(merged.size, 3);
        // Own name wins, missing ones are taken from the service
        assert_equal(merged[0].to_rfc822_string(), "test <test@example.com>");
        assert_equal(
            merged[1].to_rfc822_string(), "Service Alias <Alias@example.com>"
        );
        assert_equal(
            merged[2].to_rfc822_string(), "Support <support@example.net>"
        );

        // Not supported by the service
        merged = merge_senders(
            this.account.sender_mailboxes,
            Gee.List.empty<Geary.SendAsAddress>()
        );
        assert_equal<int?>(merged.size, 2);
        assert_null(merged[1].name);
    }

    public void default_sender() throws GLib.Error {
        var service = new_service_senders();
        assert_equal(
            choose_default_sender(
                merge_senders(this.account.sender_mailboxes, service), service
            ).address,
            "support@example.net"
        );

        // The user's order is more important
        this.account.insert_sender(
            0, new Geary.RFC822.MailboxAddress(null, "alias@example.com")
        );
        assert_equal(
            choose_default_sender(
                merge_senders(this.account.sender_mailboxes, service), service
            ).address,
            "alias@example.com"
        );

        assert_equal(
            choose_default_sender(
                this.account.sender_mailboxes,
                Gee.List.empty<Geary.SendAsAddress>()
            ).address,
            "alias@example.com"
        );
    }

    public void sender_for_reply() throws GLib.Error {
        var senders = merge_senders(
            this.account.sender_mailboxes, new_service_senders()
        );
        senders.add(new Geary.RFC822.MailboxAddress(null, "a.person@gmail.com"));

        assert_equal(
            find_for_reply(senders, "x@example.org, ALIAS@example.com", null),
            "alias@example.com"
        );
        assert_equal(
            find_for_reply(senders, "x@example.org", "support@example.net"),
            "support@example.net"
        );
        // Any exact match is better than others
        assert_equal(
            find_for_reply(
                senders, "test+shop@example.com", "support@example.net"
            ),
            "support@example.net"
        );
        assert_equal(
            find_for_reply(senders, "support+shop@example.net", null),
            "support@example.net"
        );
        assert_equal(
            find_for_reply(senders, "aperson+x@googlemail.com", null),
            "a.person@gmail.com"
        );
        assert_equal(
            find_for_reply(
                senders, "list@example.org", null, "alias@example.com"
            ),
            "alias@example.com"
        );
        // Dots matter elsewhere
        assert_null(find_for_reply(senders, "al.ias@example.com", null));
        assert_null(find_for_reply(senders, "list@example.org", null));
        assert_null(find_for_reply(senders, null, null));
    }

    private string? find_for_reply(
        Gee.List<Geary.RFC822.MailboxAddress> senders,
        string? to,
        string? cc,
        string? delivered_to = null
    ) throws GLib.Error {
        var email = new_email(
            new Geary.RFC822.MailboxAddress(null, "from@example.org"),
            null,
            null
        );
        email.set_receivers(
            (to != null)
            ? new Geary.RFC822.MailboxAddresses.from_rfc822_string(to) : null,
            (cc != null)
            ? new Geary.RFC822.MailboxAddresses.from_rfc822_string(cc) : null,
            null
        );
        if (delivered_to != null) {
            email.set_message_header(
                new Geary.RFC822.Header(
                    new Geary.Memory.StringBuffer(
                        "Delivered-To: %s\r\n\r\n".printf(delivered_to)
                    )
                )
            );
        }
        Geary.RFC822.MailboxAddress? sender = find_sender_for_reply(
            senders, email
        );
        return sender != null ? sender.address : null;
    }

    private Gee.List<Geary.SendAsAddress> new_service_senders() {
        return new Gee.ArrayList<Geary.SendAsAddress>.wrap({
            new Geary.SendAsAddress(
                new Geary.RFC822.MailboxAddress("Service", "TEST@example.com"),
                null, true, false
            ),
            new Geary.SendAsAddress(
                new Geary.RFC822.MailboxAddress(
                    "Service Alias", "alias@example.com"
                ),
                null, false, false
            ),
            new Geary.SendAsAddress(
                new Geary.RFC822.MailboxAddress(
                    "Support", "support@example.net"
                ),
                null, false, true
            )
        });
    }

    public void null_originator() throws GLib.Error {
        Geary.RFC822.MailboxAddress? originator = get_primary_originator(
            new_email(null, null, null)
        );

        assert_null(originator);
    }

    public void from_originator() throws GLib.Error {
        Geary.RFC822.MailboxAddress? originator = get_primary_originator(
            new_email(
                new Geary.RFC822.MailboxAddress("from", "from@example.com"),
                new Geary.RFC822.MailboxAddress("sender", "sender@example.com"),
                new Geary.RFC822.MailboxAddress("reply-to", "reply-to@example.com")
            )
        );

        assert_non_null(originator);
        assert_equal(originator.name, "from");
        assert_equal(originator.address, "from@example.com");
    }

    public void sender_originator() throws GLib.Error {
        Geary.RFC822.MailboxAddress? originator = get_primary_originator(
            new_email(
                null,
                new Geary.RFC822.MailboxAddress("sender", "sender@example.com"),
                new Geary.RFC822.MailboxAddress("reply-to", "reply-to@example.com")
            )
        );

        assert_non_null(originator);
        assert_equal(originator.name, "sender");
        assert_equal(originator.address, "sender@example.com");
    }

    public void reply_to_originator() throws GLib.Error {
        Geary.RFC822.MailboxAddress? originator = get_primary_originator(
            new_email(
                null,
                null,
                new Geary.RFC822.MailboxAddress("reply-to", "reply-to@example.com")
            )
        );

        assert_non_null(originator);
        assert_equal(originator.name, "reply-to");
        assert_equal(originator.address, "reply-to@example.com");
    }

    public void reply_to_via_originator() throws GLib.Error {
        Geary.RFC822.MailboxAddress? originator = get_primary_originator(
            new_email(
                new Geary.RFC822.MailboxAddress("test via bot", "bot@example.com"),
                null,
                new Geary.RFC822.MailboxAddress("test", "test@example.com")
            )
        );

        assert_non_null(originator);
        assert_equal(originator.name, "test");
        assert_equal(originator.address, "bot@example.com");
    }

    public void plain_via_originator() throws GLib.Error {
        Geary.RFC822.MailboxAddress? originator = get_primary_originator(
            new_email(
                new Geary.RFC822.MailboxAddress("test via bot", "bot@example.com"),
                null,
                null
            )
        );

        assert_non_null(originator);
        assert_equal(originator.name, "test");
        assert_equal(originator.address, "bot@example.com");
    }

    public void empty_search_query() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );
        assert_collection(test_article.parse_query("")).is_empty();
    }

    public void plain_search_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );

        var simple1 = test_article.parse_query("hello");
        assert_collection(simple1).size(1);
        assert_true(simple1[0] is Geary.SearchQuery.EmailTextTerm);
        var text1 = simple1[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text1.target == ALL);
        assert_true(text1.matching_strategy == CONSERVATIVE);
        assert_collection(text1.terms).size(1).contains("hello");

        var simple2 = test_article.parse_query("h");
        assert_collection(simple2).size(1);
        assert_true(simple2[0] is Geary.SearchQuery.EmailTextTerm);
        var text2 = simple2[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text2.terms).size(1).contains("h");

        var simple3 = test_article.parse_query(" h");
        assert_collection(simple3).size(1);
        assert_true(simple3[0] is Geary.SearchQuery.EmailTextTerm);
        var text3 = simple3[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text3.terms).size(1).contains("h");

        var simple4 = test_article.parse_query("h ");
        assert_collection(simple4).size(1);
        assert_true(simple4[0] is Geary.SearchQuery.EmailTextTerm);
        var text4 = simple4[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text4.terms).size(1).contains("h");
    }

    public void continuation_search_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(),
            this.account
        );

        var simple1 = test_article.parse_query("hello-there");
        assert_collection(simple1).size(1);
        assert_true(simple1[0] is Geary.SearchQuery.EmailTextTerm);
        var text1 = simple1[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text1.terms).size(1).contains("hello-there");

        var simple2 = test_article.parse_query("hello-");
        assert_collection(simple2).size(1);
        assert_true(simple2[0] is Geary.SearchQuery.EmailTextTerm);
        var text2 = simple2[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text2.terms).size(1).contains("hello-");

        var simple3 = test_article.parse_query("test@example.com");
        assert_collection(simple2).size(1);
        assert_true(simple3[0] is Geary.SearchQuery.EmailTextTerm);
        var text3 = simple3[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text3.terms).size(1).contains("test@example.com");
    }

    public void i18n_search_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(),
            this.account
        );

        var thai = test_article.parse_query("ภาษาไทย");
        assert_collection(thai).size(2);
        assert_true(thai[0] is Geary.SearchQuery.EmailTextTerm);
        assert_true(thai[1] is Geary.SearchQuery.EmailTextTerm);
        assert_collection(
            ((Geary.SearchQuery.EmailTextTerm) thai[0]).terms
        ).size(1).contains("ภาษา");
        assert_collection(
            ((Geary.SearchQuery.EmailTextTerm) thai[1]).terms
        ).size(1).contains("ไทย");

        var chinese = test_article.parse_query("男子去");
        assert_collection(chinese).size(2);
        assert_true(chinese[0] is Geary.SearchQuery.EmailTextTerm);
        assert_true(chinese[1] is Geary.SearchQuery.EmailTextTerm);
        assert_collection(
            ((Geary.SearchQuery.EmailTextTerm) chinese[0]).terms
        ).size(1).contains("男子");
        assert_collection(
            ((Geary.SearchQuery.EmailTextTerm) chinese[1]).terms
        ).size(1).contains("去");
    }

    public void multiple_search_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );

        var multiple = test_article.parse_query("hello there");
        assert_collection(multiple).size(2);
        assert_true(multiple[0] is Geary.SearchQuery.EmailTextTerm);
        assert_true(multiple[1] is Geary.SearchQuery.EmailTextTerm);
        assert_collection(
            ((Geary.SearchQuery.EmailTextTerm) multiple[0]).terms
        ).size(1).contains("hello");
        assert_collection(
            ((Geary.SearchQuery.EmailTextTerm) multiple[1]).terms
        ).size(1).contains("there");
    }

    public void quoted_search_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );

        var simple1 = test_article.parse_query("\"hello\"");
        assert_collection(simple1).size(1);
        assert_true(simple1[0] is Geary.SearchQuery.EmailTextTerm);
        var text1 = simple1[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text1.target == ALL);
        assert_true(text1.matching_strategy == EXACT);
        assert_collection(text1.terms).size(1).contains("hello");

        var simple2 = test_article.parse_query("\"h\"");
        assert_collection(simple2).size(1);
        assert_true(simple2[0] is Geary.SearchQuery.EmailTextTerm);
        var text2 = simple2[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text2.terms).size(1).contains("h");

        var simple3 = test_article.parse_query(" \"h\"");
        assert_collection(simple3).size(1);
        assert_true(simple3[0] is Geary.SearchQuery.EmailTextTerm);
        var text3 = simple3[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text3.terms).size(1).contains("h");

        var simple4 = test_article.parse_query("\"h");
        assert_collection(simple4).size(1);
        assert_true(simple4[0] is Geary.SearchQuery.EmailTextTerm);
        var text4 = simple4[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text4.terms).size(1).contains("h");

        var simple5 = test_article.parse_query("\"h\" ");
        assert_collection(simple5).size(1);
        assert_true(simple5[0] is Geary.SearchQuery.EmailTextTerm);
        var text5 = simple5[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text5.terms).size(1).contains("h");

        var simple6 = test_article.parse_query("\"hello there\"");
        assert_collection(simple6).size(1);
        assert_true(simple6[0] is Geary.SearchQuery.EmailTextTerm);
        var text6 = simple6[0] as Geary.SearchQuery.EmailTextTerm;
        assert_collection(text6.terms).size(1).contains("hello there");
    }

    public void text_op_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );

        var simple_body = test_article.parse_query("body:hello");
        assert_collection(simple_body).size(1);
        assert_true(simple_body[0] is Geary.SearchQuery.EmailTextTerm, "type");
        var text_body = simple_body[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_body.target == BODY, "target");
        assert_true(text_body.matching_strategy == CONSERVATIVE, "strategy");
        assert_collection(text_body.terms).size(1).contains("hello");

        var simple_body_quoted = test_article.parse_query("body:\"hello\"");
        assert_collection(simple_body_quoted).size(1);
        assert_true(simple_body_quoted[0] is Geary.SearchQuery.EmailTextTerm);
        var text_body_quoted = simple_body_quoted[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_body_quoted.target == BODY);
        assert_true(text_body_quoted.matching_strategy == EXACT);
        assert_collection(text_body_quoted.terms).size(1).contains("hello");

        var simple_attach_name = test_article.parse_query("attachment:hello");
        assert_collection(simple_attach_name).size(1);
        assert_true(simple_attach_name[0] is Geary.SearchQuery.EmailTextTerm);
        var text_attch_name = simple_attach_name[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_attch_name.target == ATTACHMENT_NAME);

        var simple_bcc = test_article.parse_query("bcc:hello");
        assert_collection(simple_bcc).size(1);
        assert_true(simple_bcc[0] is Geary.SearchQuery.EmailTextTerm);
        var text_bcc = simple_bcc[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_bcc.target == BCC);

        var simple_cc = test_article.parse_query("cc:hello");
        assert_collection(simple_cc).size(1);
        assert_true(simple_cc[0] is Geary.SearchQuery.EmailTextTerm);
        var text_cc = simple_cc[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_cc.target == CC);

        var simple_from = test_article.parse_query("from:hello");
        assert_collection(simple_from).size(1);
        assert_true(simple_from[0] is Geary.SearchQuery.EmailTextTerm);
        var text_from = simple_from[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_from.target == FROM);

        var simple_subject = test_article.parse_query("subject:hello");
        assert_collection(simple_subject).size(1);
        assert_true(simple_subject[0] is Geary.SearchQuery.EmailTextTerm);
        var text_subject = simple_subject[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_subject.target == SUBJECT);

        var simple_to = test_article.parse_query("to:hello");
        assert_collection(simple_to).size(1);
        assert_true(simple_to[0] is Geary.SearchQuery.EmailTextTerm);
        var text_to = simple_to[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_to.target == TO);
    }

    public void text_op_single_me_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );

        var simple_to = test_article.parse_query("to:me");
        assert_collection(simple_to).size(1);
        assert_true(simple_to[0] is Geary.SearchQuery.EmailTextTerm);
        var text_to = simple_to[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_to.target == TO);
        assert_true(text_to.matching_strategy == EXACT);
        assert_collection(text_to.terms).size(1).contains("test@example.com");

        var simple_cc = test_article.parse_query("cc:me");
        assert_collection(simple_cc).size(1);
        assert_true(simple_cc[0] is Geary.SearchQuery.EmailTextTerm);
        var text_cc = simple_cc[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_cc.target == CC);
        assert_true(text_cc.matching_strategy == EXACT);
        assert_collection(text_cc.terms).size(1).contains("test@example.com");

        var simple_bcc = test_article.parse_query("bcc:me");
        assert_collection(simple_bcc).size(1);
        assert_true(simple_bcc[0] is Geary.SearchQuery.EmailTextTerm);
        var text_bcc = simple_bcc[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_bcc.target == BCC);
        assert_true(text_bcc.matching_strategy == EXACT);
        assert_collection(text_bcc.terms).size(1).contains("test@example.com");

        var simple_from = test_article.parse_query("from:me");
        assert_collection(simple_from).size(1);
        assert_true(simple_from[0] is Geary.SearchQuery.EmailTextTerm);
        var text_from = simple_from[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_from.target == FROM);
        assert_true(text_from.matching_strategy == EXACT);
        assert_collection(text_from.terms).size(1).contains("test@example.com");
    }

    public void text_op_multiple_me_terms() throws GLib.Error {
        this.account.append_sender(
            new Geary.RFC822.MailboxAddress("test2", "test2@example.com")
        );
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );

        var to = test_article.parse_query("to:me");
        assert_collection(to).size(1);
        assert_true(to[0] is Geary.SearchQuery.EmailTextTerm);
        var text_to = to[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text_to.target == TO);
        assert_true(text_to.matching_strategy == EXACT);
        assert_collection(text_to.terms).size(2).contains(
            "test@example.com"
        ).contains(
            "test@example.com"
        );
    }

    public void boolean_op_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );

        var simple_unread = test_article.parse_query("is:unread");
        assert_true(simple_unread[0] is Geary.SearchQuery.EmailFlagTerm);
        var bool_unread = simple_unread[0] as Geary.SearchQuery.EmailFlagTerm;
        assert_true(
            bool_unread.value.equal_to(Geary.EmailFlags.UNREAD), "unread flag"
        );
        assert_false(bool_unread.is_negated, "unread negated");

        var simple_read = test_article.parse_query("is:read");
        assert_true(simple_read[0] is Geary.SearchQuery.EmailFlagTerm);
        var bool_read = simple_read[0] as Geary.SearchQuery.EmailFlagTerm;
        assert_true(
            bool_read.value.equal_to(Geary.EmailFlags.UNREAD), "read flag"
        );
        assert_true(bool_read.is_negated, "read negated");

        var simple_starred = test_article.parse_query("is:starred");
        assert_true(simple_starred[0] is Geary.SearchQuery.EmailFlagTerm);
        var bool_starred = simple_starred[0] as Geary.SearchQuery.EmailFlagTerm;
        assert_true(
            bool_starred.value.equal_to(Geary.EmailFlags.FLAGGED), "starred flag"
        );
        assert_false(bool_starred.is_negated, "starred negated");
    }

    public void invalid_op_terms() throws GLib.Error {
        var test_article = new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account
        );

        // Nothing to look for yet
        assert_collection(test_article.parse_query("body:")).is_empty();
        assert_collection(test_article.parse_query("from:\"\"")).is_empty();

        var simple2 = test_article.parse_query("blarg:");
        assert_collection(simple2).size(1);
        assert_true(simple2[0] is Geary.SearchQuery.EmailTextTerm);
        var text2 = simple2[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text2.target == ALL);
        assert_true(text2.matching_strategy == CONSERVATIVE);
        assert_collection(text2.terms).size(1).contains("blarg:");

        var simple3 = test_article.parse_query("blarg:hello");
        assert_collection(simple3).size(1);
        assert_true(simple3[0] is Geary.SearchQuery.EmailTextTerm);
        var text3 = simple3[0] as Geary.SearchQuery.EmailTextTerm;
        assert_true(text3.target == ALL);
        assert_true(text3.matching_strategy == CONSERVATIVE);
        assert_collection(text3.terms).size(1).contains("blarg:hello");
    }

    public void search_tokens() throws GLib.Error {
        var test_article = new_factory();

        assert_collection(test_article.tokenise("")).is_empty();
        assert_collection(test_article.tokenise("  ")).is_empty();

        string query = " From:jane -\"two words\" filename:\"a b.pdf\" é ";
        var tokens = test_article.tokenise(query);
        assert_collection(tokens).size(4);

        assert_true(tokens[0].kind == OPERATOR);
        assert_equal(tokens[0].name, "from");
        assert_equal(tokens[0].value, "jane");
        assert_false(tokens[0].is_quoted);
        assert_false(tokens[0].is_negated);
        assert_equal(
            query.slice(tokens[0].start, tokens[0].end), "From:jane"
        );

        assert_true(tokens[1].kind == TEXT);
        assert_equal(tokens[1].value, "two words");
        assert_true(tokens[1].is_quoted);
        assert_true(tokens[1].is_negated);
        assert_equal(
            query.slice(tokens[1].start, tokens[1].end), "-\"two words\""
        );

        assert_equal(tokens[2].name, "attachment");
        assert_equal(tokens[2].value, "a b.pdf");
        assert_true(tokens[2].is_quoted);
        assert_equal(
            query.slice(tokens[2].start, tokens[2].end),
            "filename:\"a b.pdf\""
        );

        assert_equal(tokens[3].value, "é");

        // Still being typed
        var partial = test_article.tokenise("label:\"Big pro");
        assert_collection(partial).size(1);
        assert_equal(partial[0].value, "Big pro");

        var escaped = test_article.tokenise("subject:\"a \\\"b\\\" \\\\\"");
        assert_collection(escaped).size(1);
        assert_equal(escaped[0].value, "a \"b\" \\");

        // Not an operator
        var url = test_article.tokenise("https://example.com/");
        assert_collection(url).size(1);
        assert_true(url[0].kind == TEXT);

        // A hyphen on its own or in a word isn't a minus
        var hyphen = test_article.tokenise("a - b-c");
        assert_collection(hyphen).size(3);
        assert_false(hyphen[1].is_negated);
        assert_false(hyphen[2].is_negated);
        assert_equal(hyphen[2].value, "b-c");
    }

    public void search_token_groups() throws GLib.Error {
        var test_article = new_factory();

        var tokens = test_article.tokenise("(a OR b) {c d}");
        Util.Email.SearchToken.Kind[] kinds = {
            GROUP_START, TEXT, OR, TEXT, GROUP_END,
            ANY_GROUP_START, TEXT, TEXT, GROUP_END
        };
        assert_collection(tokens).size(kinds.length);
        for (int i = 0; i < kinds.length; i++) {
            assert_true(tokens[i].kind == kinds[i], "Token %d".printf(i));
        }

        var value = test_article.tokenise("from:(jane OR \"a) b\") x");
        assert_collection(value).size(2);
        assert_true(value[0].is_group);
        assert_equal(value[0].value, "(jane OR \"a) b\")");
    }

    public void replace_search_token() throws GLib.Error {
        var test_article = new_factory();

        assert_equal(
            test_article.replace_token("", null, "is:unread"), "is:unread"
        );
        assert_equal(
            test_article.replace_token("é ", null, "is:unread"), "é is:unread"
        );

        string query = "é from:jane is:unread b";
        var tokens = test_article.tokenise(query);
        assert_equal(
            test_article.replace_token(query, tokens[1], "from:\"B C\""),
            "é from:\"B C\" is:unread b"
        );
        assert_equal(
            test_article.replace_token(query, tokens[1], null),
            "é is:unread b"
        );
        assert_equal(
            test_article.replace_token(query, tokens[0], null),
            "from:jane is:unread b"
        );
        assert_equal(
            test_article.replace_token(query, tokens[3], null),
            "é from:jane is:unread"
        );

        query = "from:a OR from:b c";
        tokens = test_article.tokenise(query);
        assert_equal(
            test_article.replace_token(query, tokens[0], null), "from:b c"
        );
        assert_equal(
            test_article.replace_token(query, tokens[2], null), "from:a c"
        );
    }

    public void quote_search_value() throws GLib.Error {
        assert_equal(
            SearchExpressionFactory.quote_value("jane@example.com"),
            "jane@example.com"
        );
        assert_equal(
            SearchExpressionFactory.quote_value("Work/Clients"),
            "Work/Clients"
        );
        assert_equal(SearchExpressionFactory.quote_value("é"), "é");

        var test_article = new_factory();
        foreach (string value in new string[] {
                "a b", "a\"b", "a\\b", "a\\", "(a)", "a:b", "{", "a,"
            }) {
            var tokens = test_article.tokenise(
                "subject:" + SearchExpressionFactory.quote_value(value) + " x"
            );
            assert_collection(tokens, value).size(2);
            assert_equal(tokens[0].value, value);
        }
    }

    public void has_attachment_terms() throws GLib.Error {
        var test_article = new_factory();
        foreach (string query in new string[] {
                "has:attachment", "HAS:Attachment"
            }) {
            var terms = test_article.parse_query(query);
            assert_collection(terms, query).size(1);
            assert_true(
                terms[0] is Geary.SearchQuery.EmailAttachmentTerm, query
            );
        }

        // Not the same thing
        var name = test_article.parse_query("filename:pdf");
        assert_collection(name).size(1);
        var text = name[0] as Geary.SearchQuery.EmailTextTerm;
        assert_non_null(text);
        assert_true(text.target == ATTACHMENT_NAME);
        assert_collection(text.terms).size(1).contains("pdf");
    }

    public void flag_synonym_terms() throws GLib.Error {
        var test_article = new_factory(true);
        foreach (string query in new string[] {
                "is:unread", "in:unread", "label:unread", "IS:Unread"
            }) {
            var terms = test_article.parse_query(query);
            assert_collection(terms, query).size(1);
            var flag = terms[0] as Geary.SearchQuery.EmailFlagTerm;
            assert_non_null(flag, query);
            assert_true(flag.value.equal_to(Geary.EmailFlags.UNREAD), query);
            assert_false(flag.is_negated, query);
        }
    }

    public void date_terms() throws GLib.Error {
        var test_article = new_factory();
        foreach (string query in new string[] {
                "after:2026-03-04", "after:2026/3/4", "newer:2026/03/04",
                "after:3/4/2026", "after:\"2026-03-04\""
            }) {
            var terms = test_article.parse_query(query);
            assert_collection(terms, query).size(1);
            var date = terms[0] as Geary.SearchQuery.EmailDateTerm;
            assert_non_null(date, query);
            assert_true(date.comparison == SINCE, query);
            assert_equal(
                date.date.format("%Y-%m-%d %H:%M:%S"),
                "2026-03-04 00:00:00", query
            );
        }
        foreach (string query in new string[] {
                "before:2026-03-04", "older:2026/3/4"
            }) {
            var terms = test_article.parse_query(query);
            var date = terms[0] as Geary.SearchQuery.EmailDateTerm;
            assert_non_null(date, query);
            assert_true(date.comparison == BEFORE, query);
        }

        // Searched for as text, rather than finding everything
        foreach (string query in new string[] {
                "after:2026-13-01", "after:2026-02-30", "after:yesterday",
                "after:2026", "before:1/2/3"
            }) {
            var terms = test_article.parse_query(query);
            assert_collection(terms, query).size(1);
            assert_true(terms[0] is Geary.SearchQuery.EmailTextTerm, query);
        }
    }

    public void age_terms() throws GLib.Error {
        var now = new GLib.DateTime.now_local();
        GLib.DateTime[] expected = {
            now.add_days(-3), now.add_weeks(-2), now.add_months(-1),
            now.add_years(-1)
        };
        string[] values = { "3d", "2W", "1m", "1y" };
        for (int i = 0; i < values.length; i++) {
            var date = SearchExpressionFactory.parse_age(values[i]);
            assert_non_null(date, values[i]);
            assert_true(
                expected[i].difference(date).abs() <= 2 * GLib.TimeSpan.MINUTE,
                values[i]
            );
        }
        foreach (string value in new string[] {
                "", "d", "3", "-3d", "0d", "3x", "3.5d", "99999d"
            }) {
            assert_null(SearchExpressionFactory.parse_age(value), value);
        }

        var test_article = new_factory();
        var older = test_article.parse_query("older_than:1y");
        assert_collection(older).size(1);
        assert_true(
            ((Geary.SearchQuery.EmailDateTerm) older[0]).comparison == BEFORE
        );
        var newer = test_article.parse_query("newer_than:7d");
        assert_collection(newer).size(1);
        assert_true(
            ((Geary.SearchQuery.EmailDateTerm) newer[0]).comparison == SINCE
        );
    }

    public void size_terms() throws GLib.Error {
        assert_equal<int64?>(SearchExpressionFactory.parse_size("100"), 100);
        assert_equal<int64?>(SearchExpressionFactory.parse_size("2k"), 2048);
        assert_equal<int64?>(
            SearchExpressionFactory.parse_size("10M"), 10485760
        );
        assert_equal<int64?>(
            SearchExpressionFactory.parse_size("1.5MB"), 1572864
        );
        foreach (string value in new string[] { "", "M", "-1", "1X", "a" }) {
            assert_equal<int64?>(
                SearchExpressionFactory.parse_size(value), -1, value
            );
        }

        var test_article = new_factory();
        var larger = test_article.parse_query("larger:5M");
        assert_collection(larger).size(1);
        assert_true(((Geary.SearchQuery.EmailSizeTerm) larger[0]).is_larger);
        var smaller = test_article.parse_query("smaller:5M");
        assert_collection(smaller).size(1);
        assert_false(((Geary.SearchQuery.EmailSizeTerm) smaller[0]).is_larger);
    }

    public void folder_terms() throws GLib.Error {
        var test_article = new_factory(true);

        assert_folders(test_article, "in:inbox", { "INBOX" });
        assert_folders(test_article, "in:spam", { "Bulk" });
        assert_folders(test_article, "in:junk", { "Bulk" });
        assert_folders(test_article, "label:receipts", { "Receipts" });
        assert_folders(
            test_article, "label:\"Big Project\"", { "Big Project" }
        );
        // As Gmail writes them
        assert_folders(
            test_article, "label:big-project", { "Big Project" }
        );
        assert_folders(
            test_article, "label:work-new-clients", { "Work/New Clients" }
        );
        assert_folders(
            test_article, "label:\"Work/New Clients\"", { "Work/New Clients" }
        );
        assert_folders(
            test_article, "label:\"new clients\"", { "Work/New Clients" }
        );
        // The whole name wins over the last part of a nested one
        assert_folders(test_article, "label:Clients", { "Clients" });
        assert_folders(
            test_article, "label:Travel", { "2025/Travel", "2026/Travel" }
        );
        // Must not find everything instead
        assert_folders(test_article, "label:missing", {});

        var anywhere = test_article.parse_query("in:anywhere");
        assert_collection(anywhere).size(1);
        assert_true(
            ((Geary.SearchQuery.EmailFolderTerm) anywhere[0]).is_anywhere
        );
    }

    public void folder_terms_without_source() throws GLib.Error {
        var terms = new_factory().parse_query("label:work");
        assert_collection(terms).size(1);
        assert_true(terms[0] is Geary.SearchQuery.EmailTextTerm);
    }

    public void negated_terms() throws GLib.Error {
        var test_article = new_factory(true);

        var terms = test_article.parse_query(
            "hello -there -from:jane -is:unread -is:read"
        );
        assert_collection(terms).size(5);
        bool[] expected = { false, true, true, true, false };
        for (int i = 0; i < expected.length; i++) {
            assert_true(
                terms[i].is_negated == expected[i], "Term %d".printf(i)
            );
        }
        assert_collection(
            ((Geary.SearchQuery.EmailTextTerm) terms[1]).terms
        ).size(1).contains("there");
    }

    public void alternative_terms() throws GLib.Error {
        var test_article = new_factory();

        // Binds more tightly than what is next to it
        var terms = test_article.parse_query(
            "lunch from:jane OR from:\"B C\" OR is:starred"
        );
        assert_collection(terms).size(2);
        assert_true(terms[0] is Geary.SearchQuery.EmailTextTerm);
        var group = terms[1] as Geary.SearchQuery.GroupTerm;
        assert_non_null(group);
        assert_true(group.is_disjunction);
        assert_collection(group.terms).size(3);

        // Only an operator when in capitals, and between two others
        assert_collection(test_article.parse_query("this or that")).size(3);
        assert_collection(test_article.parse_query("OR this")).size(1);
        assert_collection(test_article.parse_query("this OR")).size(1);
        assert_collection(test_article.parse_query("this OR OR that")).size(1);
        // The default
        assert_collection(test_article.parse_query("this AND that")).size(2);
    }

    public void group_terms() throws GLib.Error {
        var test_article = new_factory();

        var any = test_article.parse_query("{from:a from:b}");
        assert_collection(any).size(1);
        assert_true(((Geary.SearchQuery.GroupTerm) any[0]).is_disjunction);

        var value = test_article.parse_query("from:(a OR b)");
        assert_collection(value).size(1);
        var senders = value[0] as Geary.SearchQuery.GroupTerm;
        assert_true(senders.is_disjunction);
        foreach (var term in senders.terms) {
            assert_true(
                ((Geary.SearchQuery.EmailTextTerm) term).target == FROM
            );
        }

        var negated = test_article.parse_query("-(a b)");
        assert_collection(negated).size(1);
        assert_true(negated[0].is_negated);
        assert_false(((Geary.SearchQuery.GroupTerm) negated[0]).is_disjunction);

        var nested = test_article.parse_query("(a OR (b c)) d");
        assert_collection(nested).size(2);
        var outer = nested[0] as Geary.SearchQuery.GroupTerm;
        assert_collection(outer.terms).size(2);

        // Being typed, or just wrong
        assert_collection(test_article.parse_query("(a")).size(1);
        assert_collection(test_article.parse_query("a) b")).size(2);
        assert_collection(test_article.parse_query("()")).is_empty();
        assert_collection(test_article.parse_query("from:(")).is_empty();
        assert_collection(test_article.parse_query("{")).is_empty();
    }

    public void supported_tokens() throws GLib.Error {
        var test_article = new_factory(true);
        foreach (string query in new string[] {
                "from:a", "is:unread", "has:attachment", "label:missing",
                "after:2026-01-01", "newer_than:1d", "larger:1M",
                "from:(a b)"
            }) {
            assert_true(
                test_article.is_supported(test_article.tokenise(query)[0]),
                query
            );
        }
        foreach (string query in new string[] {
                "from:", "is:something", "has:userlabels", "after:x", "hello"
            }) {
            assert_false(
                test_article.is_supported(test_article.tokenise(query)[0]),
                query
            );
        }
    }

    private SearchExpressionFactory new_factory(bool with_folders = false) {
        Geary.Account? source = null;
        if (with_folders) {
            source = new FolderSource(this.account);
        }
        return new SearchExpressionFactory(
            this.config.get_search_strategy(), this.account, source
        );
    }

    private void assert_folders(SearchExpressionFactory factory,
                                string query,
                                string[] expected)
        throws GLib.Error {
        var terms = factory.parse_query(query);
        assert_collection(terms, query).size(1);
        var term = terms[0] as Geary.SearchQuery.EmailFolderTerm;
        assert_non_null(term, query);
        assert_false(term.is_anywhere, query);
        var names = new Gee.TreeSet<string>();
        foreach (var path in term.folders) {
            names.add(string.joinv("/", path.as_array()));
        }
        assert_equal(
            string.joinv(", ", names.to_array()),
            string.joinv(", ", expected),
            query
        );
    }

    private Geary.Email new_email(Geary.RFC822.MailboxAddress? from,
                                  Geary.RFC822.MailboxAddress? sender,
                                  Geary.RFC822.MailboxAddress? reply_to)
        throws GLib.Error {
        Geary.Email email = new Geary.Email(new Mock.EmailIdentifer(1));
        email.set_originators(
            from != null
            ? new Geary.RFC822.MailboxAddresses(Geary.Collection.single(from))
            : null,
            sender,
            reply_to != null
            ? new Geary.RFC822.MailboxAddresses(Geary.Collection.single(reply_to))
            : null
        );
        return email;
    }

}
