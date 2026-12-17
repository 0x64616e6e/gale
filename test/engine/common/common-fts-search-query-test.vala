/*
 * Copyright © 2020 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Geary.FtsSearchQueryTest : TestCase {


    private GLib.File? tmp_dir = null;
    private Geary.AccountInformation? config = null;
    private ImapDB.Account? account = null;
    private SnowBall.Stemmer? stemmer = null;


    public FtsSearchQueryTest() {
        base("Geary.FtsSearchQueryTest");
        add_test("email_text_terms", email_text_terms);
        add_test("email_text_terms_stemmed", email_text_terms_stemmed);
        add_test("email_text_terms_specific", email_text_terms_specific);
        add_test("email_text_terms_disjunction", email_text_terms_disjunction);
        add_test("email_flag_terms", email_flag_terms);
        add_test("find_text", find_text);
        add_test("find_numbers", find_numbers);
        add_test("find_subjects", find_subjects);
        add_test("find_addresses", find_addresses);
        add_test("find_special_characters", find_special_characters);
        add_test("find_negated", find_negated);
        add_test("find_groups", find_groups);
        add_test("find_flags", find_flags);
        add_test("find_attachments", find_attachments);
        add_test("find_dates_and_sizes", find_dates_and_sizes);
        add_test("find_folders", find_folders);
        add_test("find_combined", find_combined);
        add_test("matched_words", matched_words);
    }

    public override void set_up() throws GLib.Error {
        this.tmp_dir = GLib.File.new_for_path(
            GLib.DirUtils.make_tmp("geary-common-fts-search-query-test-XXXXXX")
        );

        this.config = new Geary.AccountInformation(
            "test",
            ServiceProvider.OTHER,
            new Mock.CredentialsMediator(),
            new Geary.RFC822.MailboxAddress(null, "test@example.com")
        );

        this.account = new ImapDB.Account(
            config,
            this.tmp_dir,
            GLib.File.new_for_path(Config.SOURCE_ROOT_DIR).get_child("sql")
        );
        this.account.open_async.begin(
            null,
            this.async_completion
        );
        this.account.open_async.end(async_result());

        this.stemmer = new SnowBall.Stemmer("english");

        Db.Context.enable_sql_logging = true;
    }

    public override void tear_down() throws GLib.Error {
        Db.Context.enable_sql_logging = false;

        this.stemmer = null;

        this.account.close_async.begin(
            null,
            this.async_completion
        );
        this.account.close_async.end(async_result());
        this.account = null;
        this.config = null;

        delete_file(this.tmp_dir);
        this.tmp_dir = null;
    }

    public void email_text_terms() throws GLib.Error {
        var single_all_term = new_search_query(
            { new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "test")},
            "test"
        );
        assert_queries(single_all_term);

        var multiple_all_term = new_search_query(
            {
                new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "foo"),
                new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "bar")
            },
            "foo bar"
        );
        assert_queries(multiple_all_term);

        var all_to_term = new_search_query(
            {
                new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "foo"),
                new Geary.SearchQuery.EmailTextTerm(TO, EXACT, "bar")
            },
            "foo to:bar"
        );
        assert_queries(all_to_term);

        var all_to_all_term = new_search_query(
            {
                new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "foo"),
                new Geary.SearchQuery.EmailTextTerm(TO, EXACT, "bar"),
                new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "baz")
            },
            "foo to:bar baz"
        );
        assert_queries(all_to_all_term);
    }

    public void email_text_terms_stemmed() throws GLib.Error {
        var single_all_term = new_search_query(
            { new Geary.SearchQuery.EmailTextTerm(ALL, CONSERVATIVE, "universal")},
            "universal"
        );
        assert_queries(single_all_term);

        var multiple_all_term = new_search_query(
            {
                new Geary.SearchQuery.EmailTextTerm(ALL, CONSERVATIVE, "universal"),
                new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "bar")
            },
            "universal bar"
        );
        assert_queries(multiple_all_term);

        var all_to_term = new_search_query(
            {
                new Geary.SearchQuery.EmailTextTerm(ALL, CONSERVATIVE, "universal"),
                new Geary.SearchQuery.EmailTextTerm(TO, EXACT, "bar")
            },
            "universal to:bar"
        );
        assert_queries(all_to_term);
    }

    public void email_text_terms_specific() throws GLib.Error {
        var single_term = new_search_query(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, EXACT, "test")},
            "subject:test"
        );
        assert_queries(single_term);

        var missing_term = new_search_query(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, EXACT, "")},
            "subject:"
        );
        assert_queries(missing_term);

        var conflicting_property = new_search_query(
            { new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "subject:")},
            "subject:"
        );
        assert_queries(conflicting_property);

        var conflicting_property_and_term = new_search_query(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, EXACT, "subject:")},
            "subject:subject:"
        );
        assert_queries(conflicting_property_and_term);
    }

    public void email_text_terms_disjunction() throws GLib.Error {
        var multiple_all = new_search_query(
            {
                new Geary.SearchQuery.EmailTextTerm.disjunction(
                    ALL, EXACT, new Gee.ArrayList<string>.wrap({ "foo", "bar" })
                )
            },
            "(foo|bar)"
        );
        assert_queries(multiple_all);

        var multiple_subject = new_search_query(
            {
                new Geary.SearchQuery.EmailTextTerm.disjunction(
                    ALL, EXACT, new Gee.ArrayList<string>.wrap({ "foo", "bar" })
                )
            },
            "subject:(foo|bar)"
        );
        assert_queries(multiple_subject);
    }

    public void email_flag_terms() throws GLib.Error {
        var unread = new_search_query(
            { new Geary.SearchQuery.EmailFlagTerm(Geary.EmailFlags.UNREAD)},
            "is:unread"
        );
        assert_queries(unread);

        var read_term = new Geary.SearchQuery.EmailFlagTerm(Geary.EmailFlags.UNREAD);
        read_term.is_negated = true;
        var read = new_search_query({ read_term }, "is:read");
        assert_queries(read);

        var flagged = new_search_query(
            { new Geary.SearchQuery.EmailFlagTerm(Geary.EmailFlags.FLAGGED)},
            "is:flagged"
        );
        assert_queries(flagged);
    }

    public void find_text() throws GLib.Error {
        add_email(1, "Lunch plans", "jane@example.com", "Let's meet at noon");
        add_email(2, "Report", "bob@example.com", "About lunch and unread things");

        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(ALL, CONSERVATIVE, "lunch") },
            { 2, 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, CONSERVATIVE, "lunch") },
            { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(BODY, CONSERVATIVE, "lunch") },
            { 2 }
        );
        // Prefixes, but only if not exact
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, CONSERVATIVE, "lun") },
            { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, EXACT, "lun") }, {}
        );
        // Stemmed form must only be looked for in the same place
        add_email(3, "Connected", "bob@example.com", "");
        add_email(4, "Other", "bob@example.com", "connected");
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, HORIZON, "connections") },
            { 3 }
        );
        // Flags aren't text
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "unread") }, { 2 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "") }, {}
        );
    }

    public void find_numbers() throws GLib.Error {
        add_email(1, "Invoice 2024-17", "jane@example.com", "Total: 120.50");
        add_email(2, "Invoice 2025-17", "jane@example.com", "Order\n12024");

        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, CONSERVATIVE, "2024") },
            { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(ALL, CONSERVATIVE, "2024") },
            { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(ALL, CONSERVATIVE, "202") },
            { 2, 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "202") }, {}
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, EXACT, "Invoice 2024") },
            { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(BODY, CONSERVATIVE, "120.50") },
            { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(BODY, EXACT, "order 12024") },
            { 2 }
        );

        add_email(3, "Covid19 update", "jane@example.com", "7up and mp3");
        foreach (string value in new string[] { "covid19", "7up", "mp3" }) {
            assert_found(
                { new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, value) }, { 3 }
            );
        }

        add_email(4, "Übersicht 2023", "jane@example.com", "ОТЧЕТ 7");
        foreach (string value in new string[] { "übersicht 2023", "Отчет 7" }) {
            assert_found(
                { new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, value) }, { 4 }
            );
        }
    }

    public void find_subjects() throws GLib.Error {
        add_email(1, "Lunch plans", "jane@example.com", "");
        add_email(2, "Report", "jane@example.com", "lunch");
        add_email(3, "Re: Lunch", "jane@example.com", "");
        // As left by old versions
        this.account.db.exec("DELETE FROM MessageSearchTable WHERE rowid = 3");
        this.account.db.exec(
            "INSERT INTO MessageSearchTable (rowid, body) VALUES (3, 'x')"
        );

        assert_found({ new_subject("lunch") }, { 3, 1 });
        assert_found({ new_subject("lunch plans") }, { 1 });
        assert_found({ negate(new_subject("lunch")) }, { 2 });
    }

    public void find_addresses() throws GLib.Error {
        add_email(1, "a", "Jane Doe <jane@example.com>", "");
        add_email(2, "b", "\"Doe, Jane\" <jane.2@example.com>", "");
        add_email(3, "c", "Mary <mary.jane@example.com>", "");
        add_email(4, "d", "jane@example.com.au", "");
        add_email(5, "e", "news@github.example", "", "Jane <JANE@example.com>");

        assert_found({ new_from("jane@example.com") }, { 1 });
        assert_found({ new_from("JANE@Example.com") }, { 1 });
        assert_found({ new_from("jane.2@example.com") }, { 2 });
        assert_found({ new_from("@example.com") }, { 3, 2, 1 });
        assert_found({ new_from("doe") }, { 2, 1 });
        assert_found({ new_from("Jane Doe") }, { 1 });
        // Part of a domain name
        assert_found({ new_from("github") }, { 5 });
        assert_found({ new_from("git") }, {});
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(TO, EXACT, "jane@example.com") },
            { 5 }
        );
        assert_found(
            {
                new Geary.SearchQuery.EmailTextTerm.disjunction(
                    FROM, EXACT, new Gee.ArrayList<string>.wrap(
                        { "jane@example.com", "mary.jane@example.com" }
                    )
                )
            },
            { 3, 1 }
        );
        // As for an account with no address
        assert_found(
            {
                new Geary.SearchQuery.EmailTextTerm.disjunction(
                    FROM, EXACT, new Gee.ArrayList<string>()
                )
            },
            {}
        );
    }

    public void find_special_characters() throws GLib.Error {
        add_email(1, "Say \"hi\" [1]", "o'brien@example.com", "50% off_now *");
        add_email(2, "Grüße aus Köln", "x@example.com", "naïve");

        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, EXACT, "\"hi\"") }, { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, EXACT, "[1]") }, { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, EXACT, "[2]") }, {}
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(BODY, EXACT, "*") }, { 1 }
        );
        assert_found({ new_from("o'brien@example.com") }, { 1 });
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(SUBJECT, CONSERVATIVE, "GRÜSSE") },
            { 2 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailTextTerm(ALL, EXACT, "a' OR 1=1 --") }, {}
        );
    }

    public void find_negated() throws GLib.Error {
        add_email(1, "apple", "a@example.com", "");
        add_email(2, "apple banana", "b@example.com", "");
        add_email(3, "apple cherry", "c@example.com", "");
        add_email(4, "date", "d@example.com", "");

        assert_found(
            { negate(new_subject("banana")) }, { 4, 3, 1 }
        );
        // Each must not match, not only both
        assert_found(
            {
                new_subject("apple"),
                negate(new_subject("banana")),
                negate(new_subject("cherry"))
            },
            { 1 }
        );
        assert_found(
            { negate(new_subject("banana")), negate(new_from("c@example.com")) },
            { 4, 1 }
        );
    }

    public void find_groups() throws GLib.Error {
        add_email(1, "apple", "a@example.com", "");
        add_email(2, "banana", "b@example.com", "");
        add_email(3, "cherry", "b@example.com", "", null, 5000);

        assert_found(
            { new_group(true, { new_subject("apple"), new_subject("banana") }) },
            { 2, 1 }
        );
        // Those using and not using the index
        assert_found(
            {
                new_group(
                    true,
                    {
                        new_subject("apple"),
                        new Geary.SearchQuery.EmailSizeTerm(true, 4000)
                    }
                )
            },
            { 3, 1 }
        );
        assert_found(
            {
                new_from("b@example.com"),
                negate(
                    new_group(true, { new_subject("apple"), new_subject("banana") })
                )
            },
            { 3 }
        );
        assert_found(
            {
                new_group(
                    true,
                    {
                        new_subject("apple"),
                        new_group(
                            false,
                            { new_subject("cherry"), new_from("b@example.com") }
                        )
                    }
                )
            },
            { 3, 1 }
        );
        assert_found({ new_group(true, {}) }, {});
    }

    public void find_flags() throws GLib.Error {
        add_email(1, "a", "a@example.com", "");
        add_email(2, "b", "a@example.com", "unread starred flagged");
        set_flags(1, "UNREAD");
        set_flags(2, "FLAGGED");

        assert_found(
            { new Geary.SearchQuery.EmailFlagTerm(EmailFlags.UNREAD) }, { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailFlagTerm(EmailFlags.FLAGGED) }, { 2 }
        );
        assert_found(
            { negate(new Geary.SearchQuery.EmailFlagTerm(EmailFlags.UNREAD)) },
            { 2 }
        );
    }

    public void find_attachments() throws GLib.Error {
        add_email(1, "a", "a@example.com", "");
        add_email(2, "b", "a@example.com", "");
        add_email(3, "c", "a@example.com", "");
        add_email(4, "d", "a@example.com", "");
        add_attachment(1, "Report_2024.PDF", Mime.DispositionType.ATTACHMENT, null);
        add_attachment(2, "logo.png", Mime.DispositionType.INLINE, "cid1");
        add_attachment(3, "photo.jpg", Mime.DispositionType.INLINE, null);

        assert_found(
            { new Geary.SearchQuery.EmailAttachmentTerm() }, { 3, 1 }
        );
        assert_found(
            { negate(new Geary.SearchQuery.EmailAttachmentTerm()) }, { 4, 2 }
        );
        assert_found({ new_file("pdf") }, { 1 });
        assert_found({ new_file("report_2024.pdf") }, { 1 });
        assert_found({ new_file("t_2") }, { 1 });
        // Not a wildcard
        assert_found({ new_file("t%2") }, {});
        assert_found({ new_file("_") }, { 1 });
    }

    public void find_dates_and_sizes() throws GLib.Error {
        add_email(1, "a", "a@example.com", "", null, 1000);
        add_email(2, "b", "a@example.com", "", null, 2000);
        add_email(3, "c", "a@example.com", "", null, 3000);
        // See add_email()
        var date = new GLib.DateTime.from_unix_utc(2 * 3600);

        assert_found(
            { new Geary.SearchQuery.EmailDateTerm(BEFORE, date) }, { 1 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailDateTerm(SINCE, date) }, { 3, 2 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailSizeTerm(true, 2000) }, { 3 }
        );
        assert_found(
            { new Geary.SearchQuery.EmailSizeTerm(false, 2000) }, { 1 }
        );
        assert_found(
            {
                new Geary.SearchQuery.EmailDateTerm(SINCE, date),
                negate(new Geary.SearchQuery.EmailSizeTerm(true, 2000))
            },
            { 2 }
        );
    }

    public void find_folders() throws GLib.Error {
        FolderRoot root = new FolderRoot("root", false);
        FolderPath work = root.get_child("Work");
        FolderPath nested = work.get_child("Big Project");
        FolderPath trash = root.get_child("Trash");
        int64 work_id = add_folder(work, 0);
        int64 nested_id = add_folder(nested, work_id);
        int64 trash_id = add_folder(trash, 0);

        add_email(1, "a", "a@example.com", "");
        add_email(2, "b", "a@example.com", "");
        add_email(3, "c", "a@example.com", "");
        add_to_folder(1, work_id);
        add_to_folder(1, nested_id);
        add_to_folder(2, nested_id);
        add_to_folder(3, trash_id);

        var ids = new Gee.HashMap<FolderPath,int64?>();
        ids.set(work, work_id);
        ids.set(nested, nested_id);
        ids.set(trash, trash_id);

        assert_found({ new_folder({ work }) }, { 1 }, ids);
        assert_found({ new_folder({ nested }) }, { 2, 1 }, ids);
        assert_found({ new_folder({ work, trash }) }, { 3, 1 }, ids);
        assert_found({ negate(new_folder({ nested })) }, { 3 }, ids);
        assert_found({ new_folder({}) }, {}, ids);
        assert_found(
            { new Geary.SearchQuery.EmailFolderTerm.anywhere() }, { 3, 2, 1 }, ids
        );
        // Not in the database
        assert_found({ new_folder({ root.get_child("other") }) }, {}, ids);

        // Excluding a folder does not depend on the terms
        assert_found(
            { new Geary.SearchQuery.EmailFolderTerm.anywhere() },
            { 2, 1 }, ids, trash_id.to_string()
        );
    }

    public void find_combined() throws GLib.Error {
        add_email(1, "Plan 2024", "jane@example.com", "budget");
        add_email(2, "Plan 2024", "bob@example.com", "budget", null, 9000);
        add_email(3, "Plan", "jane@example.com", "budget", null, 9000);
        set_flags(2, "UNREAD");

        // Values have to be bound in the same order as the conditions
        assert_found(
            {
                new Geary.SearchQuery.EmailSizeTerm(true, 5000),
                new_subject("2024"),
                new Geary.SearchQuery.EmailTextTerm(BODY, CONSERVATIVE, "budget"),
                negate(new_from("jane@example.com")),
                new Geary.SearchQuery.EmailFlagTerm(EmailFlags.UNREAD),
                new Geary.SearchQuery.EmailDateTerm(
                    SINCE, new GLib.DateTime.from_unix_utc(10)
                )
            },
            { 2 }
        );
    }

    public void matched_words() throws GLib.Error {
        add_email(1, "Lunch plans", "jane@example.com", "Unread lunchbox");
        set_flags(1, "UNREAD");

        assert_matched(
            { new Geary.SearchQuery.EmailTextTerm(ALL, CONSERVATIVE, "lunch") },
            "Lunch,lunchbox"
        );
        // Only what was looked for, where it was looked for
        assert_matched(
            {
                new_subject("lunch"),
                new Geary.SearchQuery.EmailFlagTerm(EmailFlags.UNREAD)
            },
            "Lunch"
        );
        assert_matched(
            {
                new_group(true, { new_subject("plans"), new_subject("other") }),
                negate(new_subject("lunch"))
            },
            "plans"
        );
        assert_null(
            new_search_query(
                { new Geary.SearchQuery.EmailFlagTerm(EmailFlags.UNREAD) }, ""
            ).get_match_query(this.account.db.get_primary_connection(), "1")
        );
    }

    private SearchQuery.Term new_subject(string value) {
        return new Geary.SearchQuery.EmailTextTerm(SUBJECT, CONSERVATIVE, value);
    }

    private SearchQuery.Term new_from(string value) {
        return new Geary.SearchQuery.EmailTextTerm(FROM, EXACT, value);
    }

    private SearchQuery.Term new_file(string value) {
        return new Geary.SearchQuery.EmailTextTerm(
            ATTACHMENT_NAME, CONSERVATIVE, value
        );
    }

    private SearchQuery.Term new_group(bool is_disjunction,
                                       SearchQuery.Term[] terms) {
        return new Geary.SearchQuery.GroupTerm(
            is_disjunction, new Gee.ArrayList<SearchQuery.Term>.wrap(terms)
        );
    }

    private SearchQuery.Term new_folder(FolderPath[] folders) {
        return new Geary.SearchQuery.EmailFolderTerm(
            new Gee.ArrayList<FolderPath>.wrap(folders)
        );
    }

    private SearchQuery.Term negate(SearchQuery.Term term) {
        term.is_negated = true;
        return term;
    }

    // Email with higher ids are newer, received that many hours after
    // the epoch
    private void add_email(int id,
                           string subject,
                           string from,
                           string body,
                           string? to = null,
                           int64 size = 1000) throws GLib.Error {
        var cx = this.account.db.get_primary_connection();
        var message = cx.prepare("""
            INSERT INTO MessageTable
                (id, subject, from_field, to_field, internaldate_time_t, rfc822_size)
            VALUES (?, ?, ?, ?, ?, ?)
        """);
        message.bind_rowid(0, id);
        message.bind_string(1, subject);
        message.bind_string(2, from);
        message.bind_string(3, to);
        message.bind_int64(4, id * 3600);
        message.bind_int64(5, size);
        message.exec(null);

        var search = cx.prepare("""
            INSERT INTO MessageSearchTable
                (rowid, subject, "from", receivers, body, flags)
            VALUES (?, ?, ?, ?, ?, '')
        """);
        search.bind_rowid(0, id);
        search.bind_string(1, subject);
        search.bind_string(2, from);
        search.bind_string(3, to);
        search.bind_string(4, body);
        search.exec(null);

        // Always in at least one folder
        add_to_folder(id, 999);
    }

    private int64 add_folder(FolderPath path, int64 parent) throws GLib.Error {
        var stmt = this.account.db.get_primary_connection().prepare(
            "INSERT INTO FolderTable (name, parent_id) VALUES (?, ?)"
        );
        stmt.bind_string(0, path.name);
        if (parent != 0) {
            stmt.bind_rowid(1, parent);
        }
        return stmt.exec_insert(null);
    }

    private void add_to_folder(int id, int64 folder) throws GLib.Error {
        var cx = this.account.db.get_primary_connection();
        if (folder == 999) {
            cx.exec("INSERT OR IGNORE INTO FolderTable (id, name) VALUES (999, 'all')");
        } else {
            cx.exec(
                "DELETE FROM MessageLocationTable WHERE folder_id = 999 AND message_id = %d"
                .printf(id)
            );
        }
        cx.exec("""
            INSERT INTO MessageLocationTable (message_id, folder_id, ordering)
            VALUES (%d, %s, %d)
        """.printf(id, folder.to_string(), id));
    }

    private void set_flags(int id, string flags) throws GLib.Error {
        this.account.db.get_primary_connection().exec(
            "UPDATE MessageSearchTable SET flags = '%s' WHERE rowid = %d".printf(
                flags, id
            )
        );
    }

    private void add_attachment(int id,
                                string name,
                                Mime.DispositionType disposition,
                                string? content_id) throws GLib.Error {
        var stmt = this.account.db.get_primary_connection().prepare("""
            INSERT INTO MessageAttachmentTable
                (message_id, filename, mime_type, disposition, content_id)
            VALUES (?, ?, 'x/y', ?, ?)
        """);
        stmt.bind_rowid(0, id);
        stmt.bind_string(1, name);
        stmt.bind_int(2, disposition);
        stmt.bind_string(3, content_id);
        stmt.exec(null);
    }

    private void assert_found(SearchQuery.Term[] terms,
                              int[] expected,
                              Gee.Map<FolderPath,int64?>? folder_ids = null,
                              string? excluded = null)
        throws GLib.Error {
        var query = new_search_query(terms, "");
        var stmt = query.get_search_query(
            this.account.db.get_primary_connection(),
            null, excluded, true, 100, 0, folder_ids
        );
        string sql = stmt.get_expanded_sql();
        var result = stmt.exec(null);
        string[] found = {};
        while (!result.finished) {
            found += result.int64_at(0).to_string();
            result.next();
        }
        string[] ids = {};
        foreach (int id in expected) {
            ids += id.to_string();
        }
        assert_equal(
            string.joinv(",", found), string.joinv(",", ids),
            "%s: %s".printf(query.to_string(), sql)
        );
    }

    private void assert_matched(SearchQuery.Term[] terms, string expected)
        throws GLib.Error {
        var result = new_search_query(terms, "").get_match_query(
            this.account.db.get_primary_connection(), "1"
        ).exec(null);
        assert_false(result.finished);
        var words = new Gee.TreeSet<string>();
        words.add_all_array(result.nonnull_string_at(1).split(","));
        assert_equal(string.joinv(",", words.to_array()), expected);
    }

    private FtsSearchQuery new_search_query(Geary.SearchQuery.Term[] ops,
                                            string raw)
        throws GLib.Error {
        return new FtsSearchQuery(
            new Gee.ArrayList<Geary.SearchQuery.Term>.wrap(ops),
            raw,
            this.stemmer
        );
    }

    private void assert_queries(FtsSearchQuery query) throws GLib.Error {
        var search = query.get_search_query(
            this.account.db.get_primary_connection(),
            null,
            null,
            false,
            10,
            0
        );
        search.exec(null);

        var search_with_excluded_ids = query.get_search_query(
            this.account.db.get_primary_connection(),
            null,
            "10,20,30,40",
            false,
            10,
            0
        );
        search_with_excluded_ids.exec(null);

        var search_with_exclude_folderless = query.get_search_query(
            this.account.db.get_primary_connection(),
            null,
            null,
            true,
            10,
            0
        );
        search_with_exclude_folderless.exec(null);

        var search_with_both = query.get_search_query(
            this.account.db.get_primary_connection(),
            null,
            "10,20,30,40",
            true,
            10,
            0
        );
        search_with_both.exec(null);

        var match = query.get_match_query(
            this.account.db.get_primary_connection(),
            ""
        );
        if (match != null) {
            match.exec(null);
        }
    }

}
