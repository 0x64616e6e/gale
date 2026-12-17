/*
 * Copyright 2017 Software Freedom Conservancy Inc.
 * Copyright 2018 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/** GNOME Online Accounts token adapter. */
public class GoaMediator : Gale.CredentialsMediator, Object {


    private Goa.Object handle;


    public GoaMediator(Goa.Object handle) {
        this.handle = handle;
    }

    public Gale.ServiceProvider get_service_provider() {
        Gale.ServiceProvider provider = Gale.ServiceProvider.OTHER;
        switch (this.handle.get_account().provider_type) {
        case "google":
            provider = Gale.ServiceProvider.GMAIL;
            break;

        case "windows_live":
            provider = Gale.ServiceProvider.OUTLOOK;
            break;
        }
        return provider;
    }

    public string get_service_label() {
        return this.handle.get_account().provider_name;
    }

    public async void update(Gale.AccountInformation gale_account,
                             GLib.Cancellable? cancellable)
        throws GLib.Error {
        // Call this to get the exception thrown if no auth method is
        // supported.
        get_auth_method();

        update_imap_config(gale_account.incoming);
        update_smtp_config(gale_account.outgoing);
    }

    public virtual async bool load_token(Gale.AccountInformation account,
                                         Gale.ServiceInformation service,
                                         Cancellable? cancellable)
        throws GLib.Error {
        // Per GOA docs
        // <https://developer.gnome.org/goa/stable/ch01s03.html>:
        // "First the application should invoke the
        // Account.EnsureCredentials() method […] if the service
        // returns an authorization error (say, the access token
        // expired), the application should call
        // Account.EnsureCredentials() again to e.g. renew the
        // credentials."
        Goa.Account? goa_account = this.handle.get_account();
        if (account != null) {
            try {
                yield goa_account.call_ensure_credentials(cancellable, null);
            } catch (Goa.Error.NOT_AUTHORIZED err) {
                debug("GOA updating auth failed, retrying: %s", err.message);
                yield goa_account.call_ensure_credentials(cancellable, null);
            }
        }

        bool loaded = false;
        string? token = null;

        switch (get_auth_method()) {
        case OAUTH2:
            yield this.handle.get_oauth2_based().call_get_access_token(
                cancellable, out token, null
            );
            break;

        case PASSWORD:
            switch (service.protocol) {
            case Gale.Protocol.IMAP:
                yield this.handle.get_password_based().call_get_password(
                    "imap-password", cancellable, out token
                );
                break;

            case Gale.Protocol.SMTP:
                yield this.handle.get_password_based().call_get_password(
                    "smtp-password", cancellable, out token
                );
                break;

            default:
                return false;
            }
            break;
        }

        if (token != null) {
            service.credentials = service.credentials.copy_with_token(token);
            loaded = true;
        }
        return loaded;
    }

    private Gale.Credentials.Method get_auth_method() throws GLib.Error {
        if (this.handle.get_oauth2_based() != null) {
            return Gale.Credentials.Method.OAUTH2;
        }
        if (this.handle.get_password_based() != null) {
            return Gale.Credentials.Method.PASSWORD;
        }
        throw new Gale.EngineError.UNSUPPORTED(
            "GOA account supports neither password or OAuth2 auth"
        );
    }

    private void update_imap_config(Gale.ServiceInformation service)
        throws GLib.Error {
        Goa.Mail? mail = this.handle.get_mail();
        if (mail != null) {
            parse_host_name(service, mail.imap_host);

            if (mail.imap_use_ssl) {
                service.transport_security = Gale.TlsNegotiationMethod.TRANSPORT;
            } else if (mail.imap_use_tls) {
                service.transport_security = Gale.TlsNegotiationMethod.START_TLS;
            } else {
                service.transport_security = Gale.TlsNegotiationMethod.NONE;
            }

            service.credentials = new Gale.Credentials(
                get_auth_method(), mail.imap_user_name
            );

            if (service.port == 0) {
                service.port = service.get_default_port();
            }
        }
    }

    private void update_smtp_config(Gale.ServiceInformation service)
        throws GLib.Error {
        Goa.Mail? mail = this.handle.get_mail();
        if (mail != null) {
            parse_host_name(service, mail.smtp_host);

            if (mail.smtp_use_ssl) {
                service.transport_security = Gale.TlsNegotiationMethod.TRANSPORT;
            } else if (mail.smtp_use_tls) {
                service.transport_security = Gale.TlsNegotiationMethod.START_TLS;
            } else {
                service.transport_security = Gale.TlsNegotiationMethod.NONE;
            }

            if (mail.smtp_use_auth) {
                service.credentials_requirement = Gale.Credentials.Requirement.CUSTOM;
            } else {
                service.credentials_requirement = Gale.Credentials.Requirement.NONE;
            }

            if (mail.smtp_use_auth) {
                service.credentials = new Gale.Credentials(
                    get_auth_method(), mail.smtp_user_name
                );
            }

            if (service.port == 0) {
                service.port = service.get_default_port();
            }
        }
    }

    private void parse_host_name(Gale.ServiceInformation service,
                                 string host_name) {
        // Fall back to trying to use the host name as-is.
        // At least the user can see it in the settings if
        // they look.
        service.host = host_name;
        service.port = 0;

        try {
            GLib.NetworkAddress address = GLib.NetworkAddress.parse(
                host_name, service.port
            );

            service.host = address.hostname;
            service.port = (uint16) address.port;
        } catch (GLib.Error err) {
            warning(
                "GOA account \"%s\" %s hostname \"%s\": %s",
                this.handle.get_account().id,
                service.protocol.to_value(),
                host_name,
                err.message
            );
        }
    }

}
