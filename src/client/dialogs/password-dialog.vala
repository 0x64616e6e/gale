/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * Displays a dialog for collecting the user's password, without allowing them to change their
 * other data.
 */
[GtkTemplate (ui = "/io/github/dragosboca/Gale/password-dialog.ui")]
public class PasswordDialog : Adw.AlertDialog {

    [GtkChild] private unowned Adw.PreferencesGroup prefs_group;
    [GtkChild] private unowned Adw.ActionRow username_row;
    [GtkChild] private unowned Adw.PasswordEntryRow password_row;
    [GtkChild] private unowned Adw.SwitchRow remember_password_row;

    public PasswordDialog(Gtk.Window? parent,
                          Gale.AccountInformation account,
                          Gale.ServiceInformation service,
                          Gale.Credentials? credentials) {
        if (credentials != null) {
            this.username_row.subtitle = GLib.Markup.escape_text(
                credentials.user
            );
            this.password_row.text = credentials.token ?? "";
        }
        this.remember_password_row.active = service.remember_password;

        if ((service.protocol == Gale.Protocol.SMTP)) {
            this.prefs_group.title = _("SMTP Credentials");
        }

        refresh_ok_button_sensitivity();
        this.password_row.changed.connect(refresh_ok_button_sensitivity);

        this.map.connect(on_map);
        this.unmap.connect(on_unmap);
    }

    private void on_map() {
        this.root.notify["focus-widget"].connect(on_focus_changed);
    }

    private void on_unmap() {
        this.root.notify["focus-widget"].disconnect(on_focus_changed);
    }

    private void on_focus_changed() {
        // When alert dialogs change their layout, which also happens
        // just after being shown in small windows, they end up with the
        // focus on some container. It should always be possible to just
        // enter the password, though.
        GLib.Idle.add(() => {
            Gtk.Widget? focus = (this.root != null) ? this.root.get_focus() : null;
            if (this.get_mapped() &&
                (focus == null || this.password_row.is_ancestor(focus))) {
                this.password_row.grab_focus();
            }
            return GLib.Source.REMOVE;
        });
    }

    private void refresh_ok_button_sensitivity() {
        string password = this.password_row.text;
        set_response_enabled("authenticate", !Gale.String.is_empty_or_whitespace(password));
    }

    public async string? get_password(Gtk.Window? parent,
                                      out bool remember_password) {
        string response = yield choose(parent, null);

        if (response != "authenticate") {
            remember_password = false;
            return null;
        }

        remember_password = this.remember_password_row.active;
        return this.password_row.text;
    }
}

