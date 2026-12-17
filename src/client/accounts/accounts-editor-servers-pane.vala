/*
 * Copyright 2016 Software Freedom Conservancy Inc.
 * Copyright 2018-2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * An account editor pane for editing server details for an account.
 */
[GtkTemplate (ui = "/org/gnome/Geary/accounts_editor_servers_pane.ui")]
internal class Accounts.EditorServersPane : EditorPane, AccountPane, CommandPane {


    /** {@inheritDoc} */
    internal override weak Accounts.Editor editor { get; set; }

    /** {@inheritDoc} */
    internal Geary.AccountInformation account { get ; protected set; }

    /** {@inheritDoc} */
    internal Application.CommandStack commands {
        get; protected set; default = new Application.CommandStack();
    }

    /** {@inheritDoc} */
    internal override bool is_operation_running {
        get { return this._is_operation_running; }
        protected set { update_operation_ui(value); }
    }
    private bool _is_operation_running = false;

    /** {@inheritDoc} */
    internal override Cancellable? op_cancellable {
        get; protected set; default = new GLib.Cancellable();
    }

    /** {@inheritDoc} */
    internal override bool has_unapplied_changes {
        get { return have_switches_changed() || have_services_changed(); }
    }

    // Like the services, these are only copied to the account when
    // applying changes, but are properties so they can be undone
    public bool save_drafts { get; set; }
    public bool save_sent { get; set; }

    private Geary.Engine engine;

    // Only generic, local accounts have editable services
    private bool is_editable;

    private bool is_confirming = false;
    private bool close_when_saved = false;


    [GtkChild] private unowned Adw.WindowTitle window_title;
    [GtkChild] private unowned Gtk.Button back_button;
    [GtkChild] private unowned Gtk.Button cancel_button;
    [GtkChild] private unowned Gtk.Button apply_button;
    [GtkChild] private unowned Adw.Spinner apply_spinner;

    [GtkChild] private unowned Adw.PreferencesPage page;
    [GtkChild] private unowned Adw.ActionRow account_provider_row;
    [GtkChild] private unowned Adw.ActionRow service_provider_row;
    [GtkChild] private unowned Adw.SwitchRow save_drafts_row;
    [GtkChild] private unowned Adw.SwitchRow save_sent_row;

    [GtkChild] private unowned Adw.ActionRow mail_access_row;
    [GtkChild] private unowned ServiceInformationWidget receiving_service_widget;
    [GtkChild] private unowned ServiceInformationWidget sending_service_widget;


    static construct {
        typeof(ServiceInformationWidget).ensure();
    }


    public EditorServersPane(Editor editor, Geary.AccountInformation account) {
        this.editor = editor;
        this.account = account;
        this.engine = editor.application.engine;
        this.is_editable = (
            account.service_provider == OTHER &&
            !editor.accounts.is_goa_account(account)
        );

        // Details

        // Only show an account provider if it is esoteric enough.
        this.account_provider_row.visible =
            editor.accounts.is_goa_account(account);
        fill_in_service_provider();

        this.save_drafts = account.save_drafts;
        this.save_sent = account.save_sent;
        update_switches();
        this.notify["save-drafts"].connect(update_switches);
        this.notify["save-sent"].connect(update_switches);
        this.save_drafts_row.notify["active"].connect(on_save_drafts_changed);
        this.save_sent_row.notify["active"].connect(on_save_sent_changed);

        // XXX GMail and Outlook auto-save sent mail so don't include save sent
        // option, but we shouldn't be hard-coding visible rows like this
        this.save_sent_row.visible = (account.service_provider == OTHER);

        // Services

        if (account.should_use_gmail_api) {
            // IMAP and SMTP are not used at all, so don't show their
            // (unused) server settings
            this.mail_access_row.visible = true;
            this.receiving_service_widget.visible = false;
            this.sending_service_widget.visible = false;
        }
        this.receiving_service_widget.edit(
            account.incoming, this.commands, this.is_editable
        );
        this.sending_service_widget.edit(
            account.outgoing, this.commands, this.is_editable
        );
        if (account.incoming.credentials != null) {
            this.sending_service_widget.default_login =
                account.incoming.credentials.user;
        }

        // Misc plumbing

        connect_account_signals();
        connect_command_signals();

        // Those of the navigation view don't work if there are changes
        var shortcuts = new Gtk.ShortcutController();
        foreach (string trigger in new string[] {
                "Escape",
                get_direction() == RTL ? "<Alt>Right" : "<Alt>Left" }) {
            shortcuts.add_shortcut(
                new Gtk.Shortcut(
                    Gtk.ShortcutTrigger.parse_string(trigger),
                    new Gtk.CallbackAction(on_back_shortcut)
                )
            );
        }
        add_controller(shortcuts);
    }

    ~EditorServersPane() {
        disconnect_account_signals();
        disconnect_command_signals();
    }

    /** {@inheritDoc} */
    protected void update_header() {
        this.window_title.subtitle = this.account.display_name;
    }

    private void fill_in_service_provider() {
        switch (this.account.service_provider) {
        case Geary.ServiceProvider.GMAIL:
            this.service_provider_row.subtitle = _("Gmail");
            break;

        case Geary.ServiceProvider.OUTLOOK:
            this.service_provider_row.subtitle = _("Outlook.com");
            break;

        case Geary.ServiceProvider.OTHER:
            this.service_provider_row.subtitle = this.account.service_label;
            break;
        }
    }

    /** {@inheritDoc} */
    protected void command_executed() {
        this.editor.update_command_actions();
        update_changed();
    }

    /** {@inheritDoc} */
    internal override async void confirm_leaving(bool close_editor) {
        if (this.is_confirming) {
            return;
        }
        if (this.is_operation_running) {
            cancel_operation();
        }
        // Translators: Dialog title when leaving the server settings of
        // an account without having applied changes
        var dialog = new Adw.AlertDialog(
            _("Apply Changes?"),
            can_apply()
            // Translators: Dialog text when leaving the server settings
            // of an account without having applied changes
            ? _("The server settings were changed, but the changes have not been applied yet.")
            // Translators: Dialog text when leaving the server settings
            // of an account without having applied changes, when that
            // is not possible, e.g. since a password is needed
            : _("The server settings were changed, but the changes can’t be applied since some details are missing or not valid.")
        );
        dialog.add_response("cancel", _("_Cancel"));
        dialog.add_response("discard", _("_Discard"));
        dialog.add_response("apply", _("_Apply"));
        dialog.set_response_appearance("discard", DESTRUCTIVE);
        dialog.set_response_appearance("apply", SUGGESTED);
        dialog.set_response_enabled("apply", can_apply());
        dialog.default_response = can_apply() ? "apply" : "cancel";
        dialog.close_response = "cancel";

        this.is_confirming = true;
        string response = yield dialog.choose(this, null);
        this.is_confirming = false;

        switch (response) {
        case "discard":
            if (close_editor) {
                this.editor.force_close();
            } else {
                this.editor.pop_pane();
            }
            break;

        case "apply":
            this.close_when_saved = close_editor;
            this.save.begin();
            break;
        }
    }

    private bool have_switches_changed() {
        return (
            this.save_drafts != this.account.save_drafts ||
            this.save_sent != this.account.save_sent
        );
    }

    private bool have_services_changed() {
        return this.is_editable && (
            this.receiving_service_widget.has_changed ||
            this.sending_service_widget.has_changed
        );
    }

    private bool can_apply() {
        // The services may also be invalid if not changed, e.g. if the
        // password was not remembered
        return (
            have_services_changed()
            ? (this.receiving_service_widget.is_valid &&
               this.sending_service_widget.is_valid)
            : have_switches_changed()
        );
    }

    private void update_changed() {
        bool is_changed = this.has_unapplied_changes;
        this.apply_button.sensitive = (
            !this.is_operation_running && can_apply()
        );
        // The navigation view can't ask, so it must not go back itself
        this.can_pop = !this.is_operation_running && !is_changed;
        this.back_button.visible = !this.is_operation_running && is_changed;
        this.editor.update_can_close();
    }

    private void update_switches() {
        this.save_drafts_row.active = this.save_drafts;
        this.save_sent_row.active = this.save_sent;
    }

    private async void save() {
        GLib.Cancellable cancellable = this.op_cancellable;
        this.receiving_service_widget.commit();
        this.sending_service_widget.commit();

        bool has_changed = have_switches_changed();
        if (have_services_changed()) {
            this.is_operation_running = true;
            bool is_valid = yield validate(cancellable);
            if (cancellable.is_cancelled()) {
                return;
            }
            if (is_valid) {
                // Not cancellable, otherwise only some of the changes
                // might be applied
                has_changed |= yield update_service(
                    this.account.incoming,
                    this.receiving_service_widget.service
                );
                has_changed |= yield update_service(
                    this.account.outgoing,
                    this.sending_service_widget.service
                );
            }
            if (this.is_operation_running) {
                this.is_operation_running = false;
            }
            if (!is_valid) {
                return;
            }
        }

        this.account.save_drafts = this.save_drafts;
        this.account.save_sent = this.save_sent;
        if (has_changed) {
            this.account.changed();
        }
        if (this.close_when_saved) {
            this.editor.force_close();
        } else {
            this.editor.pop_pane();
        }
    }

    private async bool validate(GLib.Cancellable cancellable) {
        // Use a copy here so we can handle any prompting needed
        // (auth, certs) directly, rather than through the main window
        Geary.AccountInformation local_account =
            new Geary.AccountInformation.copy(this.account);
        local_account.untrusted_host.connect(on_untrusted_host);

        string? message = null;
        ServiceInformationWidget? to_focus = null;
        bool focus_login = true;
        bool imap_valid = false;

        try {
            yield this.engine.validate_imap(
                local_account,
                this.receiving_service_widget.service,
                cancellable
            );
            imap_valid = true;
        } catch (Geary.ImapError.UNAUTHENTICATED err) {
            debug("Error authenticating IMAP service: %s", err.message);
            this.receiving_service_widget.show_password = true;
            to_focus = this.receiving_service_widget;
            // Translators: In-app notification label
            message = _("Check your receiving login and password");
        } catch (GLib.TlsError.BAD_CERTIFICATE err) {
            // Nothing to do here, since the untrusted host
            // handler will be dealing with it
            debug("Error validating IMAP certificate: %s", err.message);
        } catch (GLib.IOError.CANCELLED err) {
            // Nothing to do here, someone just cancelled
            debug("IMAP validation was cancelled: %s", err.message);
        } catch (GLib.Error err) {
            Geary.ErrorContext context = new Geary.ErrorContext(err);
            debug("Error validating IMAP service: %s",
                  context.format_full_error());
            to_focus = this.receiving_service_widget;
            focus_login = false;
            // Translators: In-app notification label
            message = _("Check your receiving server details");
        }

        bool smtp_valid = false;
        if (imap_valid) {
            debug("Validating SMTP...");
            try {
                yield this.engine.validate_smtp(
                    local_account,
                    this.sending_service_widget.service,
                    this.receiving_service_widget.service.credentials,
                    cancellable
                );
                smtp_valid = true;
            } catch (Geary.SmtpError.AUTHENTICATION_FAILED err) {
                debug("Error authenticating SMTP service: %s", err.message);
                // There was an SMTP auth error, but IMAP already
                // succeeded, so the user probably needs to
                // specify custom creds here
                this.sending_service_widget.require_login();
                to_focus = this.sending_service_widget;
                // Translators: In-app notification label
                message = _("Check your sending login and password");
            } catch (GLib.TlsError.BAD_CERTIFICATE err) {
                // Nothing to do here, since the untrusted host
                // handler will be dealing with it
                debug("Error validating SMTP certificate: %s", err.message);
            } catch (GLib.IOError.CANCELLED err) {
                // Nothing to do here, someone just cancelled
                debug("SMTP validation was cancelled: %s", err.message);
            } catch (GLib.Error err) {
                Geary.ErrorContext context = new Geary.ErrorContext(err);
                debug("Error validating SMTP service: %s",
                      context.format_full_error());
                to_focus = this.sending_service_widget;
                focus_login = false;
                // Translators: In-app notification label
                message = _("Check your sending server details");
            }
        }

        local_account.untrusted_host.disconnect(on_untrusted_host);

        bool is_valid = imap_valid && smtp_valid;
        debug("Validation complete, is valid: %s", is_valid.to_string());

        if (!is_valid && message != null && !cancellable.is_cancelled()) {
            // Can't focus anything in the pane until it is sensitive
            this.is_operation_running = false;
            if (focus_login) {
                to_focus.focus_login();
            } else {
                to_focus.focus_server();
            }
            this.editor.add_toast(
                new Adw.Toast(
                    // Translators: In-app notification label, the
                    // string substitution is a more detailed reason.
                    _("Account not updated: %s").printf(message)
                )
            );
        }

        return is_valid;
    }

    private async bool update_service(Geary.ServiceInformation existing,
                                      Geary.ServiceInformation copy) {
        bool has_changed = !existing.equal_to(copy);
        if (has_changed) {
            try {
                yield this.editor.accounts.update_local_credentials(
                    this.account, existing, copy, null
                );
            } catch (GLib.Error err) {
                warning(
                    "Could not update %s %s credentials: %s",
                    this.account.id,
                    existing.protocol.to_value(),
                    err.message
                );
            }

            try {
                yield this.engine.update_account_service(
                    this.account, copy, null
                );
            } catch (GLib.Error err) {
                warning(
                    "Could not update %s %s service: %s",
                    this.account.id,
                    existing.protocol.to_value(),
                    err.message
                );
            }
        }
        return has_changed;
    }

    private void update_operation_ui(bool is_running) {
        this._is_operation_running = is_running;

        this.apply_spinner.visible = is_running;
        this.cancel_button.visible = is_running;
        if (is_running) {
            // The focused entry becomes insensitive below, so make sure
            // that key presses still get here
            this.cancel_button.grab_focus();
        }
        this.page.sensitive = !is_running;
        if (!is_running) {
            this.save_drafts_row.grab_focus();
        }
        update_changed();
    }

    private void on_untrusted_host(Geary.AccountInformation account,
                                   Geary.ServiceInformation service,
                                   Geary.Endpoint endpoint,
                                   GLib.TlsConnection cx) {
        this.editor.prompt_pin_certificate.begin(
            account, service, endpoint, this.op_cancellable,
            (obj, res) => {
                try {
                    this.editor.prompt_pin_certificate.end(res);
                } catch (Application.CertificateManagerError err) {
                    // All good, just drop back into the editor
                    // window.
                    return;
                }

                // Kick off another attempt to save
                this.save.begin();
            });
    }

    private void on_save_drafts_changed() {
        if (this.save_drafts_row.active != this.save_drafts) {
            this.commands.execute.begin(
                new Application.PropertyCommand<bool>(
                    this, "save-drafts", this.save_drafts_row.active
                ),
                null
            );
        }
    }

    private void on_save_sent_changed() {
        if (this.save_sent_row.active != this.save_sent) {
            this.commands.execute.begin(
                new Application.PropertyCommand<bool>(
                    this, "save-sent", this.save_sent_row.active
                ),
                null
            );
        }
    }

    [GtkCallback]
    private void on_account_provider_activated() {
        this.editor.show_goa_account.begin(this.account, this.op_cancellable);
    }

    [GtkCallback]
    private void on_service_changed() {
        update_changed();
    }

    // Static since the action would otherwise keep the pane alive
    private static bool on_back_shortcut(Gtk.Widget widget,
                                         GLib.Variant? args) {
        var pane = (EditorServersPane) widget;
        if (!pane.has_unapplied_changes || pane.is_operation_running) {
            return Gdk.EVENT_PROPAGATE;
        }
        pane.confirm_leaving.begin(false);
        return Gdk.EVENT_STOP;
    }

    [GtkCallback]
    private void on_back_button_clicked() {
        this.confirm_leaving.begin(false);
    }

    [GtkCallback]
    private void on_service_activated() {
        this.receiving_service_widget.commit();
        this.sending_service_widget.commit();
        update_changed();
        if (this.apply_button.sensitive) {
            this.close_when_saved = false;
            this.save.begin();
        }
    }

    [GtkCallback]
    private void on_apply_button_clicked() {
        this.close_when_saved = false;
        this.save.begin();
    }

    [GtkCallback]
    private void on_cancel_button_clicked() {
        cancel_operation();
    }

}
