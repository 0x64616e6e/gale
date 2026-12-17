/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/*
 * Google OAuth 2.0 for the Gmail API backend.
 *
 * GNOME Online Accounts' Google OAuth client cannot be used for the
 * Gmail REST API (the API is not enabled for GNOME's own Cloud
 * project), so the backend can sign in with its own "Desktop app"
 * OAuth client, using the installed-app flow: PKCE, a loopback
 * redirect to 127.0.0.1 on a random port, and the system browser.
 *
 * The client is read at runtime from
 * `$XDG_CONFIG_HOME/gale/google-oauth-client.json`, the JSON file
 * the Google Cloud console offers for download, if that exists.
 * Otherwise the client given at build time by the
 * `google_oauth_client_id` and `google_oauth_client_secret` meson
 * options is used, if any. Neither is committed to the source tree.
 * Refresh tokens are kept in the session keyring via libsecret.
 *
 * None of the tokens, nor the client secret, are ever logged.
 */

namespace Gale.GmailApi {

    /** File name of the OAuth client configuration. */
    internal const string OAUTH_CLIENT_FILE = "google-oauth-client.json";

    /** The OAuth scope required for the Gmail API. */
    internal const string GMAIL_SCOPE = "https://mail.google.com/";

    /** OAuth scopes requested when signing in. */
    internal const string OAUTH_SCOPE = "https://mail.google.com/ openid email";

    /** Errors internal to the OAuth token handling. */
    internal errordomain OAuthError {
        /** The refresh token was revoked or has expired. */
        INVALID_GRANT,

        /** The user did not grant access to Gmail. */
        INSUFFICIENT_SCOPE;
    }

    /** Returns a cryptographically random, URL-safe string. */
    internal string oauth_random_string(int n_bytes = 32) {
        uint8[] data = new uint8[n_bytes];
        bool filled = false;
        GLib.FileStream? urandom = GLib.FileStream.open("/dev/urandom", "rb");
        if (urandom != null) {
            filled = (urandom.read(data) == n_bytes);
        }
        if (!filled) {
            for (int i = 0; i < n_bytes; i++) {
                data[i] = (uint8) GLib.Random.int_range(0, 256);
            }
        }
        return base64url_encode(data);
    }

    /** Returns the PKCE S256 challenge for a code verifier. */
    internal string pkce_challenge(string verifier) {
        var checksum = new GLib.Checksum(GLib.ChecksumType.SHA256);
        checksum.update(verifier.data, verifier.length);
        uint8[] digest = new uint8[32];
        size_t len = digest.length;
        checksum.get_digest(digest, ref len);
        digest.length = (int) len;
        return base64url_encode(digest);
    }

    /**
     * Returns the `email` claim of an OpenID Connect ID token.
     *
     * The token is not verified: it was received directly from the
     * token endpoint over TLS, which is sufficient for the purpose of
     * checking which account the user signed in to.
     */
    internal string? id_token_email(string? id_token) {
        if (id_token == null) {
            return null;
        }
        string[] parts = id_token.split(".");
        if (parts.length < 2) {
            return null;
        }
        uint8[] payload = base64url_decode(parts[1]);
        var parser = new Json.Parser();
        try {
            parser.load_from_data((string) payload, payload.length);
        } catch (GLib.Error err) {
            return null;
        }
        Json.Node? root = parser.get_root();
        if (root == null || root.get_node_type() != Json.NodeType.OBJECT) {
            return null;
        }
        Json.Object obj = root.get_object();
        return obj.has_member("email") ? obj.get_string_member("email") : null;
    }

    /**
     * Interactively signs in to the account of a client.
     *
     * On success the refresh token is in the store and the client is
     * known to be able to use the API. Otherwise, nothing is left in
     * the store.
     */
    internal async void sign_in(RestClient client,
                                OAuthTokenSource source,
                                RefreshTokenStore store,
                                GLib.Cancellable? cancellable)
        throws GLib.Error {
        string key = client.account.id;
        // Account ids are re-used, so a token left behind by a removed
        // account must not be used to sign in to this one
        yield forget_sign_in(store, key, cancellable);

        client.token_source = source;
        try {
            // Signing in succeeds even if the API has been disabled for
            // the OAuth client's project, so use it once to make sure
            yield client.call("GET", "profile", null, null, cancellable);
        } catch (GLib.Error err) {
            yield forget_sign_in(store, key, null);
            throw err;
        }
    }

    private async void forget_sign_in(RefreshTokenStore store,
                                      string key,
                                      GLib.Cancellable? cancellable) {
        try {
            yield store.clear(key, cancellable);
        } catch (GLib.Error err) {
            // Signing in also works without a usable keyring, but only
            // until the app is closed
            debug("Unable to forget Gmail sign-in: %s", err.message);
        }
    }

}


/**
 * A Google OAuth client configuration ("Desktop app" client).
 */
internal class Gale.GmailApi.OAuthClient : GLib.Object {

    public const string DEFAULT_AUTH_URI =
        "https://accounts.google.com/o/oauth2/v2/auth";
    public const string DEFAULT_TOKEN_URI =
        "https://oauth2.googleapis.com/token";


    /**
     * Returns the location of the client configuration file.
     *
     * This is `$XDG_CONFIG_HOME/gale/google-oauth-client.json`. If
     * that does not exist but the same file does under `geary/`,
     * where builds from before the fork was renamed read it from,
     * that one is returned instead.
     */
    public static GLib.File default_file() {
        GLib.File config = GLib.File.new_for_path(
            GLib.Environment.get_user_config_dir()
        );
        GLib.File file = config.get_child("gale").get_child(OAUTH_CLIENT_FILE);
        if (!file.query_exists()) {
            GLib.File legacy =
                config.get_child("geary").get_child(OAUTH_CLIENT_FILE);
            if (legacy.query_exists()) {
                file = legacy;
            }
        }
        return file;
    }

    /**
     * Determines if an OAuth client is available.
     *
     * This is the case if the client configuration file exists, or
     * a client was given at build time.
     */
    public static bool is_configured() {
        return (
            default_file().query_exists() ||
            from_build_config(
                Config.GOOGLE_OAUTH_CLIENT_ID,
                Config.GOOGLE_OAUTH_CLIENT_SECRET
            ) != null
        );
    }

    /**
     * Loads the client configuration.
     *
     * The client in the configuration file at {@link default_file}
     * is used if the file exists, so that users can use their own
     * Cloud project. Otherwise the client given at build time is
     * used. Returns null if there is neither.
     */
    public static OAuthClient? load_default() throws GLib.Error {
        GLib.File file = default_file();
        uint8[] contents;
        try {
            file.load_contents(null, out contents, null);
        } catch (GLib.IOError.NOT_FOUND err) {
            return from_build_config(
                Config.GOOGLE_OAUTH_CLIENT_ID,
                Config.GOOGLE_OAUTH_CLIENT_SECRET
            );
        }
        return from_json((string) contents);
    }

    /**
     * Returns the client given by the build-time meson options.
     *
     * Returns null if no client ID was given.
     */
    internal static OAuthClient? from_build_config(string client_id,
                                                   string client_secret) {
        string id = client_id.strip();
        if (id == "") {
            return null;
        }
        string secret = client_secret.strip();
        return new OAuthClient(
            id,
            (secret != "") ? secret : null,
            DEFAULT_AUTH_URI,
            DEFAULT_TOKEN_URI
        );
    }

    /**
     * Parses a client configuration as downloaded from Google.
     *
     * Both the `installed` and `web` top-level keys are accepted.
     * Error messages never include the file's contents.
     */
    public static OAuthClient from_json(string data) throws GLib.Error {
        var parser = new Json.Parser();
        try {
            parser.load_from_data(data, -1);
        } catch (GLib.Error err) {
            throw new ApiError.PARSE_ERROR(
                "OAuth client file is not valid JSON"
            );
        }
        Json.Node? root = parser.get_root();
        if (root == null || root.get_node_type() != Json.NodeType.OBJECT) {
            throw new ApiError.PARSE_ERROR("OAuth client file is not an object");
        }
        Json.Object obj = root.get_object();
        Json.Object? client = null;
        foreach (string key in new string[] { "installed", "web" }) {
            if (obj.has_member(key) &&
                obj.get_member(key).get_node_type() == Json.NodeType.OBJECT) {
                client = obj.get_object_member(key);
                break;
            }
        }
        if (client == null) {
            // Allow a bare object, too
            client = obj;
        }
        string? client_id = get_string(client, "client_id");
        if (String.is_empty(client_id)) {
            throw new ApiError.PARSE_ERROR("OAuth client file has no client_id");
        }
        return new OAuthClient(
            client_id,
            get_string(client, "client_secret"),
            get_string(client, "auth_uri") ?? DEFAULT_AUTH_URI,
            get_string(client, "token_uri") ?? DEFAULT_TOKEN_URI
        );
    }

    private static string? get_string(Json.Object obj, string name) {
        if (!obj.has_member(name)) {
            return null;
        }
        Json.Node node = obj.get_member(name);
        return (node.get_value_type() == typeof(string))
            ? node.get_string() : null;
    }


    public string client_id { get; private set; }
    public string? client_secret { get; private set; }
    public string auth_uri { get; private set; }
    public string token_uri { get; private set; }


    public OAuthClient(string client_id,
                       string? client_secret,
                       string auth_uri,
                       string token_uri) {
        this.client_id = client_id;
        this.client_secret = client_secret;
        this.auth_uri = auth_uri;
        this.token_uri = token_uri;
    }

}


/** Persistent storage for OAuth refresh tokens. */
internal interface Gale.GmailApi.RefreshTokenStore : GLib.Object {

    public abstract async string? load(string key,
                                       GLib.Cancellable? cancellable)
        throws GLib.Error;

    public abstract async void save(string key,
                                    string token,
                                    GLib.Cancellable? cancellable)
        throws GLib.Error;

    public abstract async void clear(string key,
                                     GLib.Cancellable? cancellable)
        throws GLib.Error;

}


/** Stores refresh tokens in the session keyring. */
internal class Gale.GmailApi.SecretTokenStore :
    GLib.Object, RefreshTokenStore {

    private const string ATTR_ACCOUNT = "account";
    private const string ATTR_CLIENT = "client";

    private static Secret.Schema schema = new Secret.Schema(
        "io.github.dragosboca.Gale.GmailApi.RefreshToken",
        Secret.SchemaFlags.NONE,
        ATTR_ACCOUNT, Secret.SchemaAttributeType.STRING,
        ATTR_CLIENT, Secret.SchemaAttributeType.STRING
    );

    // Refresh tokens stored by Geary builds of the Gmail API
    // backend, before the fork was renamed to Gale. They are copied
    // to Gale's own schema on first use.
    private static Secret.Schema geary_schema = new Secret.Schema(
        "org.gnome.Geary.GmailApi.RefreshToken",
        Secret.SchemaFlags.NONE,
        ATTR_ACCOUNT, Secret.SchemaAttributeType.STRING,
        ATTR_CLIENT, Secret.SchemaAttributeType.STRING
    );

    private string client_id;


    public SecretTokenStore(string client_id) {
        this.client_id = client_id;
    }

    public async string? load(string key, GLib.Cancellable? cancellable)
        throws GLib.Error {
        string? token = yield Secret.password_lookupv(
            schema, attrs(key), cancellable
        );
        if (token == null) {
            token = yield Secret.password_lookupv(
                geary_schema, attrs(key), cancellable
            );
            if (token != null) {
                yield save(key, token, cancellable);
                yield Secret.password_clearv(
                    geary_schema, attrs(key), cancellable
                );
            }
        }
        return token;
    }

    public async void save(string key,
                           string token,
                           GLib.Cancellable? cancellable)
        throws GLib.Error {
        yield Secret.password_storev(
            schema, attrs(key), Secret.COLLECTION_DEFAULT,
            "Gale Gmail API sign-in (%s)".printf(key),
            token, cancellable
        );
    }

    public async void clear(string key, GLib.Cancellable? cancellable)
        throws GLib.Error {
        yield Secret.password_clearv(schema, attrs(key), cancellable);
    }

    private GLib.HashTable<string,string> attrs(string key) {
        var table = new GLib.HashTable<string,string>(str_hash, str_equal);
        table.insert(ATTR_ACCOUNT, key);
        table.insert(ATTR_CLIENT, this.client_id);
        return table;
    }

}


/** Stores refresh tokens in memory only, for testing. */
internal class Gale.GmailApi.MemoryTokenStore :
    GLib.Object, RefreshTokenStore {

    public Gee.Map<string,string> tokens =
        new Gee.HashMap<string,string>();

    public async string? load(string key, GLib.Cancellable? cancellable)
        throws GLib.Error {
        return this.tokens.get(key);
    }

    public async void save(string key,
                           string token,
                           GLib.Cancellable? cancellable)
        throws GLib.Error {
        this.tokens.set(key, token);
    }

    public async void clear(string key, GLib.Cancellable? cancellable)
        throws GLib.Error {
        this.tokens.unset(key);
    }

}


/** Provides OAuth2 access tokens for the Gmail API. */
internal interface Gale.GmailApi.TokenSource : GLib.Object {

    /**
     * Returns a valid access token.
     *
     * If `force_refresh` is true, any cached token has been rejected
     * by the server and a new one must be obtained. Throws {@link
     * ApiError.AUTHENTICATION_FAILED} if no token can be obtained.
     */
    public abstract async string get_access_token(bool force_refresh,
                                                  GLib.Cancellable? cancellable)
        throws GLib.Error;

}


/**
 * Obtains access tokens from the account's credentials mediator.
 *
 * This is the GNOME Online Accounts path: GOA refreshes tokens
 * itself whenever they are requested.
 */
internal class Gale.GmailApi.MediatorTokenSource :
    GLib.Object, TokenSource {

    private AccountInformation account;


    public MediatorTokenSource(AccountInformation account) {
        this.account = account;
    }

    public async string get_access_token(bool force_refresh,
                                         GLib.Cancellable? cancellable)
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
        return creds.token;
    }

}


/**
 * Obtains access tokens using Gale's own Google OAuth client.
 *
 * Access tokens are cached until shortly before they expire, then
 * refreshed using the stored refresh token. If there is no refresh
 * token, or it has been revoked or has expired, the interactive
 * sign-in is (re-)run in the system browser. Only one request for a
 * token is processed at a time.
 */
internal class Gale.GmailApi.OAuthTokenSource :
    GLib.Object, TokenSource, Logging.Source {

    /** Opens a URI in the user's web browser. */
    public delegate void UriLauncher(string uri) throws GLib.Error;

    /** Access tokens are refreshed this long before they expire. */
    private const int64 EXPIRY_MARGIN_SEC = 60;


    /** {@inheritDoc} */
    public override string logging_domain {
        get { return LOGGING_DOMAIN; }
    }

    /** {@inheritDoc} */
    public Logging.Source? logging_parent {
        owned get { return (Logging.Source?) this._logging_parent.get(); }
    }
    private GLib.WeakRef _logging_parent = GLib.WeakRef(null);

    /** The OAuth client being used. */
    public OAuthClient client { get; private set; }

    /** How long to wait for the user to complete signing in. */
    public uint sign_in_timeout_sec { get; set; default = 900; }

    /** The number of interactive sign-ins started. */
    public uint sign_in_count { get; private set; default = 0; }

    private RefreshTokenStore store;
    private string key;
    private string? login_hint;
    private Soup.Session session;
    private Nonblocking.Mutex lock = new Nonblocking.Mutex();
    private UriLauncher launcher;

    private string? access_token = null;
    private int64 expires_at = 0;


    /**
     * Constructs a new token source.
     *
     * The `key` identifies the account in the token store. If
     * `login_hint` is not null, the browser will suggest that account
     * and signing in to any other account is rejected.
     */
    public OAuthTokenSource(OAuthClient client,
                            RefreshTokenStore store,
                            string key,
                            string? login_hint) {
        this.client = client;
        this.store = store;
        this.key = key;
        this.login_hint = login_hint;
        this.session = new Soup.Session();
        this.session.timeout = TIMEOUT_SEC;
        this.session.user_agent = "Gale/" + Config.VERSION;
        this.launcher = (uri) => {
            launch_browser(uri, this.login_hint);
        };
    }

    /**
     * Opens the sign-in page in the user's browser.
     *
     * If the `GALE_OAUTH_BROWSER` environment variable is set, it is
     * parsed as a shell-style command line and run with the URL as
     * its final argument (for example to use a specific browser
     * profile). The account's address, if known, is passed to it in
     * the `GALE_OAUTH_LOGIN_HINT` environment variable, so it can
     * pick e.g. the browser profile signed in to that account.
     * Otherwise the default browser is used.
     */
    public static void launch_browser(string uri, string? login_hint = null)
        throws GLib.Error {
        string? command = GLib.Environment.get_variable("GALE_OAUTH_BROWSER");
        if (!String.is_empty_or_whitespace(command)) {
            string[] argv;
            GLib.Shell.parse_argv(command, out argv);
            argv += uri;
            string[] envp = GLib.Environ.get();
            envp = GLib.Environ.set_variable(
                envp, "GALE_OAUTH_LOGIN_HINT", login_hint ?? "", true
            );
            GLib.Process.spawn_async(
                null, argv, envp, GLib.SpawnFlags.SEARCH_PATH, null, null
            );
        } else {
            GLib.AppInfo.launch_default_for_uri(uri, null);
        }
    }

    /** Sets the function used to open the sign-in page. */
    public void set_launcher(owned UriLauncher launcher) {
        this.launcher = (owned) launcher;
    }

    /** {@inheritDoc} */
    public async string get_access_token(bool force_refresh,
                                         GLib.Cancellable? cancellable)
        throws GLib.Error {
        int token = yield this.lock.claim_async(cancellable);
        try {
            if (!force_refresh &&
                this.access_token != null &&
                GLib.get_monotonic_time() < this.expires_at) {
                return this.access_token;
            }
            this.access_token = null;

            string? refresh_token = null;
            try {
                refresh_token = yield this.store.load(this.key, cancellable);
            } catch (GLib.IOError.CANCELLED err) {
                throw err;
            } catch (GLib.Error err) {
                warning("Unable to read Gmail refresh token from keyring: %s",
                        err.message);
            }

            if (refresh_token != null) {
                try {
                    yield refresh(refresh_token, cancellable);
                    return this.access_token;
                } catch (OAuthError.INVALID_GRANT err) {
                    debug("Refresh token rejected, signing in again");
                    yield clear_refresh_token(cancellable);
                } catch (OAuthError.INSUFFICIENT_SCOPE err) {
                    debug("Refresh token lacks Gmail access, signing in again");
                    yield clear_refresh_token(cancellable);
                }
            }

            yield sign_in(cancellable);
            return this.access_token;
        } finally {
            try {
                this.lock.release(ref token);
            } catch (GLib.Error err) {
                warning("Error releasing token lock: %s", err.message);
            }
        }
    }

    /** {@inheritDoc} */
    public Logging.State to_logging_state() {
        return new Logging.State(
            this, "has_token: %s", (this.access_token != null).to_string()
        );
    }

    /** Sets the source's logging parent. */
    internal void set_logging_parent(Logging.Source parent) {
        this._logging_parent.set(parent);
    }

    private async void refresh(string refresh_token,
                               GLib.Cancellable? cancellable)
        throws GLib.Error {
        Json.Object response = yield request_token(
            {
                "grant_type", "refresh_token",
                "refresh_token", refresh_token
            },
            cancellable
        );
        yield update_tokens(response, cancellable);
        debug("Access token refreshed");
    }

    private async void sign_in(GLib.Cancellable? cancellable)
        throws GLib.Error {
        string verifier = oauth_random_string(48);
        string state = oauth_random_string(16);

        var server = new Soup.Server("server-header", "Gale");
        server.listen_local(0, Soup.ServerListenOptions.IPV4_ONLY);
        string redirect_uri = "http://127.0.0.1:%d/".printf(
            server.get_uris().data.get_port()
        );

        bool finished = false;
        bool timed_out = false;
        string? code = null;
        string? denied = null;

        server.add_handler(null, (srv, msg, path, query) => {
                string? got_state = (query != null) ? query.lookup("state") : null;
                if (finished || path != "/" || got_state == null) {
                    msg.set_status(Soup.Status.NOT_FOUND, null);
                    return;
                }
                if (got_state != state) {
                    msg.set_status(Soup.Status.BAD_REQUEST, null);
                    respond(msg, "Sign-in failed: invalid request.");
                    return;
                }
                code = query.lookup("code");
                denied = query.lookup("error");
                if (code == null && denied == null) {
                    msg.set_status(Soup.Status.BAD_REQUEST, null);
                    respond(msg, "Sign-in failed: invalid request.");
                    return;
                }
                finished = true;
                msg.set_status(Soup.Status.OK, null);
                respond(
                    msg,
                    (code != null)
                    ? "Signed in. You can close this window and return to Gale."
                    : "Sign-in was cancelled. You can close this window."
                );
                GLib.Idle.add(sign_in.callback);
            });

        uint timeout_id = 0;
        timeout_id = GLib.Timeout.add_seconds(
            this.sign_in_timeout_sec,
            () => {
                timeout_id = 0;
                if (!finished) {
                    finished = true;
                    timed_out = true;
                    sign_in.callback();
                }
                return GLib.Source.REMOVE;
            }
        );
        ulong cancel_id = 0;
        if (cancellable != null) {
            cancel_id = cancellable.connect(() => {
                    GLib.Idle.add(() => {
                            if (!finished) {
                                finished = true;
                                sign_in.callback();
                            }
                            return GLib.Source.REMOVE;
                        });
                });
        }

        try {
            string[] params = {
                "client_id", this.client.client_id,
                "redirect_uri", redirect_uri,
                "response_type", "code",
                "scope", OAUTH_SCOPE,
                "code_challenge", pkce_challenge(verifier),
                "code_challenge_method", "S256",
                "state", state,
                "access_type", "offline",
                "prompt", "consent"
            };
            if (this.login_hint != null) {
                params += "login_hint";
                params += this.login_hint;
            }
            string url = this.client.auth_uri + RestClient.build_query(params);

            this.sign_in_count++;
            debug("Opening the system browser for Google sign-in");
            try {
                this.launcher(url);
            } catch (GLib.Error err) {
                throw new ApiError.AUTHENTICATION_FAILED(
                    "Unable to open a web browser to sign in: %s", err.message
                );
            }

            if (!finished) {
                yield;
            }

            if (cancellable != null && cancellable.is_cancelled()) {
                throw new GLib.IOError.CANCELLED("Sign-in cancelled");
            }
            if (timed_out) {
                throw new ApiError.AUTHENTICATION_FAILED(
                    "Google sign-in was not completed in time"
                );
            }
            if (code == null) {
                throw new ApiError.AUTHENTICATION_FAILED(
                    "Google sign-in was refused: %s", denied ?? "unknown"
                );
            }

            Json.Object response;
            try {
                response = yield request_token(
                    {
                        "grant_type", "authorization_code",
                        "code", code,
                        "redirect_uri", redirect_uri,
                        "code_verifier", verifier
                    },
                    cancellable
                );
            } catch (OAuthError.INVALID_GRANT err) {
                throw new ApiError.AUTHENTICATION_FAILED(
                    "Google rejected the sign-in code"
                );
            }

            if (this.login_hint != null) {
                string? email = id_token_email(
                    get_string(response, "id_token")
                );
                if (email != null &&
                    email.casefold() != this.login_hint.casefold()) {
                    throw new ApiError.AUTHENTICATION_FAILED(
                        "Signed in to a different Google account than this Gale account"
                    );
                }
            }

            try {
                yield update_tokens(response, cancellable);
            } catch (OAuthError.INSUFFICIENT_SCOPE err) {
                throw new ApiError.AUTHENTICATION_FAILED(
                    "Access to Gmail was not granted when signing in to Google (the Gmail permission must be selected)"
                );
            }
            debug("Signed in to Google");
        } finally {
            if (timeout_id != 0) {
                GLib.Source.remove(timeout_id);
            }
            if (cancel_id != 0) {
                cancellable.disconnect(cancel_id);
            }
            server.disconnect();
        }
    }

    private async void update_tokens(Json.Object response,
                                     GLib.Cancellable? cancellable)
        throws GLib.Error {
        // Google's consent screen lets users deselect scopes, so
        // check Gmail access was actually granted
        string? scope = get_string(response, "scope");
        if (scope != null && !(GMAIL_SCOPE in scope.split(" "))) {
            throw new OAuthError.INSUFFICIENT_SCOPE("Gmail scope not granted");
        }
        string? access = get_string(response, "access_token");
        if (String.is_empty(access)) {
            throw new ApiError.AUTHENTICATION_FAILED(
                "Token response has no access token"
            );
        }
        int64 expires_in = 3600;
        if (response.has_member("expires_in")) {
            expires_in = response.get_int_member("expires_in");
        }
        this.access_token = access;
        this.expires_at = GLib.get_monotonic_time() +
            (expires_in - EXPIRY_MARGIN_SEC) * GLib.TimeSpan.SECOND;

        string? refresh = get_string(response, "refresh_token");
        if (!String.is_empty(refresh)) {
            try {
                yield this.store.save(this.key, refresh, cancellable);
            } catch (GLib.IOError.CANCELLED err) {
                throw err;
            } catch (GLib.Error err) {
                // Still usable for this session
                warning("Unable to save Gmail refresh token to keyring: %s",
                        err.message);
            }
        }
    }

    private async void clear_refresh_token(GLib.Cancellable? cancellable)
        throws GLib.Error {
        try {
            yield this.store.clear(this.key, cancellable);
        } catch (GLib.IOError.CANCELLED err) {
            throw err;
        } catch (GLib.Error err) {
            warning("Unable to remove Gmail refresh token from keyring: %s",
                    err.message);
        }
    }

    private async Json.Object request_token(string[] form,
                                            GLib.Cancellable? cancellable)
        throws GLib.Error {
        string[] fields = form;
        fields += "client_id";
        fields += this.client.client_id;
        if (this.client.client_secret != null) {
            fields += "client_secret";
            fields += this.client.client_secret;
        }
        string body = RestClient.build_query(fields).substring(1);

        var msg = new Soup.Message("POST", this.client.token_uri);
        msg.request_headers.replace("Accept", "application/json");
        msg.set_request_body_from_bytes(
            "application/x-www-form-urlencoded",
            new GLib.Bytes(body.data)
        );
        GLib.Bytes response = yield this.session.send_and_read_async(
            msg, GLib.Priority.DEFAULT, cancellable
        );
        uint status = msg.status_code;

        Json.Object? obj = null;
        var parser = new Json.Parser();
        try {
            parser.load_from_data(
                (string) response.get_data(), (ssize_t) response.get_size()
            );
            Json.Node? root = parser.get_root();
            if (root != null && root.get_node_type() == Json.NodeType.OBJECT) {
                obj = root.get_object();
            }
        } catch (GLib.Error err) {
            // Handled below
        }

        if (status >= 200 && status < 300) {
            if (obj == null) {
                throw new ApiError.PARSE_ERROR("Invalid token response");
            }
            return obj;
        }

        string error_code = (obj != null) ? (get_string(obj, "error") ?? "") : "";
        if (error_code == "invalid_grant") {
            throw new OAuthError.INVALID_GRANT("Grant rejected");
        }
        if (status < 100) {
            throw new GLib.IOError.FAILED(
                "Token request: transport error %u", status
            );
        }
        if (status >= 500) {
            throw new ApiError.SERVER_ERROR(
                "Token request: HTTP %u", status
            );
        }
        throw new ApiError.AUTHENTICATION_FAILED(
            "Token request failed: HTTP %u %s", status, error_code
        );
    }

    private static void respond(Soup.ServerMessage msg, string text) {
        string html = (
            "<!DOCTYPE html><html><head><meta charset=\"utf-8\">" +
            "<title>Gale</title></head><body style=\"font-family: sans-serif\">" +
            "<p>%s</p></body></html>"
        ).printf(GLib.Markup.escape_text(text));
        msg.set_response("text/html", Soup.MemoryUse.COPY, html.data);
    }

    private static string? get_string(Json.Object obj, string name) {
        if (!obj.has_member(name)) {
            return null;
        }
        Json.Node node = obj.get_member(name);
        return (node.get_value_type() == typeof(string))
            ? node.get_string() : null;
    }

}
