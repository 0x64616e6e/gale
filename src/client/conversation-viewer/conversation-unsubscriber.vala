/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Unsubscribes from the mailing list an email was sent by.
 *
 * Nothing is ever done without asking, since the sender controls who
 * is contacted, and will know that the address is being used.
 */
internal class ConversationUnsubscriber : Geary.BaseObject {


    private enum Method {
        /** Send a request, without any interaction. */
        ONE_CLICK,
        /** Send an email. */
        EMAIL,
        /** Open a web page. */
        WEB;
    }


    /** Determines if a request is being sent. */
    public bool is_busy { get; private set; default = false; }

    /** Determines if a request has been sent successfully. */
    public bool is_unsubscribed { get; private set; default = false; }

    private Geary.RFC822.ListUnsubscribe target;
    private Geary.Account account;
    private Geary.Email email;

    // In order of preference
    private Method[] methods = {};


    public ConversationUnsubscriber(Geary.RFC822.ListUnsubscribe target,
                                    Geary.Account account,
                                    Geary.Email email) {
        this.target = target;
        this.account = account;
        this.email = email;

        if (target.is_one_click) {
            this.methods += Method.ONE_CLICK;
        }
        if (target.mail_to != null &&
            account.outgoing is Geary.Smtp.ClientService) {
            this.methods += Method.EMAIL;
        }
        if (target.web_uri != null) {
            this.methods += Method.WEB;
        }
    }

    /** Asks for confirmation, then unsubscribes. */
    public async void unsubscribe(Application.MainWindow parent) {
        if (this.methods.length > 0) {
            yield run(this.methods[0], parent);
        }
    }

    private async void run(Method method, Application.MainWindow parent) {
        if (!(yield confirm(method, parent))) {
            return;
        }
        // May also be started from the notification about a failure
        if (this.is_busy || this.is_unsubscribed) {
            return;
        }

        this.is_busy = true;
        try {
            switch (method) {
            case ONE_CLICK:
                yield new ConversationUnsubscribeRequest(
                    this.target.web_uri
                ).send(null);
                // Translators: In-app notification shown after being
                // unsubscribed from a mailing list
                parent.add_toast(new Adw.Toast(_("Unsubscribed")));
                break;

            case EMAIL:
                // The controller shows a notification when it was sent
                var smtp = (Geary.Smtp.ClientService) this.account.outgoing;
                yield smtp.send_email(new_email(), null);
                break;

            case WEB:
                yield parent.application.show_uri(
                    this.target.web_uri.to_string()
                );
                // Whether this worked is only known by the user
                break;
            }
            this.is_unsubscribed = (method != WEB);
        } catch (GLib.Error err) {
            // Don't log the details since these may identify the user
            debug(
                "Could not unsubscribe: %s %d", err.domain.to_string(), err.code
            );
            show_failure(method, parent);
        }
        this.is_busy = false;
    }

    private void show_failure(Method failed, Application.MainWindow parent) {
        // Translators: In-app notification shown when unsubscribing from
        // a mailing list failed
        var toast = new Adw.Toast(_("Could not unsubscribe"));
        foreach (Method other in this.methods) {
            if (other > failed) {
                // Translators: Buttons in the notification about failing
                // to unsubscribe from a mailing list, for trying another
                // way
                toast.button_label = (other == EMAIL)
                    ? _("Send _Email…") : _("Open _Web Page…");
                toast.button_clicked.connect(() => {
                        this.run.begin(other, parent);
                    });
                break;
            }
        }
        parent.add_toast(toast);
    }

    private async bool confirm(Method method, Application.MainWindow parent) {
        // Translators: Title of the dialog for unsubscribing from a
        // mailing list
        var dialog = new Adw.AlertDialog(_("Unsubscribe?"), null);
        dialog.add_response("cancel", _("_Cancel"));
        switch (method) {
        case ONE_CLICK:
            // Translators: Dialog text for unsubscribing from a mailing
            // list. The string substitution is the name of a server.
            dialog.body = _("A request to stop sending you this mailing list will be made to %s. No web page will be opened.").printf(
                get_display_host()
            );
            dialog.add_response("unsubscribe", _("_Unsubscribe"));
            break;

        case EMAIL:
            // Translators: Dialog text for unsubscribing from a mailing
            // list. The string substitution is an email address.
            dialog.body = _("An email asking to stop sending you this mailing list will be sent to %s.").printf(
                this.target.mail_to.to_address_display("", "")
            );
            dialog.extra_child = new_email_preview();
            dialog.add_response("unsubscribe", _("_Send Email"));
            break;

        case WEB:
            // Translators: Dialog text for unsubscribing from a mailing
            // list. The string substitution is the name of a server.
            dialog.body = _("The sender’s web page for unsubscribing at %s will be opened in your browser.").printf(
                get_display_host()
            );
            dialog.add_response("unsubscribe", _("_Open Web Page"));
            break;
        }
        dialog.set_response_appearance("unsubscribe", SUGGESTED);
        dialog.default_response = "unsubscribe";
        dialog.close_response = "cancel";
        return (yield dialog.choose(parent, null)) == "unsubscribe";
    }

    private Gtk.Widget new_email_preview() {
        var list = new Gtk.ListBox();
        list.selection_mode = NONE;
        list.add_css_class("boxed-list");
        // Translators: Labels for parts of the email that will be sent
        // for unsubscribing from a mailing list
        list.append(
            new_property_row(_("From"), get_sender().to_full_display())
        );
        list.append(new_property_row(_("Subject"), get_mail_subject()));
        if (!Geary.String.is_empty_or_whitespace(this.target.mail_body)) {
            list.append(new_property_row(_("Message"), this.target.mail_body));
        }
        return list;
    }

    private Gtk.Widget new_property_row(string title, string value) {
        var row = new Adw.ActionRow();
        row.add_css_class("property");
        row.use_markup = false;
        row.activatable = false;
        row.title = title;
        row.subtitle = Geary.String.reduce_whitespace(value);
        row.subtitle_lines = 4;
        return row;
    }

    private string get_display_host() {
        // Don't use the Unicode version of international names, since
        // these can be made to look like another one
        string host = this.target.web_uri.get_host();
        return GLib.Hostname.to_ascii(host) ?? host;
    }

    private string get_mail_subject() {
        return Geary.String.is_empty_or_whitespace(this.target.mail_subject)
            // This is for the server, so must not be translated
            ? "unsubscribe" : this.target.mail_subject;
    }

    /** Returns the address that is subscribed. */
    private Geary.RFC822.MailboxAddress get_sender() {
        Geary.RFC822.MailboxAddress? sender =
            Util.Email.find_sender_for_reply(
                Util.Email.list_senders(this.account), this.email
            );
        return sender ?? Util.Email.get_default_sender(this.account);
    }

    private Geary.ComposedEmail new_email() {
        var email = new Geary.ComposedEmail(
            new GLib.DateTime.now_local(),
            new Geary.RFC822.MailboxAddresses.single(get_sender())
        ).set_to(
            new Geary.RFC822.MailboxAddresses.single(this.target.mail_to)
        ).set_subject(get_mail_subject());
        email.body_text = this.target.mail_body + "\n";
        return email;
    }

}

/**
 * A request for unsubscribing with one click, see RFC 8058.
 *
 * This doesn't use anything that could identify the user other than
 * what the URL contains already, such as cookies or credentials.
 */
internal class ConversationUnsubscribeRequest : Geary.BaseObject {


    private const uint TIMEOUT_SEC = 30;
    private const int MAX_REDIRECTS = 5;

    // Allows a local server to be used for testing. If set, all
    // requests go to this port on the loopback interface.
    private const string TEST_PORT_ENV = "GEARY_UNSUBSCRIBE_TEST_PORT";


    /**
     * Connects to a host if it isn't in the local network.
     *
     * The name may have any address, so checking only the name would
     * still allow making requests to e.g. a router. Since this is what
     * is used for connecting, the address can't change after the check
     * either.
     */
    private class PublicHost : GLib.NetworkAddress, GLib.SocketConnectable {


        public PublicHost(string hostname, uint16 port) {
            Object(hostname: hostname, port: port, scheme: "https");
        }

        public GLib.SocketAddressEnumerator enumerate() {
            return new PublicAddressEnumerator(
                new GLib.NetworkAddress(
                    this.hostname, (uint16) this.port
                ).enumerate()
            );
        }

        public GLib.SocketAddressEnumerator proxy_enumerate() {
            string host = this.hostname;
            if (":" in host) {
                host = "[%s]".printf(host);
            }
            return (GLib.SocketAddressEnumerator) GLib.Object.new(
                typeof(GLib.ProxyAddressEnumerator),
                "connectable", this,
                "default-port", (uint) this.port,
                "uri", "https://%s:%u".printf(host, this.port)
            );
        }

        public string to_string() {
            return "%s:%u".printf(this.hostname, this.port);
        }

    }

    private class PublicAddressEnumerator : GLib.SocketAddressEnumerator {


        private GLib.SocketAddressEnumerator addresses;


        public PublicAddressEnumerator(GLib.SocketAddressEnumerator addresses) {
            this.addresses = addresses;
        }

        public override GLib.SocketAddress?
            next(GLib.Cancellable? cancellable = null) throws GLib.Error {
            GLib.SocketAddress? address = this.addresses.next(cancellable);
            check(address);
            return address;
        }

        public override async GLib.SocketAddress?
            next_async(GLib.Cancellable? cancellable = null) throws GLib.Error {
            GLib.SocketAddress? address =
                yield this.addresses.next_async(cancellable);
            check(address);
            return address;
        }

        private void check(GLib.SocketAddress? address) throws GLib.Error {
            // There is no good reason for a host to have both local and
            // public addresses, so fail instead of skipping it
            var inet = address as GLib.InetSocketAddress;
            if (address != null &&
                (inet == null || !Geary.Inet.is_public_address(inet.address))) {
                throw new GLib.IOError.PERMISSION_DENIED("Not a public address");
            }
        }

    }


    /**
     * Returns where to repeat a request that has been redirected.
     *
     * Returns null if it has been handled already, i.e. the new
     * location is only a page with the result.
     */
    internal static GLib.Uri? get_redirect(GLib.Uri uri,
                                           uint status,
                                           string? location)
        throws GLib.Error {
        if (status == Soup.Status.SEE_OTHER) {
            return null;
        }
        if (location == null) {
            throw new GLib.IOError.INVALID_DATA("Missing location");
        }
        var target = GLib.Uri.parse_relative(uri, location, ENCODED);
        if (!Geary.RFC822.ListUnsubscribe.is_safe_web_uri(target)) {
            throw new GLib.IOError.PERMISSION_DENIED("Unsafe redirection");
        }
        return target;
    }


    private GLib.Uri uri;


    public ConversationUnsubscribeRequest(GLib.Uri uri) {
        this.uri = uri;
    }

    /** Sends the request, returns if the server has accepted it. */
    public async void send(GLib.Cancellable? cancellable) throws GLib.Error {
        // The session's own timeout is only for single operations, so
        // a server could still make this take forever
        var request_cancellable = new GLib.Cancellable();
        bool is_timeout = false;
        uint timeout_id = 0;
        timeout_id = GLib.Timeout.add_seconds(TIMEOUT_SEC, () => {
                is_timeout = true;
                timeout_id = 0;
                request_cancellable.cancel();
                return GLib.Source.REMOVE;
            });
        ulong cancel_id = 0;
        if (cancellable != null) {
            cancel_id = cancellable.cancelled.connect(
                () => request_cancellable.cancel()
            );
        }

        try {
            GLib.Uri? target = this.uri;
            for (int i = 0; target != null; i++) {
                if (i > MAX_REDIRECTS) {
                    throw new GLib.IOError.FAILED("Too many redirections");
                }
                target = yield send_to(target, request_cancellable);
            }
        } catch (GLib.IOError.CANCELLED err) {
            if (is_timeout) {
                throw new GLib.IOError.TIMED_OUT("Request timed out");
            }
            throw err;
        } finally {
            if (timeout_id != 0) {
                GLib.Source.remove(timeout_id);
            }
            if (cancel_id != 0) {
                cancellable.disconnect(cancel_id);
            }
        }
    }

    /** Returns where to send the request next, if it was redirected. */
    private async GLib.Uri? send_to(GLib.Uri uri,
                                    GLib.Cancellable cancellable)
        throws GLib.Error {
        if (!Geary.RFC822.ListUnsubscribe.is_safe_web_uri(uri)) {
            throw new GLib.IOError.PERMISSION_DENIED("Unsafe address");
        }

        uint16 port = (uint16) (uri.get_port() == -1 ? 443 : uri.get_port());
        GLib.SocketConnectable host = new PublicHost(uri.get_host(), port);
        string? test_port = GLib.Environment.get_variable(TEST_PORT_ENV);
        if (test_port != null) {
            host = new GLib.InetSocketAddress(
                new GLib.InetAddress.loopback(IPV4),
                (uint16) uint.parse(test_port)
            );
        }

        // Sessions don't have a cookie jar by default. Since this one
        // isn't used for anything else there are no existing
        // connections either.
        var session = (Soup.Session) GLib.Object.new(
            typeof(Soup.Session), "remote-connectable", host
        );
        session.timeout = TIMEOUT_SEC;
        session.user_agent = Application.Client.NAME;
        session.remove_feature_by_type(typeof(Soup.AuthManager));

        var message = new Soup.Message.from_uri("POST", uri);
        message.add_flags(Soup.MessageFlags.NO_REDIRECT);
        message.set_request_body_from_bytes(
            "application/x-www-form-urlencoded",
            new GLib.Bytes(Geary.RFC822.ListUnsubscribe.ONE_CLICK_BODY.data)
        );
        if (test_port != null) {
            message.accept_certificate.connect(() => true);
        }

        // Only the status is of interest
        GLib.InputStream response = yield session.send_async(
            message, GLib.Priority.DEFAULT, cancellable
        );
        uint status = message.status_code;
        string? location = message.response_headers.get_one("Location");
        try {
            yield response.close_async(GLib.Priority.DEFAULT, cancellable);
        } catch (GLib.Error err) {
            // Doesn't change anything
        }
        session.abort();

        if (status >= 200 && status < 300) {
            return null;
        }
        if (status >= 300 && status < 400) {
            return get_redirect(uri, status, location);
        }
        throw new GLib.IOError.FAILED("HTTP status %u", status);
    }

}
