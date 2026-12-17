/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * The ways of unsubscribing a message's headers offer.
 *
 * All values come from the sender, so only those that are safe to use
 * are available here: Web addresses use HTTPS, have no credentials and
 * are not for hosts in the local network, and email is for a single
 * recipient and doesn't have anything but a subject and body.
 *
 * See [[https://tools.ietf.org/html/rfc2369#section-3.2]] and
 * [[https://tools.ietf.org/html/rfc8058]].
 */
public class Geary.RFC822.ListUnsubscribe : BaseObject {


    /** The body of the request for unsubscribing with one click. */
    public const string ONE_CLICK_BODY = "List-Unsubscribe=One-Click";

    private const string HEADER_LIST = "List-Unsubscribe";
    private const string HEADER_POST = "List-Unsubscribe-Post";
    private const string HEADER_DKIM = "DKIM-Signature";
    private const string HEADER_RESULTS = "Authentication-Results";

    private const string MAILTO_PREFIX = "mailto:";

    // Nobody needs more than this, and both show up in the UI
    private const int MAX_URI_LENGTH = 8192;
    private const int MAX_SUBJECT_LENGTH = 1024;
    private const int MAX_BODY_LENGTH = 8192;


    /** The web page for unsubscribing, if any. */
    public GLib.Uri? web_uri { get; private set; default = null; }

    /** The address to send email to for unsubscribing, if any. */
    public MailboxAddress? mail_to { get; private set; default = null; }

    /** The subject the sender wants email to {@link mail_to} to have. */
    public string mail_subject { get; private set; default = ""; }

    /** The body the sender wants email to {@link mail_to} to have. */
    public string mail_body { get; private set; default = ""; }

    /**
     * Determines if a request can be made without opening a web page.
     *
     * If so, it must be a POST request to {@link web_uri} with {@link
     * ONE_CLICK_BODY}. This is only the case if the server that
     * received the message says the headers asking for it have a
     * valid signature. Otherwise they may have been added by anyone.
     */
    public bool is_one_click { get; private set; default = false; }


    /**
     * Returns the ways of unsubscribing for a message, if any.
     *
     * Only the results of checking signatures by the server with the
     * given id are used. If null, i.e. it isn't known what the
     * receiving server calls itself, then none are, since any there
     * are may have been made up by the sender.
     */
    public static ListUnsubscribe? from_header(Header header,
                                               string? auth_server_id = null) {
        string[] values = header.get_raw_headers(HEADER_LIST);
        if (values.length == 0) {
            return null;
        }

        var unsubscribe = new ListUnsubscribe();
        // Use this rather than the raw value since some mailers encode
        // the URLs if they are too long
        unsubscribe.parse(header.get_header(HEADER_LIST) ?? "");
        if (unsubscribe.web_uri == null && unsubscribe.mail_to == null) {
            return null;
        }

        string[] post_values = header.get_raw_headers(HEADER_POST);
        unsubscribe.is_one_click = (
            unsubscribe.web_uri != null &&
            // A signature only covers one of them if there are more
            values.length == 1 &&
            post_values.length == 1 &&
            Ascii.stri_equal(
                remove_whitespace(post_values[0]), ONE_CLICK_BODY
            ) &&
            is_signed(
                header, { HEADER_LIST, HEADER_POST }, auth_server_id
            )
        );
        return unsubscribe;
    }

    /**
     * Determines if headers are covered by a valid DKIM signature.
     *
     * This doesn't check any signature itself, but uses the
     * `Authentication-Results` header of the receiving server.
     */
    internal static bool is_signed(Header header,
                                   string[] names,
                                   string? auth_server_id) {
        if (auth_server_id == null) {
            return false;
        }

        string? results = null;
        foreach (string value in header.get_raw_headers(HEADER_RESULTS)) {
            // Servers add these at the top, so any but the first one
            // may as well have been made up by the sender
            if (Ascii.stri_equal(get_server_id(value), auth_server_id)) {
                results = value;
                break;
            }
        }
        if (results == null) {
            return false;
        }

        var signatures = new Gee.ArrayList<Gee.Map<string,string>>();
        foreach (string value in header.get_raw_headers(HEADER_DKIM)) {
            signatures.add(parse_tags(value));
        }

        string[] parts = split_results(results);
        for (int i = 1; i < parts.length; i++) {
            var result = parse_result(parts[i]);
            if (result["dkim"] != "pass") {
                continue;
            }
            // If the result could be about more than one signature then
            // all need to cover the headers. Otherwise a copy of a
            // valid one, changed to claim more than it signs, would do.
            bool is_covered = false;
            foreach (var signature in signatures) {
                if (is_result_for(result, signature)) {
                    is_covered = covers(signature["h"], names);
                    if (!is_covered) {
                        break;
                    }
                }
            }
            if (is_covered) {
                return true;
            }
        }
        return false;
    }

    private static bool covers(string? signed, string[] names) {
        if (signed == null) {
            return false;
        }
        string[] signed_names = signed.down().split(":");
        foreach (string name in names) {
            if (!(name.down() in signed_names)) {
                return false;
            }
        }
        return true;
    }

    /** Determines if a result is about a specific DKIM signature. */
    private static bool is_result_for(Gee.Map<string,string> result,
                                      Gee.Map<string,string> signature) {
        string domain = (signature["d"] ?? "").down();
        if (domain == "") {
            return false;
        }

        // Either the domain or the identity is given, where the latter
        // may be for a sub-domain
        string? result_domain = result["header.d"];
        if (result_domain == null) {
            string? identity = result["header.i"];
            if (identity == null) {
                return false;
            }
            result_domain = identity.substring(identity.last_index_of("@") + 1);
            if (result_domain.down().has_suffix("." + domain)) {
                result_domain = domain;
            }
        }
        if (result_domain.down() != domain) {
            return false;
        }

        string? selector = result["header.s"];
        if (selector != null &&
            !Ascii.stri_equal(selector, signature["s"] ?? "")) {
            return false;
        }

        // The start of the signature itself, to tell multiple apart
        string? start = result["header.b"];
        return start == null || (signature["b"] ?? "").has_prefix(start);
    }

    private static string get_server_id(string results) {
        // May be followed by a version
        return split_results(results)[0].strip().split(" ")[0];
    }

    /** Splits an `Authentication-Results` value, dropping comments. */
    private static string[] split_results(string value) {
        string[] parts = {};
        var part = new GLib.StringBuilder();
        int comment_depth = 0;
        bool is_quoted = false;
        for (int i = 0; i < value.length; i++) {
            char c = value[i];
            if (c == '\\' && (is_quoted || comment_depth > 0)) {
                i++;
                if (is_quoted && i < value.length) {
                    part.append_c(value[i]);
                }
            } else if (c == '"' && comment_depth == 0) {
                is_quoted = !is_quoted;
            } else if (is_quoted) {
                // Never a delimiter, so can't be mistaken for another
                // result
                part.append_c((c == ';' || c.isspace() || c == '=') ? '_' : c);
            } else if (c == '(') {
                comment_depth++;
            } else if (c == ')' && comment_depth > 0) {
                comment_depth--;
            } else if (comment_depth > 0) {
                continue;
            } else if (c == ';') {
                parts += part.str;
                part.truncate();
            } else {
                part.append_c(c.isspace() ? ' ' : c);
            }
        }
        parts += part.str;
        return parts;
    }

    /** Returns the method and properties of a single result. */
    private static Gee.Map<string,string> parse_result(string part) {
        var properties = new Gee.HashMap<string,string>();
        string text = part;
        try {
            text = /\s*=\s*/.replace(part, -1, 0, "=");
        } catch (GLib.RegexError err) {
            debug("Could not parse authentication result: %s", err.message);
        }
        foreach (string property in text.split(" ")) {
            string[] pair = property.split("=", 2);
            if (pair.length == 2) {
                string name = pair[0].down();
                // Don't let a later property replace the result
                if (!properties.has_key(name)) {
                    properties[name] = (
                        name == "dkim" ? pair[1].down() : pair[1]
                    );
                }
            }
        }
        return properties;
    }

    /** Parses a DKIM tag list, see RFC 6376 section 3.2. */
    private static Gee.Map<string,string> parse_tags(string value) {
        var tags = new Gee.HashMap<string,string>();
        foreach (string tag in value.split(";")) {
            string[] pair = tag.split("=", 2);
            if (pair.length == 2) {
                tags[pair[0].strip()] = remove_whitespace(pair[1]);
            }
        }
        return tags;
    }

    private static string remove_whitespace(string value) {
        var result = new GLib.StringBuilder();
        for (int i = 0; i < value.length; i++) {
            if (!value[i].isspace()) {
                result.append_c(value[i]);
            }
        }
        return result.str;
    }


    private ListUnsubscribe() {
        // Use from_header instead
    }

    private void parse(string value) {
        // Anything outside of angle brackets must be ignored
        int end = 0;
        int start = -1;
        while ((start = value.index_of_char('<', end)) != -1) {
            end = value.index_of_char('>', start);
            if (end == -1) {
                break;
            }
            // Long URLs may have been folded
            string uri = remove_whitespace(value[start + 1:end]);
            if (uri.length == 0 || uri.length > MAX_URI_LENGTH ||
                !uri.validate() || has_control_chars(uri)) {
                continue;
            }
            if (this.web_uri == null) {
                this.web_uri = parse_web_uri(uri);
            }
            if (this.mail_to == null &&
                uri.ascii_ncasecmp(MAILTO_PREFIX, MAILTO_PREFIX.length) == 0) {
                parse_mailto(uri.substring(MAILTO_PREFIX.length));
            }
        }
    }

    private GLib.Uri? parse_web_uri(string uri) {
        try {
            var parsed = GLib.Uri.parse(uri, ENCODED);
            return is_safe_web_uri(parsed) ? parsed : null;
        } catch (GLib.UriError err) {
            return null;
        }
    }

    private void parse_mailto(string uri) {
        string[] parts = uri.split("?", 2);
        string? address = GLib.Uri.unescape_string(parts[0]);
        // Only a single plain address, since anything else may be used to
        // add more recipients
        if (address == null ||
            !GLib.Regex.match_simple(
                "^[^\\s[:cntrl:],;:<>()\"\\[\\]\\\\@]+@[^\\s[:cntrl:],;:@]+$", address
            ) ||
            !MailboxAddress.is_valid_address(address) ||
            has_invisible_chars(address)) {
            return;
        }
        var mailbox = new MailboxAddress(null, address);
        if (!Inet.is_public_host(mailbox.domain)) {
            return;
        }

        this.mail_to = mailbox;
        if (parts.length == 2) {
            foreach (string param in parts[1].split("&")) {
                string[] pair = param.split("=", 2);
                // Other headers could be used to send the email to
                // somebody else, or to include a file
                if (pair.length == 2) {
                    string? text = GLib.Uri.unescape_string(pair[1]);
                    if (text == null || !text.validate()) {
                        continue;
                    }
                    switch (pair[0].down()) {
                    case "subject":
                        if (text.length <= MAX_SUBJECT_LENGTH &&
                            !has_control_chars(text)) {
                            this.mail_subject = text;
                        }
                        break;
                    case "body":
                        if (text.length <= MAX_BODY_LENGTH) {
                            this.mail_body = text.replace("\r\n", "\n");
                        }
                        break;
                    }
                }
            }
        }
    }

    /** Determines if a request may be sent to an address. */
    public static bool is_safe_web_uri(GLib.Uri uri) {
        return (
            uri.get_scheme() == "https" &&
            uri.get_userinfo() == null &&
            uri.get_host() != null &&
            Inet.is_public_host(uri.get_host())
        );
    }

    /** Determines if a value may look different from what it is. */
    private static bool has_invisible_chars(string value) {
        unichar c;
        int index = 0;
        while (value.get_next_char(ref index, out c)) {
            // Includes those changing the direction of text
            if (c.type() == FORMAT || !c.isprint()) {
                return true;
            }
        }
        return false;
    }

    private static bool has_control_chars(string value) {
        unichar c;
        int index = 0;
        while (value.get_next_char(ref index, out c)) {
            if (c.iscntrl()) {
                return true;
            }
        }
        return false;
    }

}
