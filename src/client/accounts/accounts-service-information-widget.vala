/*
 * Copyright 2016 Software Freedom Conservancy Inc.
 * Copyright 2018-2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A widget for editing a {@link Geary.ServiceInformation} object.
 *
 * Changes are made to {@link service}, a copy of the service being
 * edited, using undo-able commands. They are made when the user has
 * finished editing a value and it is valid, or when {@link commit} is
 * called.
 */
[GtkTemplate (ui = "/org/gnome/Geary/accounts-service-information-widget.ui")]
internal class Accounts.ServiceInformationWidget : Adw.PreferencesGroup {


    /**
     * Sets several values of a service at once.
     *
     * Values depend on each other, e.g. the port on the host, so
     * they must never be seen when only some have been changed.
     */
    private class UpdateCommand : Application.Command {


        private Geary.ServiceInformation service;
        private Geary.ServiceInformation old_values;
        private Geary.ServiceInformation new_values;


        public UpdateCommand(Geary.ServiceInformation service,
                             Geary.ServiceInformation new_values) {
            this.service = service;
            this.old_values = new Geary.ServiceInformation.copy(service);
            this.new_values = new_values;
        }

        public async override void execute(GLib.Cancellable? cancellable)
            throws GLib.Error {
            apply(this.new_values);
        }

        public async override void undo(GLib.Cancellable? cancellable)
            throws GLib.Error {
            apply(this.old_values);
        }

        private void apply(Geary.ServiceInformation values) {
            this.service.freeze_notify();
            this.service.host = values.host;
            this.service.port = values.port;
            this.service.transport_security = values.transport_security;
            this.service.credentials_requirement =
                values.credentials_requirement;
            this.service.credentials = values.credentials;
            this.service.thaw_notify();
        }

    }


    /** The service with all changes made so far. */
    public Geary.ServiceInformation service { get; private set; }

    /** Determines if the rows for the server itself are shown. */
    public bool show_server {
        get { return this._show_server; }
        set {
            this._show_server = value;
            update_visibility();
        }
    }
    private bool _show_server = true;

    /**
     * Determines if the password is always shown.
     *
     * If not, it is only shown once it is needed, so that it is not
     * on display when e.g. only changing the server.
     */
    public bool show_password {
        get { return this._show_password; }
        set {
            this._show_password = value;
            update_visibility();
        }
    }
    private bool _show_password = false;

    /** The initial login when a different login is chosen. */
    public string default_login { get; set; default = ""; }

    /** Determines if all values are valid. */
    public bool is_valid {
        get { return !this.is_editable || this.validators.is_valid(); }
    }

    /** Determines if any values have been changed by the user. */
    public bool has_changed {
        get {
            return this.original != null && (
                !this.original.equal_to(this.service) ||
                this.host_row.text.strip() != this.host_text ||
                this.login_name_row.text.strip() != this.login_text ||
                this.password_row.text != this.password_text
            );
        }
    }

    // Must not be a construct property, the value from the template would
    // be overwritten by the default value then
    public Components.ValidatorGroup validators { get; set; }

    [GtkChild] private unowned Adw.EntryRow host_row;
    [GtkChild] private unowned TlsComboRow security_row;
    [GtkChild] private unowned Adw.ComboRow credentials_requirement_row;
    [GtkChild] private unowned Adw.EntryRow login_name_row;
    [GtkChild] private unowned Adw.PasswordEntryRow password_row;

    [GtkChild] private unowned Components.NetworkAddressValidator host_validator;
    [GtkChild] private unowned Components.Validator login_name_validator;
    [GtkChild] private unowned Components.Validator password_validator;

    private Geary.ServiceInformation? original = null;
    private Application.CommandStack commands;
    private bool is_editable = true;

    // The text of the rows for the current values, to be able to tell
    // if they have been edited since
    private string host_text = "";
    private string login_text = "";
    private string password_text = "";


    /** Fired when a value or its validity has changed. */
    public signal void changed();

    /** Fired when the user pressed Enter and all values are valid. */
    public signal void activated();


    static construct {
        typeof(TlsComboRow).ensure();
        typeof(Components.ValidatorGroup).ensure();
        typeof(Components.Validator).ensure();
        typeof(Components.NetworkAddressValidator).ensure();
    }


    construct {
        // Same order as Geary.Credentials.Requirement
        var requirements = new Gtk.StringList(null);
        requirements.append(Geary.Credentials.Requirement.NONE.to_string());
        requirements.append(
            Geary.Credentials.Requirement.USE_INCOMING.to_string()
        );
        requirements.append(Geary.Credentials.Requirement.CUSTOM.to_string());
        this.credentials_requirement_row.model = requirements;

        this.host_validator.focus_lost.connect(commit_host);
        this.login_name_validator.focus_lost.connect(commit_login);
        this.password_validator.focus_lost.connect(commit_password);
    }


    /**
     * Sets the service to be edited.
     *
     * The given service itself is never changed.
     */
    public void edit(Geary.ServiceInformation service,
                     Application.CommandStack commands,
                     bool is_editable) {
        // Disconnected first so values are not committed as they are
        // being set below
        this.security_row.notify["selected"].disconnect(on_security_changed);
        this.credentials_requirement_row.notify["selected"].disconnect(
            on_requirement_changed
        );
        if (this.service != null) {
            this.service.notify.disconnect(on_service_changed);
        }

        this.original = service;
        this.service = new Geary.ServiceInformation.copy(service);
        this.commands = commands;
        this.is_editable = is_editable;

        this.host_row.title = (service.protocol == Geary.Protocol.IMAP)
            // Translators: This label describes the host name or IP
            // address and port used by an account's IMAP service.
            ? _("IMAP Server")
            // Translators: This label describes the host name or IP
            // address and port used by an account's SMTP service.
            : _("SMTP Server");

        this.host_row.editable = is_editable;
        this.login_name_row.editable = is_editable;
        this.security_row.sensitive = is_editable;
        this.credentials_requirement_row.sensitive = is_editable;

        update();

        this.service.notify.connect(on_service_changed);
        this.security_row.notify["selected"].connect(on_security_changed);
        this.credentials_requirement_row.notify["selected"].connect(
            on_requirement_changed
        );
    }

    /** Updates the service with any values still being edited. */
    public void commit() {
        commit_host();
        commit_login();
        commit_password();
    }

    /** Asks for a login for this service only. */
    public void require_login() {
        this.credentials_requirement_row.selected =
            Geary.Credentials.Requirement.CUSTOM;
        this.show_password = true;
    }

    public void focus_server() {
        this.host_row.grab_focus();
    }

    public void focus_login() {
        if (this.login_name_row.text == "") {
            this.login_name_row.grab_focus();
        } else {
            this.password_row.grab_focus();
            // It may have been focused first, and so its text selected
            this.login_name_row.select_region(0, 0);
        }
    }

    private void update() {
        string host = get_host_text();
        if (this.host_text != host) {
            this.host_text = host;
            set_text(this.host_row, host);
        }

        string login = get_login_text();
        if (this.login_text != login) {
            this.login_text = login;
            set_text(this.login_name_row, login);
        }

        Geary.Credentials? credentials = this.service.credentials;
        string password = (credentials != null) ? credentials.token ?? "" : "";
        if (this.password_text != password) {
            this.password_text = password;
            set_text(this.password_row, password);
        }

        this.security_row.method = this.service.transport_security;
        this.credentials_requirement_row.selected =
            this.service.credentials_requirement;

        update_visibility();
    }

    private void set_text(Gtk.Editable editable, string text) {
        // Setting the text moves the cursor, so don't do that if it is
        // just what the user entered
        if (editable.text != text) {
            editable.text = text;
        }
    }

    private void update_visibility() {
        if (this.service == null) {
            return;
        }

        this.host_row.visible = this.show_server;
        this.security_row.visible = this.show_server;
        this.credentials_requirement_row.visible = (
            this.service.protocol == Geary.Protocol.SMTP
        );

        bool has_login = (
            this.service.credentials_requirement ==
            Geary.Credentials.Requirement.CUSTOM
        );
        this.login_name_row.visible = has_login;

        Geary.Credentials? old = this.original.credentials;
        Geary.Credentials? current = this.service.credentials;
        bool is_needed = (
            this.show_password ||
            current == null ||
            Geary.String.is_empty(current.token) ||
            old == null ||
            old.user != current.user ||
            old.token != current.token
        );
        // Already show it while still editing the login, so that it is
        // next when pressing Tab
        bool is_new_login = (
            this.login_name_row.text.strip() != this.login_text
        );
        bool was_visible = this.password_row.visible;
        this.password_row.visible = (
            has_login && this.is_editable && (is_needed || is_new_login)
        );

        if (!is_needed && !is_new_login) {
            set_text(this.password_row, this.password_text);
        } else if (!is_needed && !was_visible) {
            // The password is for the old login
            set_text(this.password_row, "");
        }
    }

    private string get_host_text() {
        string host = this.service.host ?? "";
        // Only show the port if it not the appropriate default port
        if (host != "" &&
            this.service.port != 0 &&
            this.service.port != this.service.get_default_port()) {
            host = (":" in host) ? "[%s]".printf(host) : host;
            host = "%s:%u".printf(host, this.service.port);
        }
        return host;
    }

    private string get_login_text() {
        Geary.Credentials? credentials = this.service.credentials;
        if (credentials == null) {
            return "";
        }
        return (credentials.supported_method == OAUTH2)
            // Add a suffix for OAuth2 auth so people know they
            // shouldn't expect to be prompted for a password

            // Translators: Label used when an account's IMAP or
            // SMTP service uses OAuth2. The string replacement is
            // the service's login name.
            ? _("%s using OAuth2").printf(credentials.user ?? "")
            : credentials.user ?? "";
    }

    private void execute(Geary.ServiceInformation changed) {
        this.commands.execute.begin(
            new UpdateCommand(this.service, changed), null
        );
    }

    private void commit_host() {
        GLib.NetworkAddress? address = this.host_validator.validated_address;
        if (!this.is_editable ||
            !this.host_validator.is_valid ||
            address == null ||
            this.host_row.text.strip() == this.host_text) {
            return;
        }

        uint16 port = (uint16) address.port;
        if (port == 0) {
            port = this.service.get_default_port();
        }
        if (address.hostname == this.service.host &&
            port == this.service.port) {
            // Just a different way to write the same thing
            this.host_row.text = this.host_text;
            return;
        }
        var changed = new Geary.ServiceInformation.copy(this.service);
        changed.host = address.hostname;
        changed.port = port;
        execute(changed);
    }

    private void commit_login() {
        string login = this.login_name_row.text.strip();
        if (!this.is_editable ||
            !this.login_name_validator.is_valid ||
            login == this.login_text) {
            return;
        }

        // Don't re-use a password the user can't see with a different
        // login
        string? token = null;
        Geary.Credentials? credentials = this.service.credentials;
        if (credentials != null &&
            this.password_row.visible &&
            this.password_row.text != "") {
            token = credentials.token;
        }
        var changed = new Geary.ServiceInformation.copy(this.service);
        changed.credentials = new Geary.Credentials(PASSWORD, login, token);
        execute(changed);
    }

    private void commit_password() {
        string password = this.password_row.text;
        if (!this.is_editable ||
            !this.password_validator.is_valid ||
            password == this.password_text) {
            return;
        }

        Geary.Credentials? credentials = this.service.credentials;
        var changed = new Geary.ServiceInformation.copy(this.service);
        changed.credentials = (credentials != null)
            ? credentials.copy_with_token(password)
            : new Geary.Credentials(PASSWORD, "", password);
        execute(changed);
    }

    private void update_port(Geary.ServiceInformation changed) {
        // Update the port if we're currently using the default,
        // otherwise keep the custom port as-is.
        if (this.service.port == 0 ||
            this.service.port == this.service.get_default_port()) {
            changed.port = changed.get_default_port();
        }
    }

    private void on_security_changed() {
        Geary.TlsNegotiationMethod method = this.security_row.method;
        if (this.service.transport_security != method) {
            var changed = new Geary.ServiceInformation.copy(this.service);
            changed.transport_security = method;
            update_port(changed);
            execute(changed);
        }
    }

    private void on_requirement_changed() {
        var requirement = (Geary.Credentials.Requirement)
            this.credentials_requirement_row.selected;
        if (this.service.credentials_requirement != requirement) {
            var changed = new Geary.ServiceInformation.copy(this.service);
            changed.credentials_requirement = requirement;
            changed.credentials = (requirement == CUSTOM)
                ? new Geary.Credentials(PASSWORD, this.default_login)
                : null;
            // The default SMTP port also depends on the auth method used
            update_port(changed);
            execute(changed);
        }
    }

    private void on_service_changed() {
        update();
        changed();
    }

    [GtkCallback]
    private void on_validators_changed(Components.ValidatorGroup validators,
                                       Components.Validator validator) {
        update_visibility();
        changed();
    }

    [GtkCallback]
    private void on_validators_activated(Components.ValidatorGroup validators,
                                         Components.Validator validator) {
        commit();
        if (this.is_valid) {
            activated();
        }
    }

}
