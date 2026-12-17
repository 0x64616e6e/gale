/*
 * Copyright 2025 Niels De Graef <nielsdegraef@gmail.com>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Selects the transport security used by a mail service.
 */
internal class Accounts.TlsComboRow : Adw.ComboRow {


    // In the order shown to the user: most secure first
    private const Geary.TlsNegotiationMethod[] METHODS = {
        TRANSPORT, START_TLS, NONE
    };


    public Geary.TlsNegotiationMethod method {
        get { return METHODS[this.selected]; }
        set {
            for (uint i = 0; i < METHODS.length; i++) {
                if (METHODS[i] == value) {
                    this.selected = i;
                }
            }
        }
    }


    construct {
        // Translators: This label describes what form of transport
        // security (TLS, StartTLS, etc) used by an account's IMAP or
        // SMTP service.
        this.title = _("Connection Security");

        var labels = new Gtk.StringList(null);
        foreach (Geary.TlsNegotiationMethod method in METHODS) {
            labels.append(method.to_string());
        }
        this.model = labels;

        this.notify["selected"].connect(on_selected_changed);
    }

    private void on_selected_changed() {
        bool is_insecure = (this.method == NONE);
        this.subtitle = is_insecure
            // Translators: Shown when no transport security is
            // selected for an account's IMAP or SMTP service.
            ? _("Passwords and messages are sent unencrypted")
            : "";
        if (is_insecure) {
            add_css_class("warning");
        } else {
            remove_css_class("warning");
        }
    }

}
