/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A fake Google OAuth token endpoint, plus a Gmail profile endpoint
 * that accepts only the most recently issued access token.
 */
private class Gale.GmailApi.FakeGoogle : GLib.Object {

    public const string CODE = "fake-auth-code";

    public int port { get; private set; }
    public Soup.Server server;

    public string email = "test@example.com";
    public int64 expires_in = 3600;
    public bool issue_refresh_token = true;
    public string granted_scope = "https://mail.google.com/ openid https://www.googleapis.com/auth/userinfo.email";
    public Gee.Map<string,string> refresh_scopes = new Gee.HashMap<string,string>();

    public int code_exchanges = 0;
    public int rate_limit_responses = 0;
    public int profile_requests = 0;
    public int refreshes = 0;
    public Gee.Set<string> valid_refresh_tokens = new Gee.HashSet<string>();
    public string? current_access_token = null;

    /** The code challenge from the last sign-in request. */
    public string? challenge = null;
    public string? redirect_uri = null;
    public string? last_client_secret = null;

    private int next_token = 1;


    public FakeGoogle() throws GLib.Error {
        this.server = new Soup.Server("server-header", "fake-google");
        this.server.add_handler(null, handle);
        this.server.listen_local(0, Soup.ServerListenOptions.IPV4_ONLY);
        this.port = this.server.get_uris().data.get_port();
    }

    public void stop() {
        this.server.disconnect();
    }

    public string base_url {
        owned get { return "http://127.0.0.1:%d/".printf(this.port); }
    }

    public OAuthClient new_client() {
        return new OAuthClient(
            "client-id.apps.googleusercontent.com",
            "client-secret",
            this.base_url + "auth",
            this.base_url + "token"
        );
    }

    public static string make_id_token(string email) {
        string header = base64url_encode("""{"alg":"none"}""".data);
        string payload = base64url_encode(
            """{"email":"%s","email_verified":true}""".printf(email).data
        );
        return header + "." + payload + ".sig";
    }

    private void handle(Soup.Server server,
                        Soup.ServerMessage msg,
                        string path,
                        GLib.HashTable<string,string>? query) {
        if (path == "/token" && msg.get_method() == "POST") {
            var body = msg.get_request_body().flatten();
            var form = Soup.Form.decode(
                (string) body.get_data()[0:body.get_size()]
            );
            handle_token(msg, form);
        } else if (path == "/gmail/v1/users/me/profile") {
            this.profile_requests++;
            if (this.rate_limit_responses > 0) {
                this.rate_limit_responses--;
                respond(msg, 403, """{"error": {"message": "Quota exceeded for quota metric 'Total Query Cost'", "errors": [{"reason": "rateLimitExceeded"}]}}""");
                return;
            }
            string? auth = msg.get_request_headers().get_one("Authorization");
            if (this.current_access_token == null ||
                auth != "Bearer " + this.current_access_token) {
                respond(msg, 401, """{"error": {"message": "bad token"}}""");
            } else {
                respond(msg, 200, """{"emailAddress": "%s", "historyId": "1"}""".printf(this.email));
            }
        } else {
            respond(msg, 404, "{}");
        }
    }

    private void handle_token(Soup.ServerMessage msg,
                              GLib.HashTable<weak string,weak string> form) {
        this.last_client_secret = form.lookup("client_secret");
        if (form.lookup("client_id") != "client-id.apps.googleusercontent.com") {
            respond(msg, 401, """{"error": "invalid_client"}""");
            return;
        }
        string? grant = form.lookup("grant_type");
        if (grant == "authorization_code") {
            this.code_exchanges++;
            string? verifier = form.lookup("code_verifier");
            if (form.lookup("code") != CODE ||
                verifier == null ||
                pkce_challenge(verifier) != this.challenge ||
                form.lookup("redirect_uri") != this.redirect_uri) {
                respond(msg, 400, """{"error": "invalid_grant"}""");
                return;
            }
            string refresh = "refresh-%d".printf(this.next_token);
            string access = issue_access();
            var builder = new GLib.StringBuilder();
            builder.append_printf(
                """{"access_token": "%s", "expires_in": %s, "token_type": "Bearer", "scope": "%s", "id_token": "%s" """,
                access, this.expires_in.to_string(), this.granted_scope, make_id_token(this.email)
            );
            if (this.issue_refresh_token) {
                this.valid_refresh_tokens.add(refresh);
                this.refresh_scopes.set(refresh, this.granted_scope);
                builder.append_printf(""", "refresh_token": "%s" """, refresh);
            }
            builder.append("}");
            respond(msg, 200, builder.str);
        } else if (grant == "refresh_token") {
            this.refreshes++;
            if (!this.valid_refresh_tokens.contains(form.lookup("refresh_token") ?? "")) {
                respond(msg, 400, """{"error": "invalid_grant", "error_description": "Token has been expired or revoked."}""");
                return;
            }
            respond(
                msg, 200,
                """{"access_token": "%s", "expires_in": %s, "token_type": "Bearer", "scope": "%s"}""".printf(
                    issue_access(), this.expires_in.to_string(),
                    this.refresh_scopes.get(form.lookup("refresh_token")) ?? this.granted_scope
                )
            );
        } else {
            respond(msg, 400, """{"error": "unsupported_grant_type"}""");
        }
    }

    private string issue_access() {
        this.current_access_token = "access-%d".printf(this.next_token++);
        return this.current_access_token;
    }

    private static void respond(Soup.ServerMessage msg, uint status, string body) {
        msg.set_status(status, null);
        msg.set_response("application/json", Soup.MemoryUse.COPY, body.data);
    }

}


/**
 * Acts as the user's web browser for the sign-in page.
 *
 * Records the sign-in request and then follows the redirect back to
 * the loopback server with the configured response.
 */
private class Gale.GmailApi.FakeBrowser : GLib.Object {

    public FakeGoogle google;
    public int opened = 0;
    public string? last_url = null;
    public GLib.HashTable<string,string>? last_params = null;

    /** If not null, the user refuses access with this error. */
    public string? deny = null;
    /** If true, a request with the wrong state is made first. */
    public bool forge_first = false;
    /** If true, the browser never returns to the redirect URI. */
    public bool abandon = false;

    private Soup.Session session = new Soup.Session();


    public FakeBrowser(FakeGoogle google) {
        this.google = google;
    }

    public void open(string url) throws GLib.Error {
        this.opened++;
        this.last_url = url;
        GLib.Uri uri = GLib.Uri.parse(url, NONE);
        this.last_params = GLib.Uri.parse_params(uri.get_query(), -1, "&", NONE);
        this.google.challenge = this.last_params.lookup("code_challenge");
        this.google.redirect_uri = this.last_params.lookup("redirect_uri");
        if (!this.abandon) {
            this.follow_redirect.begin();
        }
    }

    private async void follow_redirect() {
        string redirect = this.last_params.lookup("redirect_uri");
        string state = this.last_params.lookup("state");
        try {
            if (this.forge_first) {
                yield get(redirect + "?code=evil&state=forged");
            }
            if (this.deny != null) {
                yield get(redirect + "?error=%s&state=%s".printf(this.deny, state));
            } else {
                yield get(
                    redirect + "?code=%s&state=%s&scope=x".printf(
                        FakeGoogle.CODE, GLib.Uri.escape_string(state)
                    )
                );
            }
        } catch (GLib.Error err) {
            GLib.debug("Fake browser error: %s", err.message);
        }
    }

    private async void get(string url) throws GLib.Error {
        var msg = new Soup.Message("GET", url);
        yield this.session.send_and_read_async(msg, GLib.Priority.DEFAULT, null);
    }

}


class Gale.GmailApi.OAuthTest : TestCase {

    private const string KEY = "account_1";

    private FakeGoogle? google = null;
    private FakeBrowser? browser = null;
    private MemoryTokenStore? store = null;
    private OAuthTokenSource? source = null;


    public OAuthTest() {
        base("Gale.GmailApi.OAuthTest");
        add_test("pkce_challenge", pkce_challenge_test);
        add_test("random_string", random_string);
        add_test("browser_command", browser_command);
        add_test("id_token_email", id_token_email_test);
        add_test("client_from_json", client_from_json);
        add_test("client_from_json_invalid", client_from_json_invalid);
        add_test("client_from_build_config", client_from_build_config);
        add_test("sign_in", sign_in);
        add_test("sign_in_request", sign_in_request);
        add_test("cached_token", cached_token);
        add_test("stored_refresh_token", stored_refresh_token);
        add_test("expired_access_token", expired_access_token);
        add_test("revoked_refresh_token", revoked_refresh_token);
        add_test("wrong_account", wrong_account);
        add_test("access_denied", access_denied);
        add_test("forged_state_ignored", forged_state_ignored);
        add_test("gmail_scope_not_granted", gmail_scope_not_granted);
        add_test("sign_in_timeout", sign_in_timeout);
        add_test("add_account_sign_in", add_account_sign_in);
        add_test("add_account_sign_in_denied", add_account_sign_in_denied);
        add_test("rest_client_refreshes", rest_client_refreshes);
        add_test("rest_client_rate_limited", rest_client_rate_limited);
    }

    public override void set_up() throws GLib.Error {
        this.google = new FakeGoogle();
        this.browser = new FakeBrowser(this.google);
        this.store = new MemoryTokenStore();
        this.source = new OAuthTokenSource(
            this.google.new_client(), this.store, KEY, "Test@Example.com"
        );
        this.source.set_launcher(this.browser.open);
    }

    public override void tear_down() throws GLib.Error {
        this.source = null;
        this.store = null;
        this.browser = null;
        this.google.stop();
        this.google = null;
    }

    public void pkce_challenge_test() throws GLib.Error {
        // RFC 7636, Appendix B
        assert_equal(
            pkce_challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        );
    }

    public void browser_command() throws GLib.Error {
        string dir = GLib.DirUtils.make_tmp("gale-oauth-browser-XXXXXX");
        string out_path = GLib.Path.build_filename(dir, "out");
        GLib.Environment.set_variable(
            "GALE_OAUTH_BROWSER",
            "sh -c 'printf \"%s %s\" \"$GALE_OAUTH_LOGIN_HINT\" \"$1\" > " +
            out_path + "' sh",
            true
        );
        try {
            OAuthTokenSource.launch_browser(
                "https://example.com/auth?a=1&b=2", "someone@example.com"
            );
        } finally {
            GLib.Environment.unset_variable("GALE_OAUTH_BROWSER");
        }
        string contents = "";
        for (int i = 0; i < 100 && contents == ""; i++) {
            GLib.Thread.usleep(20000);
            try {
                GLib.FileUtils.get_contents(out_path, out contents);
            } catch (GLib.Error err) {
                // Not written yet
            }
        }
        assert_equal(contents, "someone@example.com https://example.com/auth?a=1&b=2");
        GLib.FileUtils.remove(out_path);
        GLib.DirUtils.remove(dir);
    }

    public void random_string() throws GLib.Error {
        string a = oauth_random_string(48);
        string b = oauth_random_string(48);
        assert_equal<int?>(a.length, 64);
        assert_false(a == b);
        assert_false("+" in a || "/" in a || "=" in a);
    }

    public void id_token_email_test() throws GLib.Error {
        assert_equal(
            id_token_email(FakeGoogle.make_id_token("someone@example.com")),
            "someone@example.com"
        );
        assert_null(id_token_email(null));
        assert_null(id_token_email("garbage"));
        assert_null(id_token_email("a.b.c"));
    }

    public void client_from_json() throws GLib.Error {
        OAuthClient client = OAuthClient.from_json("""{
  "installed": {
    "client_id": "123.apps.googleusercontent.com",
    "project_id": "test",
    "auth_uri": "https://accounts.google.com/o/oauth2/auth",
    "token_uri": "https://oauth2.googleapis.com/token",
    "client_secret": "s3cret",
    "redirect_uris": ["http://localhost"]
  }
}""");
        assert_equal(client.client_id, "123.apps.googleusercontent.com");
        assert_equal(client.client_secret, "s3cret");
        assert_equal(client.auth_uri, "https://accounts.google.com/o/oauth2/auth");
        assert_equal(client.token_uri, "https://oauth2.googleapis.com/token");

        // Defaults
        client = OAuthClient.from_json("""{"installed": {"client_id": "x"}}""");
        assert_null(client.client_secret);
        assert_equal(client.auth_uri, OAuthClient.DEFAULT_AUTH_URI);
        assert_equal(client.token_uri, OAuthClient.DEFAULT_TOKEN_URI);

        assert_equal(
            OAuthClient.default_file().get_basename(), "google-oauth-client.json"
        );
    }

    public void client_from_build_config() throws GLib.Error {
        assert_null(OAuthClient.from_build_config("", ""));
        assert_null(OAuthClient.from_build_config("  ", "s3cret"));

        OAuthClient? client = OAuthClient.from_build_config(
            " 123.apps.googleusercontent.com ", "s3cret"
        );
        assert_non_null(client);
        assert_equal(client.client_id, "123.apps.googleusercontent.com");
        assert_equal(client.client_secret, "s3cret");
        assert_equal(client.auth_uri, OAuthClient.DEFAULT_AUTH_URI);
        assert_equal(client.token_uri, OAuthClient.DEFAULT_TOKEN_URI);

        client = OAuthClient.from_build_config(
            "123.apps.googleusercontent.com", ""
        );
        assert_non_null(client);
        assert_null(client.client_secret);
    }

    public void client_from_json_invalid() throws GLib.Error {
        foreach (string data in new string[] {
                "not json", "[]", """{"installed": {"client_secret": "s3cret"}}"""
            }) {
            try {
                OAuthClient.from_json(data);
                assert_not_reached();
            } catch (ApiError.PARSE_ERROR err) {
                // Error must never leak the file contents
                assert_false("s3cret" in err.message);
            }
        }
    }

    public void sign_in() throws GLib.Error {
        assert_equal(get_token(), "access-1");
        assert_equal<int?>(this.browser.opened, 1);
        assert_equal<int?>(this.google.code_exchanges, 1);
        assert_equal(this.store.tokens.get(KEY), "refresh-1");
        assert_equal(this.google.last_client_secret, "client-secret");
        assert_equal<uint?>(this.source.sign_in_count, 1);
    }

    public void sign_in_request() throws GLib.Error {
        get_token();
        var params = this.browser.last_params;
        assert_true(this.browser.last_url.has_prefix(this.google.base_url + "auth?"));
        assert_equal(params.lookup("client_id"), "client-id.apps.googleusercontent.com");
        assert_equal(params.lookup("response_type"), "code");
        assert_equal(params.lookup("scope"), "https://mail.google.com/ openid email");
        assert_equal(params.lookup("code_challenge_method"), "S256");
        assert_equal(params.lookup("access_type"), "offline");
        assert_equal(params.lookup("login_hint"), "Test@Example.com");
        assert_true(params.lookup("redirect_uri").has_prefix("http://127.0.0.1:"));
        assert_true(params.lookup("code_challenge").length == 43);
        assert_true(params.lookup("state").length >= 16);
        assert_null(params.lookup("client_secret"));
    }

    public void cached_token() throws GLib.Error {
        assert_equal(get_token(), "access-1");
        assert_equal(get_token(), "access-1");
        assert_equal<int?>(this.google.refreshes, 0);
        assert_equal<int?>(this.browser.opened, 1);

        // Forcing a refresh uses the refresh token, no browser
        assert_equal(get_token(true), "access-2");
        assert_equal<int?>(this.google.refreshes, 1);
        assert_equal<int?>(this.browser.opened, 1);
    }

    public void stored_refresh_token() throws GLib.Error {
        this.google.valid_refresh_tokens.add("stored");
        this.store.tokens.set(KEY, "stored");
        assert_equal(get_token(), "access-1");
        assert_equal<int?>(this.browser.opened, 0);
        assert_equal<int?>(this.google.refreshes, 1);
        assert_equal(this.store.tokens.get(KEY), "stored");
    }

    public void expired_access_token() throws GLib.Error {
        // Less than the expiry margin, so is immediately stale
        this.google.expires_in = 30;
        assert_equal(get_token(), "access-1");
        assert_equal(get_token(), "access-2");
        assert_equal<int?>(this.google.refreshes, 1);
        assert_equal<int?>(this.browser.opened, 1);
    }

    public void revoked_refresh_token() throws GLib.Error {
        this.store.tokens.set(KEY, "revoked");
        assert_equal(get_token(), "access-1");
        assert_equal<int?>(this.google.refreshes, 1);
        assert_equal<int?>(this.browser.opened, 1);
        assert_equal(this.store.tokens.get(KEY), "refresh-1");

        // Revoked while running: forced refresh fails, sign in again
        this.google.valid_refresh_tokens.clear();
        assert_equal(get_token(true), "access-2");
        assert_equal<int?>(this.browser.opened, 2);
        assert_equal(this.store.tokens.get(KEY), "refresh-2");
    }

    public void wrong_account() throws GLib.Error {
        this.google.email = "other@example.com";
        try {
            get_token();
            assert_not_reached();
        } catch (ApiError.AUTHENTICATION_FAILED err) {
            // expected
        }
        assert_false(this.store.tokens.has_key(KEY));
    }

    public void access_denied() throws GLib.Error {
        this.browser.deny = "access_denied";
        try {
            get_token();
            assert_not_reached();
        } catch (ApiError.AUTHENTICATION_FAILED err) {
            // expected
        }
        assert_equal<int?>(this.google.code_exchanges, 0);
        assert_false(this.store.tokens.has_key(KEY));

        // Retrying signs in again
        this.browser.deny = null;
        assert_equal(get_token(), "access-1");
        assert_equal<int?>(this.browser.opened, 2);
    }

    public void forged_state_ignored() throws GLib.Error {
        this.browser.forge_first = true;
        assert_equal(get_token(), "access-1");
        assert_equal<int?>(this.google.code_exchanges, 1);
    }

    public void gmail_scope_not_granted() throws GLib.Error {
        // User unticked the Gmail permission on the consent screen
        this.google.granted_scope = "openid https://www.googleapis.com/auth/userinfo.email";
        try {
            get_token();
            assert_not_reached();
        } catch (ApiError.AUTHENTICATION_FAILED err) {
            assert_true("Gmail" in err.message);
        }
        assert_false(this.store.tokens.has_key(KEY));

        // A stored token without Gmail access is discarded and the
        // user is asked to sign in again
        this.google.valid_refresh_tokens.add("no-gmail");
        this.google.refresh_scopes.set("no-gmail", this.google.granted_scope);
        this.store.tokens.set(KEY, "no-gmail");
        this.google.granted_scope = "https://mail.google.com/ openid email";
        assert_equal(get_token(), "access-3");
        assert_equal<int?>(this.google.refreshes, 1);
        assert_equal<int?>(this.browser.opened, 2);
        assert_equal(this.store.tokens.get(KEY), "refresh-3");
    }

    public void sign_in_timeout() throws GLib.Error {
        this.browser.abandon = true;
        this.source.sign_in_timeout_sec = 1;
        try {
            get_token();
            assert_not_reached();
        } catch (ApiError.AUTHENTICATION_FAILED err) {
            // expected
        }
        assert_equal<int?>(this.google.code_exchanges, 0);
    }

    public void add_account_sign_in() throws GLib.Error {
        // Left behind by a removed account with the same id
        this.google.valid_refresh_tokens.add("stale");
        this.store.tokens.set(KEY, "stale");

        add_account();
        assert_equal<int?>(this.browser.opened, 1);
        assert_equal<int?>(this.google.refreshes, 0);
        assert_equal<int?>(this.google.profile_requests, 1);
        assert_equal(this.store.tokens.get(KEY), "refresh-1");
    }

    public void add_account_sign_in_denied() throws GLib.Error {
        this.store.tokens.set(KEY, "stale");
        this.browser.deny = "access_denied";
        try {
            add_account();
            assert_not_reached();
        } catch (ApiError.AUTHENTICATION_FAILED err) {
            // expected
        }
        assert_false(this.store.tokens.has_key(KEY));
    }

    public void rest_client_refreshes() throws GLib.Error {
        var config = new AccountInformation(
            "test",
            ServiceProvider.GMAIL,
            new Mock.CredentialsMediator(),
            new RFC822.MailboxAddress(null, "test@example.com")
        );
        var client = new RestClient(config);
        client.base_url = this.google.base_url;
        client.token_source = this.source;

        client.call.begin("GET", "profile", null, null, null, this.async_completion);
        Json.Node? profile = client.call.end(async_result());
        assert_equal(
            profile.get_object().get_string_member("emailAddress"),
            "test@example.com"
        );
        assert_equal<int?>(this.browser.opened, 1);

        // Server forgets the token: client must force a refresh
        this.google.current_access_token = "something-else";
        client.call.begin("GET", "profile", null, null, null, this.async_completion);
        client.call.end(async_result());
        assert_equal<int?>(this.google.refreshes, 1);
        assert_equal<int?>(this.browser.opened, 1);
    }

    public void rest_client_rate_limited() throws GLib.Error {
        var config = new AccountInformation(
            "test",
            ServiceProvider.GMAIL,
            new Mock.CredentialsMediator(),
            new RFC822.MailboxAddress(null, "test@example.com")
        );
        var client = new RestClient(config);
        client.base_url = this.google.base_url;
        client.token_source = this.source;
        client.rate_limit_base_ms = 20;

        // More than the 5 retries used for server errors
        this.google.rate_limit_responses = 6;
        client.call.begin("GET", "profile", null, null, null, this.async_completion);
        client.call.end(async_result());
        assert_equal<int?>(this.google.profile_requests, 7);

        // Eventually gives up
        this.google.rate_limit_responses = 100;
        client.call.begin("GET", "profile", null, null, null, this.async_completion);
        try {
            client.call.end(async_result());
            assert_not_reached();
        } catch (ApiError.RATE_LIMITED err) {
            // expected
        }
    }

    private void add_account() throws GLib.Error {
        var client = new RestClient(
            new AccountInformation(
                KEY,
                ServiceProvider.GMAIL,
                new Mock.CredentialsMediator(),
                new RFC822.MailboxAddress(null, "test@example.com")
            )
        );
        client.base_url = this.google.base_url;
        GmailApi.sign_in.begin(
            client, this.source, this.store, null, this.async_completion
        );
        GmailApi.sign_in.end(async_result());
    }

    private string get_token(bool force = false) throws GLib.Error {
        this.source.get_access_token.begin(force, null, this.async_completion);
        return this.source.get_access_token.end(async_result());
    }

}
