/*
 * Copyright 2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */


public class Components.ValidatorTest : TestCase {


    private Gtk.Entry? entry = null;


    public ValidatorTest() {
        base("Components.ValidatorTest");
        add_test("manual_empty", manual_empty);
        add_test("manual_valid", manual_valid);
        add_test("manual_not_required", manual_not_required);
        add_test("changed", changed);
        add_test("entry_row", entry_row);
        add_test("network_address", network_address);
        add_test("network_address_superseded", network_address_superseded);
        add_test("group", group);
    }

    public override void set_up() {
        this.entry = new Gtk.Entry();
    }

    public override void tear_down() {
        this.entry = null;
    }

    public void manual_empty() throws GLib.Error {
        Validator test_article = new Validator(this.entry);

        bool finished = false;
        Validator.Trigger?  reason = null;
        Validator.Validity? prev_state = null;
        test_article.state_changed.connect((r, p) => {
                finished = true;
                reason = r;
                prev_state = p;
            });

        test_article.validate();

        while (!finished) {
            this.main_loop.iteration(true);
        }

        assert_false(test_article.is_valid);
        assert_true(test_article.state == EMPTY);
        assert_true(reason == MANUAL);
        assert_true(prev_state == INDETERMINATE);
    }

    public void manual_valid() throws GLib.Error {
        this.entry.text = "OHHAI";
        Validator test_article = new Validator(this.entry);

        bool finished = false;
        Validator.Trigger?  reason = null;
        Validator.Validity? prev_state = null;
        test_article.state_changed.connect((r, p) => {
                finished = true;
                reason = r;
                prev_state = p;
            });

        test_article.validate();

        while (!finished) {
            this.main_loop.iteration(true);
        }

        assert_true(test_article.is_valid);
        assert_true(test_article.state == VALID);
        assert_true(reason == MANUAL);
        assert_true(prev_state == INDETERMINATE);
    }

    public void manual_not_required() throws GLib.Error {
        Validator test_article = new Validator(this.entry);
        test_article.is_required = false;

        bool finished = false;
        Validator.Trigger?  reason = null;
        Validator.Validity? prev_state = null;
        test_article.state_changed.connect((r, p) => {
                finished = true;
                reason = r;
                prev_state = p;
            });

        test_article.validate();

        while (!finished) {
            this.main_loop.iteration(true);
        }

        assert_true(test_article.is_valid);
        assert_true(test_article.state == VALID);
        assert_true(reason == MANUAL);
        assert_true(prev_state == INDETERMINATE);
    }

    public void changed() throws GLib.Error {
        Validator test_article = new Validator(this.entry);

        int changes = 0;
        test_article.changed.connect(() => { changes++; });

        // No need to finish editing for it to be validated
        this.entry.text = "OHHAI";
        assert_true(test_article.is_valid);
        assert_true(changes > 0);

        // GTK may remove the old value first
        changes = 0;
        this.entry.text = " ";
        assert_true(test_article.state == EMPTY);
        assert_true(changes > 0);
    }

    public void entry_row() throws GLib.Error {
        var row = new Adw.EntryRow();
        var test_article = new EmailValidator(row);

        bool is_activated = false;
        test_article.activated.connect(() => { is_activated = true; });

        row.text = "nope";
        assert_true(test_article.state == INVALID);
        // Still being edited
        assert_false(row.has_css_class("error"));

        test_article.validate();
        row.entry_activated();
        assert_true(is_activated);

        row.text = "test@example.com";
        assert_true(test_article.is_valid);
        assert_false(row.has_css_class("error"));
    }

    public void network_address() throws GLib.Error {
        var test_article = new NetworkAddressValidator(this.entry, 143);

        this.entry.text = "127.0.0.1";
        assert_true(test_article.state == IN_PROGRESS);
        while (test_article.state == IN_PROGRESS) {
            this.main_loop.iteration(true);
        }
        assert_true(test_article.is_valid);
        assert_equal(test_article.validated_address.hostname, "127.0.0.1");
        assert_equal<uint?>(test_article.validated_address.port, 143);

        // Nothing to look up when just changing the port
        this.entry.text = "127.0.0.1:1143";
        assert_true(test_article.is_valid);
        assert_equal<uint?>(test_article.validated_address.port, 1143);
    }

    public void network_address_superseded() throws GLib.Error {
        var test_article = new NetworkAddressValidator(this.entry);

        this.entry.text = "127.0.0.1";
        this.entry.text = "127.0.0.2";
        this.entry.text = "127.0.0.3";
        while (test_article.state == IN_PROGRESS) {
            this.main_loop.iteration(true);
        }
        assert_true(test_article.is_valid);
        assert_equal(test_article.validated_address.hostname, "127.0.0.3");

        // A pending lookup must not make an empty entry valid
        this.entry.text = "127.0.0.4";
        this.entry.text = "";
        for (int i = 0; i < 50; i++) {
            GLib.Thread.usleep(1000);
            this.main_loop.iteration(false);
        }
        assert_true(test_article.state == EMPTY);
    }

    public void group() throws GLib.Error {
        var other = new Gtk.Entry();
        var test_article = new ValidatorGroup();
        test_article.add_validator(new Validator(this.entry));
        test_article.add_validator(new Validator(other));

        int changes = 0;
        test_article.changed.connect(() => { changes++; });
        assert_false(test_article.is_valid());

        this.entry.text = "OHHAI";
        assert_true(changes > 0);
        assert_false(test_article.is_valid());

        other.text = "OHHAI";
        assert_true(test_article.is_valid());

        // Can't be fixed if not visible, so must not matter
        other.text = "";
        assert_false(test_article.is_valid());
        other.visible = false;
        assert_true(test_article.is_valid());
    }

}
