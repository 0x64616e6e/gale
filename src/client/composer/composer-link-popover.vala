/*
 * Copyright 2017 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */


/**
 * A popover for editing a link in the composer.
 *
 * The exact appearance of the popover will depend on the {@link
 * Type} passed to the constructor:
 *
 *  * For {@link Type.NEW_LINK}, the user will be presented with an
 *    insert button and an open button.
 *  * For {@link Type.EXISTING_LINK}, the user will be presented with
 *    an update, delete and open buttons.
 */
[GtkTemplate (ui = "/io/github/dragosboca/Gale/composer-link-popover.ui")]
public class Composer.LinkPopover : Gtk.Popover {

    private const string[] HTTP_SCHEMES = { "http", "https" };
    private const string[] OTHER_SCHEMES = {
        "aim", "apt", "bitcoin", "cvs", "ed2k", "ftp", "file", "finger",
        "git", "gtalk", "irc", "ircs", "irc6", "lastfm", "ldap", "ldaps",
        "magnet", "news", "nntp", "rsync", "sftp", "skype", "smb", "sms",
        "svn", "tel", "telnet", "tftp", "ssh", "webcal", "xmpp"
    };

    /** Determines which version of the UI is presented to the user. */
    public enum Type {
        /** A new link is being created. */
        NEW_LINK,

        /** An existing link is being edited. */
        EXISTING_LINK,
    }

    /**
     * The URL to use for the link.
     *
     * This has a scheme even if none was entered. It is null if what
     * was entered can't be used for a link.
     */
    public string? link_uri {
        owned get { return to_link_uri(this.url.get_text()); }
    }

    [GtkChild] private unowned Gtk.Entry url;

    [GtkChild] private unowned Gtk.Button insert;

    [GtkChild] private unowned Gtk.Button update;

    [GtkChild] private new unowned Gtk.Button remove;

    private Gale.TimeoutManager validation_timeout;


    /** Emitted when the link URL was activated. */
    public signal void link_activate();

    /** Emitted when the delete button was activated. */
    public signal void link_delete();


    /**
     * Returns the URL for a link from what a person has entered.
     *
     * Returns null if it is not valid.
     */
    internal static string? to_link_uri(string entered) {
        string text = entered.strip();
        if (text == "" || GLib.Regex.match_simple("[\\s[:cntrl:]]", text)) {
            return null;
        }

        // Something like "example.com:8080" has a port, not a scheme
        string? scheme = GLib.Uri.parse_scheme(text);
        if (scheme != null && GLib.Regex.match_simple(
                "^[^:/]+:[0-9]+([/?#]|$)", text
            ) && !(scheme.down() in OTHER_SCHEMES)) {
            scheme = null;
        }
        if (scheme == null) {
            if (text.has_prefix("//")) {
                text = "https:" + text;
            } else if (Gale.RFC822.MailboxAddress.is_valid_address(text)) {
                text = "mailto:" + text;
            } else {
                text = "https://" + text;
            }
        }

        try {
            var uri = GLib.Uri.parse(text, PARSE_RELAXED);
            scheme = uri.get_scheme();
            string path = uri.get_path();
            bool is_valid = false;
            if (scheme in HTTP_SCHEMES) {
                is_valid = (
                    uri.get_host() != null &&
                    Gale.Inet.is_valid_display_host(uri.get_host())
                );
            } else if (scheme == "mailto") {
                is_valid = Gale.RFC822.MailboxAddress.is_valid_address(path);
            } else if (scheme in OTHER_SCHEMES) {
                is_valid = (path != "" || uri.get_host() != null);
            }
            return is_valid ? text : null;
        } catch (GLib.UriError err) {
            return null;
        }
    }


    public LinkPopover(Type type) {
        switch (type) {
        case Type.NEW_LINK:
            this.update.visible = false;
            this.remove.visible = false;
            break;
        case Type.EXISTING_LINK:
            this.insert.visible = false;
            break;
        }
        this.validation_timeout = new Gale.TimeoutManager.milliseconds(
            150, validate
        );
    }

    public override void map() {
        base.map();
        this.url.grab_focus();
    }

    public override void dispose() {
        this.validation_timeout.reset();
        base.dispose();
    }

    public void set_link_url(string url) {
        this.url.set_text(url);
        this.validation_timeout.reset(); // Don't update on manual set
        update_sensitivity();
    }

    private void validate() {
        string text = this.url.get_text().strip();
        bool is_valid = update_sensitivity();
        // Don't complain about something that is still being entered
        bool is_incomplete = (
            "https://".has_prefix(text) || "http://".has_prefix(text)
        );

        Gtk.EntryIconPosition pos = Gtk.EntryIconPosition.SECONDARY;
        if (is_valid || is_incomplete) {
            this.url.remove_css_class("error");
            this.url.set_icon_from_icon_name(pos, null);
            this.url.set_tooltip_text(null);
        } else {
            this.url.add_css_class("error");
            this.url.set_icon_from_icon_name(pos, "dialog-error-symbolic");
            this.url.set_tooltip_text(
                text.down().has_prefix("mailto:")
                ? _("Invalid email address")
                : _("Link URL is not correctly formatted, e.g. http://example.com")
            );
        }
        this.url.update_state(
            Gtk.AccessibleState.INVALID,
            is_valid || is_incomplete
            ? Gtk.AccessibleInvalidState.FALSE
            : Gtk.AccessibleInvalidState.TRUE
        );
    }

    private bool update_sensitivity() {
        bool is_valid = (this.link_uri != null);
        this.insert.sensitive = is_valid;
        this.update.sensitive = is_valid;
        return is_valid;
    }

    [GtkCallback]
    private void on_url_changed() {
        this.validation_timeout.start();
    }

    [GtkCallback]
    private void on_activate_popover() {
        if (this.link_uri != null) {
            link_activate();
            popdown();
        } else {
            // Show what is wrong right away
            validate();
        }
    }

    [GtkCallback]
    private void on_remove_clicked() {
        link_delete();
        popdown();
    }
}
