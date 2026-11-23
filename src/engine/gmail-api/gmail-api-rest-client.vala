/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A minimal client for the Gmail REST API.
 *
 * Access tokens are obtained from the account's credentials mediator
 * (GNOME Online Accounts for Google accounts), cached, and refreshed
 * when the server rejects them. Tokens are never logged.
 */
internal class Geary.GmailApi.RestClient : BaseObject, Logging.Source {

    private const string DEFAULT_BASE = "https://gmail.googleapis.com/";
    private const string API_PATH = "gmail/v1/users/me/";
    private const string UPLOAD_PATH = "upload/gmail/v1/users/me/";

    /** Maximum number of concurrent requests. */
    public const int MAX_CONCURRENT = 8;

    private const int MAX_RETRIES = 5;


    /**
     * The base URL of the API, ending in a slash.
     *
     * This may be changed for testing.
     */
    public string base_url { get; set; default = DEFAULT_BASE; }

    /** The account this client is accessing. */
    public AccountInformation account { get; private set; }

    /** {@inheritDoc} */
    public override string logging_domain {
        get { return LOGGING_DOMAIN; }
    }

    /** {@inheritDoc} */
    public Logging.Source? logging_parent { get { return _logging_parent; } }
    private weak Logging.Source? _logging_parent = null;

    /** Fired when authentication fails even after refreshing the token. */
    public signal void authentication_failed();

    private Soup.Session session;
    private string? token = null;
    private int in_flight = 0;
    private Gee.Queue<SourceFuncWrapper> waiting =
        new Gee.LinkedList<SourceFuncWrapper>();

    private class SourceFuncWrapper {
        public SourceFunc callback;
        public SourceFuncWrapper(owned SourceFunc callback) {
            this.callback = (owned) callback;
        }
    }


    public RestClient(AccountInformation account) {
        this.account = account;
        this.session = new Soup.Session();
        this.session.timeout = TIMEOUT_SEC;
        this.session.user_agent = "Geary/" + Config.VERSION;
    }

    /** Discards any cached access token. */
    public void reset_token() {
        this.token = null;
    }

    /**
     * Makes an API request and returns the parsed JSON response.
     *
     * The `query` array contains alternating parameter names and
     * values, so parameters may be repeated. Returns null if the
     * response has no body.
     */
    public async Json.Node? call(string method,
                                 string path,
                                 string[]? query,
                                 Json.Node? body,
                                 GLib.Cancellable? cancellable)
        throws GLib.Error {
        GLib.Bytes? data = null;
        if (body != null) {
            data = new GLib.Bytes(Json.to_string(body, false).data);
        }
        return yield send_request(
            method, this.base_url + API_PATH + path, query,
            data, data != null ? "application/json" : null,
            cancellable
        );
    }

    /**
     * Uploads an RFC 822 message using a media upload request.
     *
     * Used for `messages.send` and `drafts.create`, which accept the
     * message as-is up to 35MB.
     */
    public async Json.Node? upload_message(string method,
                                           string path,
                                           Memory.Buffer rfc822,
                                           GLib.Cancellable? cancellable)
        throws GLib.Error {
        return yield send_request(
            method, this.base_url + UPLOAD_PATH + path, { "uploadType", "media" },
            rfc822.get_bytes(), "message/rfc822",
            cancellable
        );
    }

    /** {@inheritDoc} */
    public Logging.State to_logging_state() {
        return new Logging.State(this, "in_flight: %d", this.in_flight);
    }

    /** Sets the client's logging parent. */
    internal void set_logging_parent(Logging.Source parent) {
        this._logging_parent = parent;
    }

    private async Json.Node? send_request(string method,
                                          string url,
                                          string[]? query,
                                          GLib.Bytes? body,
                                          string? content_type,
                                          GLib.Cancellable? cancellable)
        throws GLib.Error {
        string full_url = url + build_query(query);
        yield acquire(cancellable);
        try {
            bool token_refreshed = false;
            int attempt = 0;
            while (true) {
                if (this.token == null) {
                    yield load_token(cancellable);
                }
                var msg = new Soup.Message(method, full_url);
                msg.request_headers.replace(
                    "Authorization", "Bearer " + this.token
                );
                msg.request_headers.replace("Accept", "application/json");
                if (body != null) {
                    msg.set_request_body_from_bytes(content_type, body);
                }

                GLib.Bytes response = yield this.session.send_and_read_async(
                    msg, GLib.Priority.DEFAULT, cancellable
                );
                uint status = msg.status_code;

                if (status >= 200 && status < 300) {
                    return parse_body(response);
                }

                string reason = error_reason(response);
                if (status == 401 && !token_refreshed) {
                    debug("%s %s: token rejected, refreshing", method, url);
                    this.token = null;
                    token_refreshed = true;
                    continue;
                }
                if (status == 401) {
                    authentication_failed();
                    throw new ApiError.AUTHENTICATION_FAILED(
                        "Gmail API rejected credentials: %s", reason
                    );
                }
                if (status == 404) {
                    throw new ApiError.NOT_FOUND("%s %s: %s", method, url, reason);
                }

                bool rate_limited = (
                    status == 429 ||
                    (status == 403 && ("ateLimitExceeded" in reason))
                );
                if ((rate_limited || status >= 500) &&
                    attempt < MAX_RETRIES) {
                    uint delay_ms = (uint) (500 * (1 << attempt)) +
                        (uint) GLib.Random.int_range(0, 250);
                    debug("%s %s: HTTP %u, retrying in %ums",
                          method, url, status, delay_ms);
                    attempt++;
                    yield sleep_ms(delay_ms, cancellable);
                    continue;
                }
                if (rate_limited) {
                    throw new ApiError.RATE_LIMITED("%s %s: %s", method, url, reason);
                }
                if (status == 403) {
                    // Most commonly: API disabled for the domain, or
                    // insufficient scope
                    throw new ApiError.AUTHENTICATION_FAILED(
                        "Gmail API access denied: %s", reason
                    );
                }
                if (status >= 400 && status < 500) {
                    throw new ApiError.BAD_REQUEST(
                        "%s %s: HTTP %u: %s", method, url, status, reason
                    );
                }
                if (status < 100) {
                    // libsoup transport-level failure
                    throw new GLib.IOError.FAILED(
                        "%s %s: transport error %u", method, url, status
                    );
                }
                throw new ApiError.SERVER_ERROR(
                    "%s %s: HTTP %u: %s", method, url, status, reason
                );
            }
        } finally {
            release();
        }
    }

    private async void load_token(GLib.Cancellable? cancellable)
        throws GLib.Error {
        bool loaded = false;
        try {
            loaded = yield this.account.load_incoming_credentials(cancellable);
        } catch (GLib.IOError.CANCELLED err) {
            throw err;
        } catch (GLib.Error err) {
            throw new ApiError.AUTHENTICATION_FAILED(
                "Unable to obtain access token: %s", err.message
            );
        }
        Credentials? creds = this.account.incoming.credentials;
        if (!loaded || creds == null || creds.token == null) {
            throw new ApiError.AUTHENTICATION_FAILED("No access token available");
        }
        if (creds.supported_method != OAUTH2) {
            throw new ApiError.AUTHENTICATION_FAILED(
                "The Gmail API requires OAuth2 credentials"
            );
        }
        this.token = creds.token;
    }

    private async void acquire(GLib.Cancellable? cancellable)
        throws GLib.Error {
        while (this.in_flight >= MAX_CONCURRENT) {
            var wrapper = new SourceFuncWrapper(acquire.callback);
            this.waiting.offer(wrapper);
            yield;
            if (cancellable != null && cancellable.is_cancelled()) {
                throw new GLib.IOError.CANCELLED("Request cancelled");
            }
        }
        this.in_flight++;
    }

    private void release() {
        this.in_flight--;
        SourceFuncWrapper? next = this.waiting.poll();
        if (next != null) {
            GLib.Idle.add((owned) next.callback);
        }
    }

    private static async void sleep_ms(uint ms, GLib.Cancellable? cancellable)
        throws GLib.Error {
        uint id = GLib.Timeout.add(ms, sleep_ms.callback);
        ulong handler = 0;
        if (cancellable != null) {
            handler = cancellable.connect(() => {
                    GLib.Source.remove(id);
                    GLib.Idle.add(sleep_ms.callback);
                });
        }
        yield;
        if (cancellable != null) {
            cancellable.disconnect(handler);
            cancellable.set_error_if_cancelled();
        }
    }

    internal static string build_query(string[]? query) {
        if (query == null || query.length == 0) {
            return "";
        }
        var builder = new GLib.StringBuilder("?");
        for (int i = 0; i + 1 < query.length; i += 2) {
            if (i > 0) {
                builder.append_c('&');
            }
            builder.append(GLib.Uri.escape_string(query[i], null, false));
            builder.append_c('=');
            builder.append(GLib.Uri.escape_string(query[i + 1], null, false));
        }
        return builder.str;
    }

    private static Json.Node? parse_body(GLib.Bytes response)
        throws GLib.Error {
        if (response.get_size() == 0) {
            return null;
        }
        var parser = new Json.Parser();
        try {
            parser.load_from_data(
                (string) response.get_data(), (ssize_t) response.get_size()
            );
        } catch (GLib.Error err) {
            throw new ApiError.PARSE_ERROR(
                "Invalid JSON response: %s", err.message
            );
        }
        Json.Node? root = parser.get_root();
        return root != null ? root.copy() : null;
    }

    private static string error_reason(GLib.Bytes response) {
        string reason = "unknown error";
        try {
            Json.Node? root = parse_body(response);
            if (root != null && root.get_node_type() == Json.NodeType.OBJECT) {
                Json.Object obj = root.get_object();
                if (obj.has_member("error")) {
                    Json.Node err = obj.get_member("error");
                    if (err.get_node_type() == Json.NodeType.OBJECT) {
                        Json.Object err_obj = err.get_object();
                        if (err_obj.has_member("message")) {
                            reason = err_obj.get_string_member("message");
                        }
                        if (err_obj.has_member("errors")) {
                            var errors = err_obj.get_array_member("errors");
                            if (errors.get_length() > 0) {
                                var first = errors.get_object_element(0);
                                if (first.has_member("reason")) {
                                    reason += " (%s)".printf(
                                        first.get_string_member("reason")
                                    );
                                }
                            }
                        }
                    } else if (err.get_value_type() == typeof(string)) {
                        reason = err.get_string();
                    }
                }
            }
        } catch (GLib.Error err) {
            // Not JSON, just use the default
        }
        return reason;
    }

}
