/*
 * Copyright 2017 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

class Geary.Inet.Test : TestCase {

    public Test() {
        base("Geary.Inet.Test");
        add_test("is_valid_display_host_dns", is_valid_display_host_dns);
        add_test("is_valid_display_host_ipv4", is_valid_display_host_ipv4);
        add_test("is_valid_display_host_ipv6", is_valid_display_host_ipv6);
        add_test("is_public_host", is_public_host_test);
        add_test("is_public_address", is_public_address_test);
    }

    public void is_valid_display_host_dns() throws Error {
        assert(is_valid_display_host("foo"));
        assert(is_valid_display_host("Foo"));
        assert(is_valid_display_host("Ƒoo"));
        assert(is_valid_display_host("2oo"));
        assert(is_valid_display_host("foo."));
        assert(is_valid_display_host("foo.bar"));
        assert(is_valid_display_host("foo.bar."));
        assert(is_valid_display_host("foo-bar"));

        assert(!is_valid_display_host(""));
        assert(!is_valid_display_host(" "));
        assert(!is_valid_display_host(" foo"));
        assert(!is_valid_display_host(" foo "));
        assert(!is_valid_display_host("foo bar"));
        assert(!is_valid_display_host("-foo"));
        assert(!is_valid_display_host("foo-"));
    }

    public void is_valid_display_host_ipv4() throws Error {
        assert(is_valid_display_host("123.123.123.123"));
        assert(is_valid_display_host("127.0.0.1"));

        // These are valid host names
        //assert(!is_valid_display_host("123"));
        //assert(!is_valid_display_host("123.123"));
        //assert(!is_valid_display_host("123.123.123"));
        //assert(is_valid_display_host("666.123.123.123"));
    }

    public void is_valid_display_host_ipv6() throws Error {
        assert(is_valid_display_host("FEDC:BA98:7654:3210:FEDC:BA98:7654:3210"));
        assert(is_valid_display_host("1080:0:0:0:8:800:200C:4171"));
        assert(is_valid_display_host("3ffe:2a00:100:7031::1"));
        assert(is_valid_display_host("1080::8:800:200C:417A"));
        assert(is_valid_display_host("::1"));
        assert(is_valid_display_host("::192.9.5.5"));
        assert(is_valid_display_host("::FFFF:129.144.52.38"));
        assert(is_valid_display_host("2010:836B:4179::836B:4179"));

        assert(!is_valid_display_host("1200::AB00:1234::2552:7777:1313"));
        assert(!is_valid_display_host("1200:0000:AB00:1234:O000:2552:7777:1313"));
    }

    public void is_public_host_test() throws Error {
        assert_true(is_public_host("example.com"));
        assert_true(is_public_host("Example.COM."));
        assert_true(is_public_host("a-b.c_d.example"));
        assert_true(is_public_host("über.example"));
        assert_true(is_public_host("8.8.8.8"));
        assert_true(is_public_host("2001:4860:4860::8888"));

        assert_false(is_public_host(""));
        assert_false(is_public_host("."));
        assert_false(is_public_host("printer"));
        assert_false(is_public_host("a..example"));
        assert_false(is_public_host("-a.example"));
        assert_false(is_public_host("a b.example"));
        assert_false(is_public_host("fritz.lan"));
        assert_false(is_public_host("1.2.3"));
        assert_false(is_public_host("192.168.0.1."));
    }

    public void is_public_address_test() throws Error {
        string[] valid = { "1.1.1.1", "172.32.0.1", "100.128.0.1", "2606:4700::1111" };
        foreach (string address in valid) {
            assert_true(
                is_public_address(new GLib.InetAddress.from_string(address)),
                address
            );
        }
        string[] invalid = {
            "0.0.0.0", "10.0.0.1", "127.0.0.2", "169.254.1.1", "172.31.0.1",
            "192.168.0.1", "100.64.0.1", "224.0.0.1", "255.255.255.255",
            "198.18.0.1", "::", "::1", "fe80::1", "fc00::1", "fd12::1",
            "ff02::1", "::ffff:8.8.8.8", "64:ff9b::a00:1", "2002:a00:1::1",
            "2001::1", "2001:db8::1"
        };
        foreach (string address in invalid) {
            assert_false(
                is_public_address(new GLib.InetAddress.from_string(address)),
                address
            );
        }
    }

}
