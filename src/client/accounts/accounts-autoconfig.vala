/*
 * Copyright 2022 Cédric Bellegarde <cedric.bellegarde@adishatz.org>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * Thunderbird autoconfig XML values
 */
internal class Accounts.AutoConfigValues {
    // emailProvider.id
    public string id { get; set; default = ""; }

    // incomingServer[type="imap"].hostname
    public string imap_server { get; set; default = ""; }
    // incomingServer[type="imap"].port
    public string imap_port { get; set; default = ""; }
    // incomingServer[type="imap"].socketType
    public Geary.TlsNegotiationMethod imap_tls_method {
        get; set; default = Geary.TlsNegotiationMethod.TRANSPORT;
    }

    // outgoingServer[type="smtp"].hostname
    public string smtp_server{ get; set; default = ""; }
    // outgoingServer[type="smtp"].port
    public string smtp_port { get; set; default = ""; }
    // outgoingServer[type="smtp"].socketType
    public Geary.TlsNegotiationMethod smtp_tls_method {
        get; set; default = Geary.TlsNegotiationMethod.TRANSPORT;
    }

    /** The built-in service provider the configuration is for. */
    public Geary.ServiceProvider provider {
        get {
            switch (this.id) {
            case "googlemail.com":
                return GMAIL;
            case "hotmail.com":
                return OUTLOOK;
            default:
                return OTHER;
            }
        }
    }


    /** Updates a service with the values for its protocol. */
    public void apply_to(Geary.ServiceInformation service) {
        switch (service.protocol) {
        case IMAP:
            service.host = this.imap_server;
            service.transport_security = this.imap_tls_method;
            service.port = (uint16) uint.parse(this.imap_port);
            break;
        case SMTP:
            service.host = this.smtp_server;
            service.transport_security = this.smtp_tls_method;
            service.port = (uint16) uint.parse(this.smtp_port);
            break;
        }
        if (service.port == 0) {
            service.port = service.get_default_port();
        }
    }

}

internal errordomain Accounts.AutoConfigError {
    ERROR
}

/**
 * An account autoconfiguration helper
 */
internal class Accounts.AutoConfig {

    private static string AUTOCONFIG_BASE_URI = "https://autoconfig.thunderbird.net/v1.1/";
    private static string AUTOCONFIG_PATH = "/mail/config-v1.1.xml";

    // Many domains have no autoconfig server, so don't keep people
    // waiting if it can't be determined quickly
    private const uint TIMEOUT_SEC = 10;

    private GLib.Cancellable cancellable;

    internal AutoConfig(GLib.Cancellable auto_config_cancellable) {
        cancellable = auto_config_cancellable;
    }

    public async AutoConfigValues get_config(string hostname)
            throws AutoConfigError {
        AutoConfigValues auto_config_values;

        // Allows a local server to be used for testing
        string? test_uri = GLib.Environment.get_variable(
            "GEARY_AUTOCONFIG_BASE_URI"
        );
        if (test_uri != null) {
            return yield get_config_for_uri(test_uri + hostname);
        }

        // First try to get config from mail domain, then from thunderbird
        try {
            auto_config_values = yield get_config_for_uri(
                "https://autoconfig." + hostname + AUTOCONFIG_PATH
            );
        } catch (AutoConfigError err) {
            auto_config_values = yield get_config_for_uri(
                AUTOCONFIG_BASE_URI + hostname
            );
        }
        return auto_config_values;
    }

    private async AutoConfigValues get_config_for_uri(string uri)
            throws AutoConfigError {
        GLib.InputStream stream;
        var session = new Soup.Session();
        session.timeout = TIMEOUT_SEC;
        var msg = new Soup.Message("GET", uri);

        try {
            stream = yield session.send_async(
                msg, Priority.DEFAULT, this.cancellable
            );
        } catch (GLib.Error err) {
            throw new AutoConfigError.ERROR(err.message);
        }

        try {
            if (msg.status_code != Soup.Status.OK) {
                throw new AutoConfigError.ERROR(
                    "HTTP status %u".printf(msg.status_code)
                );
            }
            var stdout_stream = new MemoryOutputStream.resizable();
            yield stdout_stream.splice_async(
                stream, 0, Priority.DEFAULT, this.cancellable
            );
            // "\0".data is empty, so write the terminating NUL explicitly
            uint8[] nul = { 0 };
            stdout_stream.write(nul);
            stdout_stream.close();
            unowned var xml_data = (string) stdout_stream.get_data();
            if (xml_data == null || xml_data == "") {
                throw new AutoConfigError.ERROR("Empty response");
            }
            return get_config_for_xml(xml_data);
        } catch (GLib.Error err) {
            throw new AutoConfigError.ERROR(err.message);
        } finally {
            try {
                yield stream.close_async();
            } catch (GLib.Error err) {
                // Oh well
            }
        }
    }

    /** Parses a configuration file. */
    internal AutoConfigValues get_config_for_xml(string xml_data)
            throws AutoConfigError {
        // Anything may be received here, e.g. the domain's web site, so
        // don't print errors
        Xml.Doc* doc = Xml.Parser.read_memory(
            xml_data,
            xml_data.length,
            null,
            null,
            Xml.ParserOption.NOERROR | Xml.ParserOption.NOWARNING |
            Xml.ParserOption.NONET
        );
        if (doc == null) {
            throw new AutoConfigError.ERROR("Invalid XML");
        }

        try {
            return get_config_for_doc(doc);
        } finally {
            delete doc;
        }
    }

    private AutoConfigValues get_config_for_doc(Xml.Doc* doc)
            throws AutoConfigError {
        Xml.Node* root = doc->get_root_element();
        Xml.Node* email_provider = (root != null)
            ? get_node(root, "emailProvider") : null;
        if (email_provider == null) {
            throw new AutoConfigError.ERROR("Not an autoconfig file");
        }

        // Servers are listed in order of preference, but there may also
        // be some for other protocols
        Xml.Node* incoming_server = get_node(
            email_provider, "incomingServer", "imap"
        );
        Xml.Node* outgoing_server = get_node(
            email_provider, "outgoingServer", "smtp"
        );
        if (incoming_server == null || outgoing_server == null) {
            throw new AutoConfigError.ERROR("No IMAP and SMTP servers");
        }

        var auto_config_values = new AutoConfigValues();

        auto_config_values.id = email_provider->get_prop("id") ?? "";

        auto_config_values.imap_server = get_node_value(incoming_server, "hostname");
        auto_config_values.imap_port = get_node_value(incoming_server, "port");
        auto_config_values.imap_tls_method = get_tls_method(
            get_node_value(incoming_server, "socketType")
        );

        auto_config_values.smtp_server = get_node_value(outgoing_server, "hostname");
        auto_config_values.smtp_port = get_node_value(outgoing_server, "port");
        auto_config_values.smtp_tls_method = get_tls_method(
            get_node_value(outgoing_server, "socketType")
        );

        return auto_config_values;
    }

    private Xml.Node* get_node(Xml.Node* root,
                               string name,
                               string? type = null) {
        for (Xml.Node* entry = root->children; entry != null; entry = entry->next) {
            if (entry->type == Xml.ElementType.ELEMENT_NODE &&
                entry->name == name &&
                (type == null || entry->get_prop("type") == type)) {
                return entry;
            }
        }
        return null;
    }

    private string get_node_value(Xml.Node* root, string name) {
        Xml.Node* node = get_node(root, name);
        return (node != null) ? node->get_content().strip() : "";
    }

    private Geary.TlsNegotiationMethod get_tls_method(string method) {
        switch (method) {
        case "SSL":
            return Geary.TlsNegotiationMethod.TRANSPORT;
        case "STARTTLS":
            return Geary.TlsNegotiationMethod.START_TLS;
        default:
            return Geary.TlsNegotiationMethod.NONE;
        }
    }
}
