/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

class Geary.RFC822.ListUnsubscribeTest : TestCase {


    private const string HTTPS = "List-Unsubscribe: <https://news.example/u?id=1>\r\n";
    private const string POST = "List-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n";
    private const string DKIM = (
        "DKIM-Signature: v=1; a=rsa-sha256; d=news.example; s=sel;\r\n" +
        "\th=From:To:List-Unsubscribe:\r\n\t List-Unsubscribe-Post; bh=abc=;\r\n" +
        "\tb=AbCdEf\r\n\t GhIjKl\r\n"
    );
    private const string RESULTS = (
        "Authentication-Results: mx.example.org;\r\n" +
        "\tdkim=pass header.i=@news.example header.s=sel header.b=AbCdEfGh;\r\n" +
        "\tspf=pass (ok: a; b) smtp.mailfrom=x@news.example\r\n"
    );


    public ListUnsubscribeTest() {
        base("Geary.RFC822.ListUnsubscribeTest");
        add_test("missing", missing);
        add_test("web", web);
        add_test("mail", mail);
        add_test("both", both);
        add_test("malformed", malformed);
        add_test("hostile_web", hostile_web);
        add_test("hostile_mail", hostile_mail);
        add_test("one_click", one_click);
        add_test("one_click_bad_post", one_click_bad_post);
        add_test("one_click_unsigned", one_click_unsigned);
        add_test("one_click_forged_results", one_click_forged_results);
    }

    public void missing() throws GLib.Error {
        assert_true(load("") == null);
        assert_true(load(POST) == null);
        assert_true(load("List-Unsubscribe: \r\n") == null);
    }

    public void web() throws GLib.Error {
        var list = load(HTTPS);
        assert_equal(list.web_uri.to_string(), "https://news.example/u?id=1");
        assert_true(list.mail_to == null);
        assert_false(list.is_one_click);

        // Folded, with comments
        list = load(
            "List-Unsubscribe: (Use this) <https://news.example/\r\n" +
            "\t%61?b=%20c&d>\r\n , (or) <https://other.example/>\r\n"
        );
        // Equivalent, but normalised
        assert_equal(list.web_uri.to_string(), "https://news.example/a?b=%20c&d");

        list = load("list-unsubscribe: <HTTPS://News.Example>\r\n");
        assert_equal(list.web_uri.get_scheme(), "https");
    }

    public void mail() throws GLib.Error {
        var list = load(
            "List-Unsubscribe: <mailto:leave@news.example" +
            "?subject=Please%20remove&body=one%0D%0Atwo&Cc=x@example.com>\r\n"
        );
        assert_true(list.web_uri == null);
        assert_equal(list.mail_to.address, "leave@news.example");
        assert_equal(list.mail_subject, "Please remove");
        assert_equal(list.mail_body, "one\ntwo");
    }

    public void both() throws GLib.Error {
        var list = load(
            "List-Unsubscribe: <mailto:a@news.example>, <http://news.example/>," +
            " <https://news.example/1>, <https://news.example/2>\r\n"
        );
        assert_equal(list.mail_to.address, "a@news.example");
        assert_equal(list.mail_subject, "");
        assert_equal(list.web_uri.get_path(), "/1");
    }

    public void malformed() throws GLib.Error {
        string[] values = {
            "https://news.example/", "<https://news.example/", "<>", "< >",
            "<<>>", "<https://>", "<https:///path>", "<https:news.example>",
            "<mailto:>", "<mailto:nobody>", "<mailto:%ZZ@news.example>",
            "<//news.example/>", "<news.example>", "<ftp://news.example/>",
            ">https://news.example/<", "<https://news.example:99999/>"
        };
        foreach (string value in values) {
            assert_true(
                load("List-Unsubscribe: %s\r\n".printf(value)) == null, value
            );
        }
    }

    public void hostile_web() throws GLib.Error {
        string[] values = {
            "http://news.example/", "javascript:alert(1)",
            "file:///etc/passwd", "data:text/html,x",
            "https://user:pass@news.example/", "https://user@news.example/",
            "https://news.example\\@10.0.0.1/",
            "https://localhost/", "https://LOCALHOST./", "https://router/",
            "https://nas.local/", "https://x.localhost/", "https://a.home.arpa/",
            "https://127.0.0.1/", "https://127.1/", "https://2130706433/",
            "https://0x7f.0.0.1/", "https://0177.0.0.1/", "https://0.0.0.0/",
            "https://10.1.2.3/", "https://172.16.0.1/", "https://192.168.1.1/",
            "https://169.254.169.254/latest/meta-data/", "https://100.64.0.1/",
            "https://[::1]/", "https://[::]/", "https://[fe80::1]/",
            "https://[fe80::1%25eth0]/", "https://[fd00::1]/",
            "https://[::ffff:127.0.0.1]/", "https://[64:ff9b::7f00:1]/",
            "https://[2002:7f00:1::]/"
        };
        foreach (string value in values) {
            assert_true(
                load("List-Unsubscribe: <%s>\r\n".printf(value)) == null, value
            );
        }
    }

    public void hostile_mail() throws GLib.Error {
        string[] values = {
            "mailto:root@localhost", "mailto:root@nas.local",
            "mailto:a@news.example,b@news.example",
            "mailto:a@news.example%0ABcc:%20b@news.example",
            "mailto:a@%E2%80%AEelpmaxe.swen", "mailto:a%FF@news.example"
        };
        foreach (string value in values) {
            assert_true(
                load("List-Unsubscribe: <%s>\r\n".printf(value)) == null, value
            );
        }

        // No way to add other headers or files
        var list = load(
            "List-Unsubscribe: <mailto:a@news.example" +
            "?attach=/etc/passwd&to=b@news.example&subject=x%0D%0ABcc:b@c.d>\r\n"
        );
        assert_equal(list.mail_to.address, "a@news.example");
        assert_equal(list.mail_subject, "");
        assert_equal(list.mail_body, "");
    }

    public void one_click() throws GLib.Error {
        assert_true(load(RESULTS + DKIM + HTTPS + POST).is_one_click);
        assert_true(
            load(RESULTS + DKIM + HTTPS + POST, "MX.example.org").is_one_click
        );
        // Identity may be for a sub-domain, and there may be several
        assert_true(load(
            "Authentication-Results: mx.example.org 1; dkim = fail (bad)" +
            " header.d=other.example; dkim=pass header.i=x@mail.news.example\r\n" +
            DKIM + HTTPS + POST
        ).is_one_click);
        assert_true(load(
            "Authentication-Results: mx.example.org; dkim=PASS header.d=NEWS.example\r\n" +
            DKIM + HTTPS + POST
        ).is_one_click);
    }

    public void one_click_bad_post() throws GLib.Error {
        string signed = RESULTS + DKIM;
        assert_false(load(signed + HTTPS).is_one_click);
        assert_false(load(
            signed + HTTPS + "List-Unsubscribe-Post: List-Unsubscribe=Two\r\n"
        ).is_one_click);
        assert_false(load(
            signed + HTTPS +
            "List-Unsubscribe-Post: List-Unsubscribe=One-Click&a=b\r\n"
        ).is_one_click);
        // It is unknown which of them have been signed
        assert_false(load(signed + HTTPS + HTTPS + POST).is_one_click);
        assert_false(load(signed + HTTPS + POST + POST).is_one_click);
        // Nothing to make a request to
        assert_false(load(
            signed + "List-Unsubscribe: <mailto:a@news.example>\r\n" + POST
        ).is_one_click);
    }

    public void one_click_unsigned() throws GLib.Error {
        assert_false(load(HTTPS + POST).is_one_click);
        assert_false(load(DKIM + HTTPS + POST).is_one_click);
        assert_false(load(RESULTS + HTTPS + POST).is_one_click);
        assert_false(load(
            RESULTS.replace("dkim=pass", "dkim=fail") + DKIM + HTTPS + POST
        ).is_one_click);
        // Does not cover both headers
        assert_false(load(
            RESULTS + DKIM.replace("List-Unsubscribe-Post", "Subject") + HTTPS + POST
        ).is_one_click);
        // Valid, but a different signature
        assert_false(load(
            RESULTS.replace("news.example", "other.example") + DKIM + HTTPS + POST
        ).is_one_click);
        assert_false(load(
            RESULTS.replace("header.s=sel", "header.s=alt") + DKIM + HTTPS + POST
        ).is_one_click);
        assert_false(load(
            RESULTS.replace("header.b=AbCd", "header.b=XxCd") + DKIM + HTTPS + POST
        ).is_one_click);
        assert_false(load(
            RESULTS.replace("@news.example", "@evilnews.example") + DKIM + HTTPS + POST
        ).is_one_click);
        // A copy of a valid signature that claims to cover more
        string valid = DKIM.replace("List-Unsubscribe-Post", "Subject");
        assert_false(load(
            RESULTS + DKIM + valid + HTTPS + POST
        ).is_one_click);
        assert_false(load(
            RESULTS + valid + DKIM + HTTPS + POST
        ).is_one_click);
    }

    public void one_click_forged_results() throws GLib.Error {
        // By the sender, so below those of the server
        string real = "Authentication-Results: mx.example.org; dkim=none\r\n";
        assert_false(load(real + RESULTS + DKIM + HTTPS + POST).is_one_click);
        assert_false(load(
            RESULTS + DKIM + HTTPS + POST, "mx.google.com"
        ).is_one_click);
        // Unknown server, so the results may be from anyone
        assert_false(load(
            RESULTS + DKIM + HTTPS + POST, null
        ).is_one_click);
        // In a comment or a quoted string
        assert_false(load(
            "Authentication-Results: mx.example.org; dkim=none" +
            " (; dkim=pass header.d=news.example;)\r\n" + DKIM + HTTPS + POST
        ).is_one_click);
        assert_false(load(
            "Authentication-Results: mx.example.org; dkim=none" +
            " reason=\"; dkim=pass header.d=news.example;\"\r\n" + DKIM + HTTPS + POST
        ).is_one_click);
        assert_false(load(
            "Authentication-Results: mx.example.org; spf=fail" +
            " smtp.mailfrom=\"x dkim=pass header.d=news.example\"\r\n" +
            DKIM + HTTPS + POST
        ).is_one_click);
    }

    private ListUnsubscribe? load(string headers,
                                  string? server = "mx.example.org")
        throws GLib.Error {
        return ListUnsubscribe.from_header(
            new Header(
                new Memory.StringBuffer("From: a@news.example\r\n" + headers + "\r\n")
            ),
            server
        );
    }

}
