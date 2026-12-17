/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class ConversationUnsubscribeRequestTest : TestCase {


    public ConversationUnsubscribeRequestTest() {
        base("ConversationUnsubscribeRequestTest");
        add_test("redirect", redirect);
        add_test("redirect_unsafe", redirect_unsafe);
        add_test("unsafe_address", unsafe_address);
    }

    public void redirect() throws GLib.Error {
        assert_equal(
            get_redirect(307, "https://other.example/b?c"),
            "https://other.example/b?c"
        );
        assert_equal(get_redirect(302, "/b"), "https://news.example/b");
        // Has been handled, and this is the result
        assert_true(get_redirect(303, "https://other.example/") == null);
    }

    public void redirect_unsafe() throws GLib.Error {
        string?[] locations = {
            null, "", "http://news.example/a", "//localhost/", "file:///etc",
            "https://192.168.1.1/", "https://[::1]/", "https://a:b@news.example/"
        };
        foreach (string? location in locations) {
            try {
                string? target = get_redirect(307, location);
                // An empty one is the same address
                assert_equal(target, "https://news.example/a?u=1");
                assert_equal(location, "");
            } catch (GLib.IOError err) {
                // As expected
            }
        }
    }

    public void unsafe_address() throws GLib.Error {
        var request = new ConversationUnsubscribeRequest(
            GLib.Uri.parse("http://news.example/", NONE)
        );
        request.send.begin(null, this.async_completion);
        try {
            request.send.end(async_result());
            assert_not_reached();
        } catch (GLib.IOError.PERMISSION_DENIED err) {
            // As expected
        }
    }

    private string? get_redirect(uint status, string? location)
        throws GLib.Error {
        GLib.Uri? target = ConversationUnsubscribeRequest.get_redirect(
            GLib.Uri.parse("https://news.example/a?u=1", NONE), status, location
        );
        return target != null ? target.to_string() : null;
    }

}
