/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Composer.LinkPopoverTest : TestCase {


    public LinkPopoverTest() {
        base("Composer.LinkPopoverTest");
        add_test("scheme_added", scheme_added);
        add_test("scheme_kept", scheme_kept);
        add_test("invalid", invalid);
    }

    public void scheme_added() throws GLib.Error {
        assert_link("example.com", "https://example.com");
        assert_link(" www.example.com/a?b#c ", "https://www.example.com/a?b#c");
        assert_link("example.com:8080/a", "https://example.com:8080/a");
        assert_link("//example.com/", "https://example.com/");
        assert_link("robin@example.com", "mailto:robin@example.com");
    }

    public void scheme_kept() throws GLib.Error {
        assert_link("http://example.com/", "http://example.com/");
        assert_link("HTTPS://example.com/", "HTTPS://example.com/");
        assert_link("mailto:robin@example.com", "mailto:robin@example.com");
        assert_link("tel:123", "tel:123");
        assert_link("ftp://example.com", "ftp://example.com");
    }

    public void invalid() throws GLib.Error {
        string[] values = {
            "", " ", "https://", "https:/", "two words", "https://exa mple.com/",
            "javascript:alert(1)", "data:text/html,x", "mailto:", "mailto:robin",
            "unknown:thing", "http://", "https://example.com:port/"
        };
        foreach (string value in values) {
            assert_true(LinkPopover.to_link_uri(value) == null, value);
        }
    }

    private void assert_link(string entered, string expected)
        throws GLib.Error {
        assert_equal(LinkPopover.to_link_uri(entered), expected);
    }

}
