/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

class Accounts.ServiceInformationWidgetTest : TestCase {


    private ServiceInformationWidget? widget = null;
    private Application.CommandStack? commands = null;
    private Geary.ServiceInformation? imap = null;
    private Geary.ServiceInformation? smtp = null;


    public ServiceInformationWidgetTest() {
        base("Accounts.ServiceInformationWidgetTest");
        add_test("change_login", change_login);
        add_test("change_host", change_host);
        add_test("change_security", change_security);
        add_test("change_requirement", change_requirement);
        add_test("read_only", read_only);
    }

    public override void set_up() {
        this.widget = new ServiceInformationWidget();
        this.commands = new Application.CommandStack();

        // Use addresses so no DNS lookups are needed
        this.imap = new Geary.ServiceInformation(Geary.Protocol.IMAP, OTHER);
        this.imap.host = "127.0.0.1";
        this.imap.port = 993;
        this.imap.credentials = new Geary.Credentials(
            PASSWORD, "test@example.com", "secret"
        );
        this.smtp = new Geary.ServiceInformation(Geary.Protocol.SMTP, OTHER);
        this.smtp.host = "127.0.0.1";
        this.smtp.port = 587;
    }

    public override void tear_down() {
        this.widget = null;
        this.commands = null;
        this.imap = null;
        this.smtp = null;
    }

    public void change_login() throws GLib.Error {
        this.widget.edit(this.imap, this.commands, true);
        var login = get_row<Adw.EntryRow>("Login Name");
        var password = get_row<Adw.PasswordEntryRow>("Password");
        assert_false(this.widget.has_changed);
        assert_equal(login.text, "test@example.com");
        assert_false(password.visible);

        login.text = "other@example.com";
        assert_true(this.widget.has_changed);
        assert_false(this.commands.can_undo);

        // Must be possible to enter the password next
        assert_true(password.visible);
        assert_equal(password.text, "");
        assert_false(this.widget.is_valid);
        login.text = "test@example.com";
        assert_false(password.visible);
        wait_until_valid();
        assert_false(this.widget.has_changed);

        login.text = "other@example.com";
        this.widget.commit();
        finish_commands();
        assert_true(this.commands.can_undo);
        assert_equal(this.widget.service.credentials.user, "other@example.com");

        // The old password must not be sent for the new login
        assert_null(this.widget.service.credentials.token);
        assert_true(password.visible);
        assert_false(this.widget.is_valid);
        password.text = "new";
        this.widget.commit();
        assert_equal(this.widget.service.credentials.user, "other@example.com");
        assert_equal(this.widget.service.credentials.token, "new");

        // The original is only updated if the changes work
        assert_equal(this.imap.credentials.user, "test@example.com");

        undo();
        undo();
        assert_false(this.widget.has_changed);
        assert_equal(login.text, "test@example.com");
        assert_false(password.visible);
    }

    public void change_host() throws GLib.Error {
        this.widget.edit(this.imap, this.commands, true);
        var host = get_row<Adw.EntryRow>("IMAP Server");
        assert_equal(host.text, "127.0.0.1");

        host.text = "127.0.0.2:1993";
        // Must not use the address before it has been looked up
        this.widget.commit();
        assert_equal(this.widget.service.host, "127.0.0.1");

        wait_until_valid();
        this.widget.commit();
        assert_equal(this.widget.service.host, "127.0.0.2");
        assert_equal<uint?>(this.widget.service.port, 1993);

        // No port means the default port
        host.text = "127.0.0.2";
        wait_until_valid();
        this.widget.commit();
        assert_equal<uint?>(this.widget.service.port, 993);
        assert_equal(host.text, "127.0.0.2");

        undo();
        assert_equal(host.text, "127.0.0.2:1993");
        undo();
        assert_equal(host.text, "127.0.0.1");
        assert_false(this.widget.has_changed);
    }

    public void change_security() throws GLib.Error {
        this.widget.edit(this.smtp, this.commands, true);
        var security = get_row<TlsComboRow>("Connection Security");
        assert_true(security.method == START_TLS);

        // Changing it should also change the port if the default
        security.method = TRANSPORT;
        assert_true(this.widget.service.transport_security == TRANSPORT);
        assert_equal<uint?>(this.widget.service.port, 465);
        undo();
        assert_true(security.method == START_TLS);
        assert_equal<uint?>(this.widget.service.port, 587);

        // But not otherwise
        this.smtp.port = 2587;
        this.widget.edit(this.smtp, this.commands, true);
        security.method = TRANSPORT;
        assert_equal<uint?>(this.widget.service.port, 2587);
    }

    public void change_requirement() throws GLib.Error {
        this.widget.default_login = "test@example.com";
        this.widget.edit(this.smtp, this.commands, true);
        var requirement = get_row<Adw.ComboRow>("Login");
        var login = get_row<Adw.EntryRow>("Login Name");
        var password = get_row<Adw.PasswordEntryRow>("Password");
        wait_until_valid();
        assert_false(login.visible);
        assert_false(password.visible);

        requirement.selected = Geary.Credentials.Requirement.CUSTOM;
        assert_true(
            this.widget.service.credentials_requirement == CUSTOM
        );
        assert_equal(login.text, "test@example.com");
        assert_true(login.visible);
        assert_true(password.visible);
        assert_false(this.widget.is_valid);

        requirement.selected = Geary.Credentials.Requirement.NONE;
        assert_null(this.widget.service.credentials);
        assert_equal<uint?>(this.widget.service.port, 25);
        assert_true(this.widget.is_valid);

        undo();
        undo();
        assert_equal<uint?>(
            requirement.selected, Geary.Credentials.Requirement.USE_INCOMING
        );
        assert_false(this.widget.has_changed);
    }

    public void read_only() throws GLib.Error {
        this.imap.credentials = new Geary.Credentials(
            OAUTH2, "test@example.com", "token"
        );
        this.widget.edit(this.imap, this.commands, false);
        assert_equal(
            get_row<Adw.EntryRow>("Login Name").text,
            "test@example.com using OAuth2"
        );
        this.widget.commit();
        assert_false(this.widget.has_changed);
        assert_false(this.commands.can_undo);
        assert_true(this.widget.is_valid);
    }

    private void undo() throws GLib.Error {
        finish_commands();
        this.commands.undo.begin(null, this.async_completion);
        this.commands.undo.end(async_result());
    }

    /** Waits for the command stack to have been updated. */
    private void finish_commands() {
        while (this.main_loop.pending()) {
            this.main_loop.iteration(false);
        }
    }

    private void wait_until_valid() throws GLib.Error {
        while (!this.widget.is_valid) {
            this.main_loop.iteration(true);
        }
    }

    private T get_row<T>(string title) throws GLib.Error {
        var row = find_row(this.widget, title);
        assert(row != null);
        return row;
    }

    private Adw.PreferencesRow? find_row(Gtk.Widget parent, string title) {
        for (Gtk.Widget? child = parent.get_first_child();
             child != null;
             child = child.get_next_sibling()) {
            var row = child as Adw.PreferencesRow;
            if (row != null && row.title == title) {
                return row;
            }
            row = find_row(child, title);
            if (row != null) {
                return row;
            }
        }
        return null;
    }

}
