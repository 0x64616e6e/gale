/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A Gmail message resource, as returned by `users.messages.get`.
 */
internal class Geary.GmailApi.Message : BaseObject {

    /** The message's opaque Gmail id. */
    public string id { get; private set; }

    /** The message's Gmail thread id. */
    public string? thread_id { get; private set; default = null; }

    /** The ids of the labels applied to the message. */
    public Gee.Set<string> label_ids {
        get; private set; default = new Gee.HashSet<string>();
    }

    /** Time the message was received, in ms since the Unix epoch. */
    public int64 internal_date { get; private set; default = 0; }

    /** Estimated size of the message in bytes. */
    public int64 size_estimate { get; private set; default = 0; }

    /** The message's history id. */
    public int64 history_id { get; private set; default = 0; }

    /** The raw RFC 822 message, if fetched with `format=raw`. */
    public Memory.Buffer? raw { get; private set; default = null; }


    public Message.from_json(Json.Object obj) throws ApiError {
        if (!obj.has_member("id")) {
            throw new ApiError.PARSE_ERROR("Message without id");
        }
        this.id = obj.get_string_member("id");
        if (obj.has_member("threadId")) {
            this.thread_id = obj.get_string_member("threadId");
        }
        if (obj.has_member("labelIds")) {
            obj.get_array_member("labelIds").foreach_element(
                (array, index, node) => {
                    this.label_ids.add(node.get_string());
                }
            );
        }
        if (obj.has_member("internalDate")) {
            this.internal_date = parse_int64(obj, "internalDate");
        }
        if (obj.has_member("sizeEstimate")) {
            this.size_estimate = obj.get_int_member("sizeEstimate");
        }
        if (obj.has_member("historyId")) {
            this.history_id = parse_int64(obj, "historyId");
        }
        if (obj.has_member("raw")) {
            uint8[] data = base64url_decode(obj.get_string_member("raw"));
            size_t len = data.length;
            this.raw = new Memory.ByteBuffer.take((owned) data, len);
        }
    }

    /** Returns this message's flags, derived from its labels. */
    public Imap.EmailFlags to_flags() {
        return Labels.flags_for(this.label_ids);
    }

    /** Returns this message's IMAP-compatible properties. */
    public Imap.EmailProperties to_properties() throws GLib.Error {
        var date = new GLib.DateTime.from_unix_utc(this.internal_date / 1000);
        int64 size = this.raw != null ? (int64) this.raw.size : this.size_estimate;
        return new Imap.EmailProperties(
            new Imap.InternalDate.from_date_time(date),
            new Imap.RFC822Size(size)
        );
    }

    /**
     * Constructs a complete Geary email from this message.
     *
     * The message must have been fetched with `format=raw`. The
     * given identifier must be a UID-only ImapDB identifier for the
     * folder the email will be first saved in.
     */
    public Geary.Email to_email(ImapDB.EmailIdentifier id) throws GLib.Error {
        if (this.raw == null) {
            throw new ApiError.BAD_REQUEST(
                "Message %s was not fetched in raw format", this.id
            );
        }
        var message = new RFC822.Message.from_buffer(this.raw);
        var email = new Geary.Email.from_message(id, message);
        if (!email.fields.fulfills(Geary.Email.Field.PREVIEW)) {
            // Not set if the body is empty, but without it the email is
            // incomplete and would not be listed
            email.set_message_preview(new RFC822.PreviewText.from_string(""));
        }
        email.set_flags(to_flags());
        email.set_email_properties(to_properties());
        return email;
    }

    /** Parses an int64 that may be encoded as a JSON string. */
    internal static int64 parse_int64(Json.Object obj, string member) {
        Json.Node node = obj.get_member(member);
        if (node.get_value_type() == typeof(string)) {
            return int64.parse(node.get_string());
        }
        return node.get_int();
    }

}
