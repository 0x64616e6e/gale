/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * An account backend that uses the Gmail REST API.
 *
 * This backend is used for Gmail accounts where IMAP and SMTP are
 * not available, for example when a Google Workspace administrator
 * has disabled IMAP access. It re-uses the OAuth2 token obtained for
 * the account (normally via GNOME Online Accounts) since the
 * full Gmail OAuth2 scope used for IMAP also grants Gmail API access.
 *
 * Local storage is provided by the same {@link ImapDB.Account}
 * database used by IMAP accounts, using synthetic UIDs.
 *
 * See `docs/gmail-api-design.md` for an overview.
 */
namespace Geary.GmailApi {

    /** Host name of the Gmail REST API. */
    public const string API_HOST = "gmail.googleapis.com";

    /** TCP port of the Gmail REST API. */
    public const uint16 API_PORT = 443;

    /** Network timeout used for API requests. */
    public const uint TIMEOUT_SEC = 30;

    /** Name of the account data sub-directory used by this backend. */
    public const string DATA_DIR_NAME = "gmail-api";

    /** Logging domain for this backend. */
    public const string LOGGING_DOMAIN = Logging.DOMAIN + ".GmailApi";

    public errordomain ApiError {
        /** The request was not authorised, or the token was rejected. */
        AUTHENTICATION_FAILED,
        /** The requested resource does not exist. */
        NOT_FOUND,
        /** The resource to be created already exists. */
        ALREADY_EXISTS,
        /** The API rate limit was exceeded and retries ran out. */
        RATE_LIMITED,
        /** The server returned an error. */
        SERVER_ERROR,
        /** The response could not be parsed. */
        PARSE_ERROR,
        /** The request was invalid. */
        BAD_REQUEST;
    }

    /** Decodes a base64url string, with or without padding. */
    internal uint8[] base64url_decode(string encoded) {
        // Note string.length is strlen(), so only call it once: raw
        // messages can be many megabytes
        int len = encoded.length;
        var builder = new GLib.StringBuilder.sized(len + 4);
        for (int i = 0; i < len; i++) {
            char c = encoded[i];
            switch (c) {
            case '-':
                builder.append_c('+');
                break;
            case '_':
                builder.append_c('/');
                break;
            case '\r':
            case '\n':
            case ' ':
                break;
            default:
                builder.append_c(c);
                break;
            }
        }
        while (builder.len % 4 != 0) {
            builder.append_c('=');
        }
        return GLib.Base64.decode(builder.str);
    }

    /** Encodes data as base64url without padding. */
    internal string base64url_encode(uint8[] data) {
        string encoded = GLib.Base64.encode(data);
        int len = encoded.length;
        var builder = new GLib.StringBuilder.sized(len);
        for (int i = 0; i < len; i++) {
            char c = encoded[i];
            switch (c) {
            case '+':
                builder.append_c('-');
                break;
            case '/':
                builder.append_c('_');
                break;
            case '=':
                break;
            default:
                builder.append_c(c);
                break;
            }
        }
        return builder.str;
    }

    /**
     * Returns the synthetic UID for a message's internal date.
     *
     * UIDs are the message's internal date in seconds since the Unix
     * epoch, which keeps messages ordered by arrival and fits in an
     * IMAP UID until the year 2106.
     */
    internal int64 uid_for_internal_date(int64 internal_date_ms) {
        return (internal_date_ms / 1000).clamp(Imap.UID.MIN, Imap.UID.MAX);
    }

    /** Builds a Gmail search query restricting to the given window. */
    internal string? window_query(int prefetch_days, GLib.DateTime now) {
        if (prefetch_days < 0) {
            // Download everything
            return null;
        }
        GLib.DateTime start = now.add_days(-prefetch_days);
        // Gmail accepts epoch seconds for after:
        return "after:%s".printf(start.to_unix().to_string());
    }

}
