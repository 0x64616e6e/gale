/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A minimal client for the Gmail REST API.
 *
 * Access tokens are obtained from a {@link TokenSource} (by default
 * the account's credentials mediator), cached, and refreshed when the
 * server rejects them. Tokens are never logged.
 */
/** Logs each request when GEARY_GMAIL_API_TRACE=1 is set. */
private bool GEARY_GMAIL_API_TRACE = false;

internal class Geary.GmailApi.RestClient : BaseObject, Logging.Source {

    private const string DEFAULT_BASE = "https://gmail.googleapis.com/";
    private const string API_PATH = "gmail/v1/users/me/";
    private const string UPLOAD_PATH = "upload/gmail/v1/users/me/";

    /** Maximum number of concurrent requests. */
    public const int MAX_CONCURRENT = 8;

    private const int MAX_RETRIES = 5;

    /*
     * Rate limits are mostly per minute per user, so back off for
     * long enough for the quota to recover: 2, 4, ... 64s (about 4
     * minutes in all), shared by all requests.
     */
    private const int MAX_RATE_LIMIT_RETRIES = 7;
    private const uint MAX_RATE_LIMIT_DELAY_SEC = 64;

    /** Base delay for rate limit back-off, may be changed for testing. */
    internal uint rate_limit_base_ms = 2000;


    /**
     * The base URL of the API, ending in a slash.
     *
     * This may be changed for testing.
     */
    public string base_url { get; set; default = DEFAULT_BASE; }

    /** The account this client is accessing. */
    public AccountInformation account { get; private set; }

    /** Provides access tokens for API requests. */
    public TokenSource token_source { get; set; }

    /** {@inheritDoc} */
    public override string logging_domain {
        get { return LOGGING_DOMAIN; }
    }

    /** {@inheritDoc} */
    public Logging.Source? logging_parent {
        owned get { return (Logging.Source?) this._logging_parent.get(); }
    }
    private GLib.WeakRef _logging_parent = GLib.WeakRef(null);

    /** Fired when authentication fails even after refreshing the token. */
    public signal void authentication_failed();

    private Soup.Session session;
    private string? token = null;
    private bool force_token_refresh = false;
    // Monotonic time before which no request should be sent
    private int64 paused_until = 0;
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
        this.token_source = new MediatorTokenSource(account);
        string? test_url = get_test_url();
        if (test_url != null) {
            this.base_url = test_url;
        }
        GEARY_GMAIL_API_TRACE =
            GLib.Environment.get_variable("GEARY_GMAIL_API_TRACE") == "1";
    }

    /** Returns the address of the API, to check if it is reachable. */
    internal static Endpoint new_endpoint() {
        string host = API_HOST;
        uint16 port = API_PORT;
        TlsNegotiationMethod method = TRANSPORT;
        string? test_url = get_test_url();
        if (test_url != null) {
            try {
                var uri = GLib.Uri.parse(test_url, NONE);
                host = uri.get_host();
                port = (uint16) uri.get_port();
                method = NONE;
            } catch (GLib.UriError err) {
                // Already parsed once, so can't happen
            }
        }
        return new Endpoint(
            new NetworkAddress(host, port), method, TIMEOUT_SEC
        );
    }

    /** Returns `GEARY_GMAIL_API_BASE_URL` if it is usable. */
    private static string? get_test_url() {
        string? url = GLib.Environment.get_variable("GEARY_GMAIL_API_BASE_URL");
        return (url != null && is_loopback_url(url)) ? url : null;
    }

    /**
     * Determines if a URL is for a server on this computer.
     *
     * Only such a server may replace Google's, for testing, since it
     * will be sent access tokens.
     */
    internal static bool is_loopback_url(string url) {
        try {
            var uri = GLib.Uri.parse(url, NONE);
            return (
                uri.get_scheme() == "http" &&
                uri.get_userinfo() == null &&
                uri.get_host() == "127.0.0.1" &&
                url.has_suffix("/")
            );
        } catch (GLib.UriError err) {
            return false;
        }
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
        this._logging_parent.set(parent);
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
                yield wait_while_paused(cancellable);
                if (this.token == null) {
                    bool force = this.force_token_refresh;
                    this.force_token_refresh = false;
                    this.token = yield this.token_source.get_access_token(
                        force, cancellable
                    );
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
                if (GEARY_GMAIL_API_TRACE) {
                    debug("%s %s: HTTP %u, %zu bytes",
                          method, url, status, response.get_size());
                }

                if (status >= 200 && status < 300) {
                    return parse_body(response);
                }

                string reason = error_reason(response);
                if (status == 401 && !token_refreshed) {
                    debug("%s %s: token rejected, refreshing", method, url);
                    this.token = null;
                    this.force_token_refresh = true;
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
                if (rate_limited && attempt < MAX_RATE_LIMIT_RETRIES) {
                    uint delay_ms = uint.min(
                        this.rate_limit_base_ms * (1 << attempt),
                        MAX_RATE_LIMIT_DELAY_SEC * 1000
                    );
                    string? retry_after = msg.response_headers.get_one("Retry-After");
                    if (retry_after != null) {
                        uint64 secs = 0;
                        if (uint64.try_parse(retry_after, out secs) && secs > 0) {
                            delay_ms = uint.max(
                                delay_ms,
                                (uint) uint64.min(secs, MAX_RATE_LIMIT_DELAY_SEC) * 1000
                            );
                        }
                    }
                    delay_ms += (uint) GLib.Random.int_range(0, 500);
                    // Pause every request, not just this one, so the
                    // quota can recover
                    int64 until = GLib.get_monotonic_time() +
                        ((int64) delay_ms) * 1000;
                    if (until > this.paused_until) {
                        this.paused_until = until;
                        debug("Rate limited, pausing requests for %ums", delay_ms);
                    }
                    attempt++;
                    continue;
                }
                if (status >= 500 && attempt < MAX_RETRIES) {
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
                if (status == 409) {
                    throw new ApiError.ALREADY_EXISTS(
                        "%s %s: %s", method, url, reason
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

    private async void wait_while_paused(GLib.Cancellable? cancellable)
        throws GLib.Error {
        int64 now = GLib.get_monotonic_time();
        while (now < this.paused_until) {
            yield sleep_ms(
                (uint) ((this.paused_until - now) / 1000) + 1, cancellable
            );
            now = GLib.get_monotonic_time();
        }
    }

    private async void acquire(GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (GEARY_GMAIL_API_TRACE && this.in_flight >= MAX_CONCURRENT) {
            debug("Request queued, %d in flight, %d waiting",
                  this.in_flight, this.waiting.size);
        }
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
