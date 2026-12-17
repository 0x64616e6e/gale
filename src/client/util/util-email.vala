/*
 * Copyright 2016 Software Freedom Conservancy Inc.
 * Copyright 2019-2021 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

namespace Util.Email {

    public int compare_conversation_ascending(Geary.App.Conversation a,
                                              Geary.App.Conversation b) {
        Geary.Email? a_latest = a.get_latest_recv_email(
            Geary.App.Conversation.Location.IN_FOLDER_OUT_OF_FOLDER
        );
        Geary.Email? b_latest = b.get_latest_recv_email(
            Geary.App.Conversation.Location.IN_FOLDER_OUT_OF_FOLDER
        );

        if (a_latest == null) {
            return (b_latest == null) ? 0 : -1;
        } else if (b_latest == null) {
            return 1;
        }

        // use date-received so newly-arrived messages float to the
        // top, even if they're send date was earlier (think of
        // mailing lists that batch up forwarded mail)
        return Geary.Email.compare_recv_date_ascending(a_latest, b_latest);
    }

    public int compare_conversation_descending(Geary.App.Conversation a,
                                               Geary.App.Conversation b) {
        return compare_conversation_ascending(b, a);
    }

    /**
     * Returns the subject for an email stripped of prefixes.
     *
     * If the email has no subject, returns a localised placeholder.
     */
    public string strip_subject_prefixes(Geary.EmailHeaderSet email) {
        string? cleaned = null;
        if (email.subject != null) {
            cleaned = email.subject.strip_prefixes();
        }
        return (
            !Geary.String.is_empty_or_whitespace(cleaned)
            ? cleaned
            // Translators: Label used when an email has a missing or
            // an empty subject
            : _("(No subject)")
        );
    }

    /**
     * Returns a mailbox for the primary originator of an email.
     *
     * RFC 822 allows multiple and absent From header values, and
     * software such as Mailman and GitLab will mangle the names in
     * From mailboxes. This provides a canonical means to obtain a
     * mailbox (that is, name and email address) for the first
     * originator, and with the mailbox's name having been fixed up
     * where possible.
     *
     * The first From mailbox is used and de-mangled if found, if not
     * the Sender mailbox is used if present, else the first Reply-To
     * mailbox is used.
     */
    public Geary.RFC822.MailboxAddress?
        get_primary_originator(Geary.EmailHeaderSet email) {
        Geary.RFC822.MailboxAddress? primary = null;
        if (email.from != null && email.from.size > 0) {
            // We have a From address, so attempt to de-mangle it
            primary = email.from[0];
            string from_name = primary.name ?? "";

            // Spaces are important
            const string VIA = " via ";

            // Do not substitute Reply-To for From even when the names
            // share a prefix; see https://gitlab.gnome.org/GNOME/geary/-/issues/1024
            if (VIA in from_name) {
                // Mailman, GitLab, Discourse and others send the
                // originator's name prefixing something starting with
                // "via".
                primary = new Geary.RFC822.MailboxAddress(
                    from_name.split(VIA, 2)[0], primary.address
                );
            }
        } else if (email.sender != null) {
            primary = email.sender;
        } else if (email.reply_to != null && email.reply_to.size > 0) {
            primary = email.reply_to[0];
        }

        return primary;
    }

    /**
     * Returns the addresses a service allows an account to send from.
     *
     * This is empty if the service doesn't provide them.
     */
    public Gee.List<Geary.SendAsAddress>
        list_service_senders(Geary.Account account) {
        var send_as = account as Geary.AccountSupport.SendAs;
        return (send_as != null)
            ? send_as.list_send_as_addresses()
            : Gee.List.empty<Geary.SendAsAddress>();
    }

    /**
     * Returns all mailboxes email can be sent from by an account.
     *
     * These are the ones from its settings, followed by others from
     * the service.
     */
    public Gee.List<Geary.RFC822.MailboxAddress>
        list_senders(Geary.Account account) {
        return merge_senders(
            account.information.sender_mailboxes,
            list_service_senders(account)
        );
    }

    internal Gee.List<Geary.RFC822.MailboxAddress>
        merge_senders(Gee.List<Geary.RFC822.MailboxAddress> own,
                      Gee.List<Geary.SendAsAddress> service) {
        var merged = new Gee.ArrayList<Geary.RFC822.MailboxAddress>();
        foreach (var mailbox in own) {
            // Use the name from the settings, if there is one
            if (!mailbox.has_distinct_name()) {
                foreach (var sender in service) {
                    if (sender.mailbox.equal_to(mailbox) &&
                        sender.mailbox.has_distinct_name()) {
                        mailbox = new Geary.RFC822.MailboxAddress(
                            sender.mailbox.name, mailbox.address
                        );
                        break;
                    }
                }
            }
            if (!merged.contains(mailbox)) {
                merged.add(mailbox);
            }
        }
        foreach (var sender in service) {
            if (!merged.contains(sender.mailbox)) {
                merged.add(sender.mailbox);
            }
        }
        return merged;
    }

    /** Returns the mailbox new email from an account is sent from. */
    public Geary.RFC822.MailboxAddress
        get_default_sender(Geary.Account account) {
        return choose_default_sender(
            list_senders(account), list_service_senders(account)
        );
    }

    internal Geary.RFC822.MailboxAddress
        choose_default_sender(Gee.List<Geary.RFC822.MailboxAddress> senders,
                              Gee.List<Geary.SendAsAddress> service) {
        // If something else than the main address is the first one in
        // the settings then this is what the user wants, regardless of
        // what the service says
        bool is_service_first = service.any_match(
            (sender) => sender.is_primary && sender.mailbox.equal_to(senders[0])
        );
        if (is_service_first) {
            foreach (var sender in service) {
                if (sender.is_default) {
                    foreach (var mailbox in senders) {
                        if (mailbox.equal_to(sender.mailbox)) {
                            return mailbox;
                        }
                    }
                }
            }
        }
        return senders[0];
    }

    /**
     * Returns the sender an email was sent to, for replying to it.
     *
     * Returns null if the email doesn't say so, e.g. when received
     * from a mailing list.
     */
    public Geary.RFC822.MailboxAddress?
        find_sender_for_reply(Gee.List<Geary.RFC822.MailboxAddress> senders,
                              Geary.Email email) {
        Geary.RFC822.MailboxAddresses?[] referred = {
            email.to, email.cc, email.bcc,
            // Might be one sent by the account itself
            email.from
        };
        if (email.header != null) {
            // Helps if it was sent using Bcc, or via a mailing list
            string? delivered_to = email.header.get_header("Delivered-To");
            if (delivered_to != null) {
                try {
                    referred += new Geary.RFC822.MailboxAddresses.from_rfc822_string(
                        delivered_to
                    );
                } catch (Geary.RFC822.Error err) {
                    debug("Invalid Delivered-To header: %s", err.message);
                }
            }
        }

        foreach (var addresses in referred) {
            if (addresses != null) {
                foreach (var sender in senders) {
                    if (addresses.contains_normalized(sender.address)) {
                        return sender;
                    }
                }
            }
        }
        foreach (var addresses in referred) {
            if (addresses != null) {
                foreach (var sender in senders) {
                    string expected = get_delivery_address(sender);
                    foreach (var address in addresses) {
                        if (get_delivery_address(address) == expected) {
                            return sender;
                        }
                    }
                }
            }
        }
        return null;
    }

    /** Returns the address variants of an address are delivered to. */
    private string get_delivery_address(Geary.RFC822.MailboxAddress address) {
        string mailbox = address.mailbox.casefold();
        string domain = address.domain.casefold();
        int tag = mailbox.index_of_char('+');
        if (tag > 0) {
            mailbox = mailbox.substring(0, tag);
        }
        if (domain == "gmail.com" || domain == "googlemail.com") {
            mailbox = mailbox.replace(".", "");
            domain = "gmail.com";
        }
        return "%s@%s".printf(mailbox, domain);
    }

    /**
     * Returns a shortened recipient list suitable for display.
     *
     * This is useful in case there are a lot of recipients, or there
     * is little room for the display.
     *
     * @return a string containing at least the first mailbox
     * serialised by {@link
     * Geary.RFC822.MailboxAddress.to_short_display}, if the list
     * contains more mailboxes then an indication of how many
     * additional are present.
     */
    public string to_short_recipient_display(Geary.EmailHeaderSet headers) {
        Geary.RFC822.MailboxAddresses? mailboxes = null;
        int total = 0;
        if (headers.to != null) {
            mailboxes = headers.to;
            total += headers.to.size;
        }
        if (headers.cc != null) {
            if (mailboxes == null) {
                mailboxes = headers.cc;
            }
            total += headers.cc.size;
        }
        if (headers.bcc != null) {
            if (mailboxes == null) {
                mailboxes = headers.bcc;
            }
            total += headers.bcc.size;
        }

        /// Translators: This is shown for displaying a list of email
        /// recipients that happens to be empty, i.e. contains no
        /// email addresses.
        string display = _("(No recipients)");
        if (total > 0) {
            // Always mention the first recipient
            display = mailboxes.get(0).to_short_display();

            if (total > 1) {
                /// Translators: This is used for displaying a short
                /// list of email recipients lists with two or more
                /// addresses. The first (string) substitution is
                /// address of the first, the second substitution is
                /// the number of n - 1 remaining recipients.
                display = GLib.ngettext(
                    "%s and %d other",
                    "%s and %d others",
                    total - 1
                ).printf(display, total - 1);
            }
        }
        return display;
    }

    /**
     * Returns a quoted text string needed for a reply.
     *
     * If there's no message body in the supplied email or quote text, this
     * function will return the empty string.
     *
     * If html_format is true, the message will be quoted in HTML format.
     * Otherwise it will be in plain text.
     */
    public string quote_email_for_reply(Geary.Email email,
                                        string? quote,
                                        Geary.RFC822.TextFormat format) {
        string quoted = "";
        if (email.body != null || quote != null) {
            /// GLib g_date_time_format format string for the date and
            /// time that a message being replied to was
            /// received. This should be roughly similar to an RFC
            /// 822-style date header value with optional additional
            /// punctuation for readability. Note that this date may
            /// be sent to someone in a different locale than the
            /// sender, so should be unambiguous (for example, do not
            /// use mm/dd/yyyy since it could be confused with
            /// dd/mm/yyyy) and must include the time zone.
            string date_format = _("%a, %b %-e %Y at %X %Z");

            if (email.date != null && email.from != null) {
                /// The quoted header for a message being replied to.
                /// %1$s will be substituted for the date, and %2$s
                /// will be substituted for the original sender.
                string QUOTED_LABEL = _("On %1$s, %2$s wrote:");
                quoted += QUOTED_LABEL.printf(
                    email.date.value.format(date_format),
                    Geary.RFC822.Utils.email_addresses_for_reply(
                        email.from, format
                    )
                );
            } else if (email.from != null) {
                /// The quoted header for a message being replied to
                /// (in case the date is not known).  %s will be
                /// replaced by the original sender.
                string QUOTED_LABEL = _("%s wrote:");
                quoted += QUOTED_LABEL.printf(
                    Geary.RFC822.Utils.email_addresses_for_reply(
                        email.from, format
                    )
                );
            } else if (email.date != null) {
                /// The quoted header for a message being replied to
                /// (in case the sender is not known).  %s will be
                /// replaced by the original date
                string QUOTED_LABEL = _("On %s:");
                quoted += QUOTED_LABEL.printf(
                    email.date.value.format(date_format)
                );
            }

            quoted += "<br />";
            try {
                quoted += quote_body(email, quote, true, format);
            } catch (Error err) {
                debug("Failed to quote body for replying: %s".printf(err.message));
            }
        }

        return quoted;
    }

    /**
     * Returns a quoted text string needed for a forward.
     *
     * If there's no message body in the supplied email or quote text, this
     * function will return the empty string.
     *
     * If html_format is true, the message will be quoted in HTML format.
     * Otherwise it will be in plain text.
     */
    public string quote_email_for_forward(Geary.Email email, string? quote, Geary.RFC822.TextFormat format) {
        if (email.body == null && quote == null)
            return "";

        const string HEADER_FORMAT = "%s %s\n";

        string quoted = _("---------- Forwarded message ----------");
        quoted += "\n";
        string from_line = Geary.RFC822.Utils.email_addresses_for_reply(email.from, format);
        if (!Geary.String.is_empty_or_whitespace(from_line)) {
            // Translators: Human-readable version of the RFC 822 From header
            quoted += HEADER_FORMAT.printf(_("From:"), from_line);
        }
        // Translators: Human-readable version of the RFC 822 Subject header
        quoted += HEADER_FORMAT.printf(_("Subject:"), email.subject != null ? email.subject.to_string() : "");
        // Translators: Human-readable version of the RFC 822 Date header
        quoted += HEADER_FORMAT.printf(_("Date:"), email.date != null ? email.date.to_string() : "");
        string to_line = Geary.RFC822.Utils.email_addresses_for_reply(email.to, format);
        if (!Geary.String.is_empty_or_whitespace(to_line)) {
            // Translators: Human-readable version of the RFC 822 To header
            quoted += HEADER_FORMAT.printf(_("To:"), to_line);
        }
        string cc_line = Geary.RFC822.Utils.email_addresses_for_reply(email.cc, format);
        if (!Geary.String.is_empty_or_whitespace(cc_line)) {
            // Translators: Human-readable version of the RFC 822 CC header
            quoted += HEADER_FORMAT.printf(_("Cc:"), cc_line);
        }
        quoted += "\n";  // A blank line between headers and body
        quoted = quoted.replace("\n", "<br />");
        try {
            quoted += quote_body(email, quote, false, format);
        } catch (Error err) {
            debug("Failed to quote body for forwarding: %s".printf(err.message));
        }
        return quoted;
    }

    private string quote_body(Geary.Email email,
                              string? html_quote,
                              bool use_quotes,
                              Geary.RFC822.TextFormat format)
        throws Error {
        Geary.RFC822.Message? message = email.get_message();
        string? body_text = null;
        if (Geary.String.is_empty(html_quote)) {
            switch (format) {
                case Geary.RFC822.TextFormat.HTML:
                    body_text = message.has_html_body()
                        ? message.get_html_body(null)
                        : message.get_plain_body(true, null);
                    break;

                case Geary.RFC822.TextFormat.PLAIN:
                    body_text = message.has_plain_body()
                        ? message.get_plain_body(true, null)
                        : message.get_html_body(null);
                    break;
            }
        } else {
            body_text = html_quote;
        }

        // Wrap the whole thing in a blockquote.
        if (use_quotes && !Geary.String.is_empty(body_text))
            body_text = "<blockquote type=\"cite\">%s</blockquote>".printf(body_text);

        return body_text;
    }

}


/**
 * A part of a query entered by the user.
 *
 * Since the text of a query is the only place it is kept, changes such
 * as removing an operator are made by replacing the token's text.
 *
 * @see SearchExpressionFactory.tokenise
 */
public class Util.Email.SearchToken : Geary.BaseObject {


    /** Specifies what a token stands for. */
    public enum Kind {
        /** Words to look for. */
        TEXT,

        /** A name and value, such as "from:someone". */
        OPERATOR,

        /** What is before or after it, rather than both. */
        OR,

        /** Start of a group of tokens. */
        GROUP_START,

        /** Same, but for a group that any token has to match. */
        ANY_GROUP_START,

        /** End of a group. */
        GROUP_END;
    }


    /** Specifies what a token stands for. */
    public Kind kind { get; private set; }

    /** Offset in bytes of the token in the query. */
    public int start { get; private set; }

    /** Offset in bytes of what follows the token in the query. */
    public int end { get; internal set; }

    /** Determines if there is a minus in front of it. */
    public bool is_negated { get; internal set; default = false; }

    /**
     * The name of the operator, empty for other tokens.
     *
     * This is always the untranslated name, and the same one for
     * operators that have several.
     */
    public string name { get; internal set; default = ""; }

    /** The operator's value or other text, without any quotes. */
    public string value { get; internal set; default = ""; }

    /** Determines if the value is in quotes. */
    public bool is_quoted { get; internal set; default = false; }

    /** Determines if the value is a group of them, with parentheses. */
    public bool is_group { get; internal set; default = false; }


    public SearchToken(Kind kind, int start, int end) {
        this.kind = kind;
        this.start = start;
        this.end = end;
    }

}


/**
 * Parses a human-entered email query string as a query expression.
 *
 * This supports most of Gmail's syntax for all accounts.
 *
 * @see Geary.SearchQuery.Term
 */
public class Util.Email.SearchExpressionFactory : Geary.BaseObject {


    private const unichar OPERATOR_SEPARATOR = ':';
    private const string OPERATOR_TEMPLATE = "%s:%s";

    // Other names for operators, all of which Gmail has too. These
    // and those only Gmail users know are not translated.
    private const string[] SYNONYMS = {
        "filename", "attachment",
        "older", "before",
        "newer", "after",
        "size", "larger"
    };

    private const string ATTACHMENT_VALUE = "attachment";


    private delegate Geary.SearchQuery.Term? OperatorFactory(
        string value,
        bool is_quoted
    );


    private class FactoryContext {


        public unowned OperatorFactory factory;


        public FactoryContext(OperatorFactory factory) {
            this.factory = factory;
        }

    }


    private class Tokeniser {


        [Flags]
        private enum CharStatus { NONE, IN_WORD, END_WORD; }


        // These characters are chosen for being commonly used to
        // continue a single word (such as extended last names,
        // i.e. "Lars-Eric") or in terms commonly searched for in an
        // email client, i.e. unadorned mailbox addresses.  Note that
        // characters commonly used for wildcards or that would be
        // interpreted as wildcards by SQLite are not included here.
        private const unichar[] CONTINUATION_CHARS = {
            '-', '_', '.', '@'
        };

        public bool has_next {
            get { return (this.current_pos < this.query.length); }
        }

        public bool is_at_word {
            get { return CharStatus.IN_WORD in this.char_status[this.current_pos]; }
        }

        public bool is_at_quote {
            get { return (this.c == '"'); }
        }

        public unichar current_character { get { return this.c; } }


        private string query;
        private int current_pos = -1;
        private int next_pos = 0;

        private unichar c = 0;
        private CharStatus[] char_status;


        public Tokeniser(string query) {
            this.query = query;

            // Break up search string into individual words and/or
            // operators. Can't simply break on space or
            // non-alphanumeric chars since some languages don't use
            // spaces, so use ICU for its support for the Unicode UAX
            // #29 word boundary spec and dictionary-based breaking
            // for languages that do not use spaces for work breaks.

            this.char_status = new CharStatus[query.length + 1];

            var icu_err = Icu.ErrorCode.ZERO_ERROR;
            var icu_text = Icu.Text.open_utf8(null, this.query.data, ref icu_err);
            var word_breaker = Icu.BreakIterator.open(
                WORD, "en", null, -1, ref icu_err
            );
            word_breaker.set_utext(icu_text, ref icu_err);

            int32 prev_index = 0;
            var current_index = word_breaker.first();
            var status = 0;
            while (current_index != Icu.BreakIterator.DONE) {
                status = word_breaker.rule_status;
                if (!(status >= Icu.BreakIterator.WordBreak.NONE &&
                      status < Icu.BreakIterator.WordBreak.NONE_LIMIT)) {
                    for (int i = prev_index; i < current_index; i++) {
                        this.char_status[i] |= IN_WORD;
                    }
                    this.char_status[current_index] |= END_WORD;
                }

                prev_index = current_index;
                current_index = word_breaker.next();
            }

            consume_char();
        }

        public void consume_char() {
            var current_pos = this.next_pos;
            this.query.get_next_char(ref this.next_pos, out this.c);
            this.current_pos = current_pos;
        }

        public void skip_to_next() {
            while (this.has_next && !this.is_at_quote && !this.is_at_word) {
                consume_char();
            }
        }

        public string consume_word() {
            var start = this.current_pos;
            consume_char();
            while (this.has_next &&
                   this.c != OPERATOR_SEPARATOR &&
                   (this.c in CONTINUATION_CHARS ||
                    !(CharStatus.END_WORD in this.char_status[this.current_pos]))) {
                consume_char();
            }
            return this.query.slice(start, this.current_pos);
        }

        public string consume_quote() {
            consume_char(); // skip the leading quote
            var start = this.current_pos;
            var last_c = this.c;
            while (this.has_next && (this.c != '"' || last_c == '\\')) {
                consume_char();
            }
            var quote = this.query.slice(start, this.current_pos);
            consume_char(); // skip the trailing quote
            return quote;
        }

    }


    public Geary.SearchQuery.Strategy default_strategy { get; private set; }

    public Geary.AccountInformation account { get; private set; }

    // Has the folders to look for, if any
    private Geary.Account? folder_source;

    // Maps of localised operator names to those used in tokens
    private Gee.Map<string,string> operator_names =
            new Gee.HashMap<string,string>();

    // Maps of localised search operator names and values to their
    // internal forms
    private Gee.Map<string,FactoryContext> text_operators =
            new Gee.HashMap<string,FactoryContext>();
    private Gee.Map<string,FactoryContext> boolean_operators =
            new Gee.HashMap<string,FactoryContext>();
    private Gee.Set<string> search_op_to_me = new Gee.HashSet<string>();
    private Gee.Set<string> search_op_from_me = new Gee.HashSet<string>();


    public SearchExpressionFactory(Geary.SearchQuery.Strategy default_strategy,
                                   Geary.AccountInformation account,
                                   Geary.Account? folder_source = null) {
        this.default_strategy = default_strategy;
        this.account = account;
        this.folder_source = folder_source;
        construct_factories();
    }

    /** Returns a value for an operator, with quotes if needed. */
    public static string quote_value(string value) {
        bool needs_quotes = (value == "");
        int index = 0;
        unichar c = 0;
        while (value.get_next_char(ref index, out c)) {
            if (!c.isalnum() && "@._-+/".index_of_char(c) < 0) {
                needs_quotes = true;
            }
        }
        return needs_quotes
            ? "\"%s\"".printf(
                value.replace("\\", "\\\\").replace("\"", "\\\"")
            )
            : value;
    }

    /**
     * Replaces a token in a query, or adds one if it is null.
     *
     * If the replacement is null, the token is removed.
     */
    public string replace_token(string query,
                                SearchToken? token,
                                string? replacement) {
        if (token == null) {
            string existing = query.strip();
            return existing == ""
                ? replacement ?? ""
                : "%s %s".printf(existing, replacement ?? "").strip();
        }
        int start = token.start;
        int end = token.end;
        if (replacement == null) {
            // An operator for what isn't there any more makes no sense
            var tokens = tokenise(query);
            for (int i = 0; i < tokens.size; i++) {
                if (tokens[i].start == start) {
                    if (i > 0 && tokens[i - 1].kind == OR) {
                        start = tokens[i - 1].start;
                    } else if (i + 1 < tokens.size && tokens[i + 1].kind == OR) {
                        end = tokens[i + 1].end;
                    }
                    break;
                }
            }
        }
        string before = query.substring(0, start);
        string after = query.substring(end);
        if (replacement == null) {
            before = before.chomp();
            after = after.chug();
            if (before != "" && after != "") {
                before += " ";
            }
            return before + after;
        }
        return before + replacement + after;
    }

    /** Splits up a query without interpreting its operators. */
    public Gee.List<SearchToken> tokenise(string query) {
        var tokens = new Gee.ArrayList<SearchToken>();
        int pos = 0;
        while (pos < query.length) {
            int start = pos;
            bool is_negated = false;
            while (query[pos] == '-' && pos + 1 < query.length &&
                   !is_space(query, pos + 1)) {
                is_negated = true;
                pos++;
            }

            SearchToken? token = null;
            char c = query[pos];
            if (is_space(query, pos)) {
                skip_char(query, ref pos);
            } else if (c == '(' || c == '{') {
                pos++;
                token = new SearchToken(
                    c == '(' ? SearchToken.Kind.GROUP_START
                    : SearchToken.Kind.ANY_GROUP_START,
                    start, pos
                );
            } else if (c == ')' || c == '}') {
                pos++;
                token = new SearchToken(GROUP_END, start, pos);
            } else if (c == '"') {
                token = new SearchToken(TEXT, start, pos);
                token.value = read_quote(query, ref pos);
                token.is_quoted = true;
            } else {
                token = read_word(query, start, ref pos);
            }

            if (token != null) {
                token.end = pos;
                token.is_negated = is_negated;
                tokens.add(token);
            }
        }
        return tokens;
    }

    /**
     * Determines if an operator and its value can be searched for.
     *
     * Otherwise it is treated as if it were just text.
     */
    public bool is_supported(SearchToken token) {
        return (
            token.kind == OPERATOR &&
            token.value != "" &&
            !new_operator_terms(token).is_empty
        );
    }

    /** Constructs a search expression from the given query string. */
    public Gee.List<Geary.SearchQuery.Term> parse_query(string query) {
        int index = 0;
        var tokens = tokenise(query);
        var terms = new Gee.ArrayList<Geary.SearchQuery.Term>();
        while (index < tokens.size) {
            terms.add_all(parse_tokens(tokens, ref index, null, false));
            // At the end of a group that was never started
            index++;
        }
        return terms;
    }

    /**
     * Parses tokens up to the end of the current group.
     *
     * If an operator is given, it applies to all text.
     */
    private Gee.List<Geary.SearchQuery.Term>
        parse_tokens(Gee.List<SearchToken> tokens,
                     ref int index,
                     string? group_operator,
                     bool is_any) {
        // Each is a list of alternatives
        var units = new Gee.ArrayList<Gee.List<Geary.SearchQuery.Term>>();
        // Those that are not an alternative are not grouped, so that
        // the expression is as simple as possible
        var is_alternative = new Gee.ArrayList<bool>();
        bool is_or = is_any;
        while (index < tokens.size && tokens[index].kind != GROUP_END) {
            var token = tokens[index++];
            var terms = new Gee.ArrayList<Geary.SearchQuery.Term>();
            switch (token.kind) {
            case OR:
                is_or = true;
                continue;

            case GROUP_START:
            case ANY_GROUP_START:
                terms.add_all(
                    parse_tokens(
                        tokens, ref index, group_operator,
                        token.kind == ANY_GROUP_START
                    )
                );
                index++;
                break;

            case OPERATOR:
                if (token.value == "") {
                    // Still being typed
                    continue;
                }
                terms.add_all(new_operator_terms(token));
                if (terms.is_empty && !token.is_group) {
                    // The value must have been invalid
                    terms.add(
                        new_text_all_operator(
                            OPERATOR_TEMPLATE.printf(token.name, token.value),
                            false
                        )
                    );
                }
                break;

            default:
                if (group_operator != null) {
                    token.name = group_operator;
                    terms.add_all(new_operator_terms(token));
                } else {
                    terms.add_all(new_text_terms(token));
                }
                break;
            }

            if (terms.is_empty) {
                continue;
            }
            if (token.is_negated) {
                var term = to_single_term(terms, false);
                term.is_negated = !term.is_negated;
                terms.clear();
                terms.add(term);
            }
            if (is_or && !units.is_empty) {
                int last = units.size - 1;
                if (!is_alternative[last]) {
                    var first = to_single_term(units[last], false);
                    units[last].clear();
                    units[last].add(first);
                    is_alternative[last] = true;
                }
                units[last].add(to_single_term(terms, false));
            } else {
                units.add(terms);
                is_alternative.add(false);
            }
            is_or = is_any;
        }

        var expression = new Gee.ArrayList<Geary.SearchQuery.Term>();
        for (int i = 0; i < units.size; i++) {
            if (is_alternative[i]) {
                expression.add(to_single_term(units[i], true));
            } else {
                expression.add_all(units[i]);
            }
        }
        return expression;
    }

    private Geary.SearchQuery.Term
        to_single_term(Gee.List<Geary.SearchQuery.Term> terms,
                       bool is_disjunction) {
        return terms.size == 1
            ? terms[0]
            : new Geary.SearchQuery.GroupTerm(is_disjunction, terms);
    }

    private static bool is_space(string query, int pos) {
        return query.get_char(pos).isspace();
    }

    private static bool is_one_of(string query, int pos, string chars) {
        return chars.index_of_char(query[pos]) >= 0;
    }

    private static void skip_char(string query, ref int pos) {
        unichar c;
        query.get_next_char(ref pos, out c);
    }

    private static string read_quote(string query, ref int pos) {
        var quote = new GLib.StringBuilder();
        pos++;
        while (pos < query.length && query[pos] != '"') {
            if (query[pos] == '\\' && pos + 1 < query.length) {
                pos++;
            }
            int start = pos;
            skip_char(query, ref pos);
            quote.append(query.slice(start, pos));
        }
        if (pos < query.length) {
            pos++;
        }
        return quote.str;
    }

    private SearchToken read_word(string query, int start, ref int pos) {
        int word_start = pos;
        while (pos < query.length && !is_space(query, pos) &&
               !is_one_of(query, pos, "\"(){}")) {
            if (query[pos] == ':') {
                string? name = this.operator_names.get(
                    query.slice(word_start, pos).down()
                );
                if (name != null) {
                    pos++;
                    var token = new SearchToken(OPERATOR, start, pos);
                    token.name = name;
                    read_value(token, query, ref pos);
                    return token;
                }
            }
            skip_char(query, ref pos);
        }

        string word = query.slice(word_start, pos);
        if (word == "OR" && word_start == start) {
            return new SearchToken(OR, start, pos);
        }
        var token = new SearchToken(TEXT, start, pos);
        // This is what happens without it
        token.value = (word == "AND") ? "" : word;
        return token;
    }

    private static void read_value(SearchToken token, string query, ref int pos) {
        if (pos >= query.length) {
            return;
        }
        if (query[pos] == '"') {
            token.value = read_quote(query, ref pos);
            token.is_quoted = true;
        } else if (is_one_of(query, pos, "({")) {
            int start = pos;
            int depth = 0;
            do {
                if (query[pos] == '"') {
                    read_quote(query, ref pos);
                    continue;
                }
                if (is_one_of(query, pos, "({")) {
                    depth++;
                } else if (is_one_of(query, pos, ")}")) {
                    depth--;
                }
                skip_char(query, ref pos);
            } while (pos < query.length && depth > 0);
            token.value = query.slice(start, pos);
            token.is_group = true;
        } else {
            int start = pos;
            while (pos < query.length && !is_space(query, pos) &&
                   !is_one_of(query, pos, "\"){}")) {
                skip_char(query, ref pos);
            }
            token.value = query.slice(start, pos);
            while (token.value.has_suffix(",") || token.value.has_suffix(";")) {
                token.value = token.value.slice(0, -1);
            }
        }
    }

    /** Returns terms for words, which not all languages have spaces for. */
    private Gee.List<Geary.SearchQuery.Term> new_text_terms(SearchToken token) {
        var terms = new Gee.ArrayList<Geary.SearchQuery.Term>();
        if (token.is_quoted) {
            if (token.value.strip() != "") {
                terms.add(new_text_all_operator(token.value, true));
            }
            return terms;
        }
        var words = new Tokeniser(token.value);
        while (words.has_next) {
            if (words.is_at_word) {
                var word = words.consume_word();
                if (words.current_character == OPERATOR_SEPARATOR &&
                    words.has_next) {
                    // Not an operator, or it would be in another token
                    words.consume_char();
                    word = OPERATOR_TEMPLATE.printf(
                        word, words.is_at_word ? words.consume_word() : ""
                    );
                }
                terms.add(new_text_all_operator(word, false));
            } else {
                words.skip_to_next();
            }
        }
        return terms;
    }

    /** Returns terms for an operator, or none if its value is invalid. */
    private Gee.List<Geary.SearchQuery.Term>
        new_operator_terms(SearchToken token) {
        if (token.is_group) {
            int index = 1;
            var tokens = tokenise(token.value);
            return parse_tokens(
                tokens, ref index, token.name,
                tokens[0].kind == ANY_GROUP_START
            );
        }

        var terms = new Gee.ArrayList<Geary.SearchQuery.Term>();
        Geary.SearchQuery.Term? term = null;
        string value = token.value.strip();
        FactoryContext? context = this.text_operators[token.name];
        if (context == null && !token.is_quoted) {
            context = this.boolean_operators[
                OPERATOR_TEMPLATE.printf(token.name, value.down())
            ];
        }
        if (value == "") {
            // Nothing to look for
        } else if (context != null) {
            term = context.factory(value, token.is_quoted);
        } else {
            switch (token.name) {
            case "is":
                if (value.down() == "important") {
                    term = new_folder_term(value);
                }
                break;

            case "label":
            case "in":
                term = new_folder_term(value);
                break;

            case "before":
            case "after":
                GLib.DateTime? date = parse_date(value);
                if (date != null) {
                    term = new Geary.SearchQuery.EmailDateTerm(
                        token.name == "before"
                        ? Geary.SearchQuery.EmailDateTerm.Comparison.BEFORE
                        : Geary.SearchQuery.EmailDateTerm.Comparison.SINCE,
                        date
                    );
                }
                break;

            case "older_than":
            case "newer_than":
                GLib.DateTime? date = parse_age(value);
                if (date != null) {
                    term = new Geary.SearchQuery.EmailDateTerm(
                        token.name == "older_than"
                        ? Geary.SearchQuery.EmailDateTerm.Comparison.BEFORE
                        : Geary.SearchQuery.EmailDateTerm.Comparison.SINCE,
                        date
                    );
                }
                break;

            case "larger":
            case "smaller":
                int64 size = parse_size(value);
                if (size >= 0) {
                    term = new Geary.SearchQuery.EmailSizeTerm(
                        token.name == "larger", size
                    );
                }
                break;
            }
        }
        if (term != null) {
            terms.add(term);
        }
        return terms;
    }

    /** Parses a date as Gmail does, at the start of the day. */
    internal static GLib.DateTime? parse_date(string value) {
        int64 seconds = 0;
        if (value.length > 8 && int64.try_parse(value, out seconds, null, 10)) {
            return new GLib.DateTime.from_unix_local(seconds);
        }
        string[] parts = value.replace("/", "-").replace(".", "-").split("-");
        int[] numbers = {};
        foreach (string part in parts) {
            int number = 0;
            if (!int.try_parse(part, out number, null, 10) || number <= 0) {
                return null;
            }
            numbers += number;
        }
        if (numbers.length != 3) {
            return null;
        }
        if (parts[0].length == 4) {
            return new GLib.DateTime.local(
                numbers[0], numbers[1], numbers[2], 0, 0, 0
            );
        }
        if (parts[2].length == 4) {
            return new GLib.DateTime.local(
                numbers[2], numbers[0], numbers[1], 0, 0, 0
            );
        }
        return null;
    }

    /** Parses an age such as "2d", "3m" or "1y". */
    internal static GLib.DateTime? parse_age(string value) {
        int number = 0;
        if (value.length < 2 ||
            !int.try_parse(value.slice(0, -1), out number, null, 10) ||
            number <= 0 || number > 9999) {
            return null;
        }
        var now = new GLib.DateTime.now_local();
        // To the minute, so that repeating a search is the same query
        now = now.add_seconds(-now.get_seconds());
        switch (value[value.length - 1].tolower()) {
        case 'd':
            return now.add_days(-number);
        case 'w':
            return now.add_weeks(-number);
        case 'm':
            return now.add_months(-number);
        case 'y':
            return now.add_years(-number);
        default:
            return null;
        }
    }

    /** Parses a size in bytes such as "10M", returns -1 if invalid. */
    internal static int64 parse_size(string value) {
        string number = value.up();
        if (number.has_suffix("B")) {
            number = number.slice(0, -1);
        }
        int64 unit = 1;
        if (number.has_suffix("K")) {
            unit = 1024;
        } else if (number.has_suffix("M")) {
            unit = 1024 * 1024;
        } else if (number.has_suffix("G")) {
            unit = 1024 * 1024 * 1024;
        }
        if (unit != 1) {
            number = number.slice(0, -1);
        }
        double parsed = 0;
        if (number == "" ||
            !(number[0].isdigit() || number[0] == '.') ||
            !double.try_parse(number, out parsed)) {
            return -1;
        }
        return (int64) (parsed * unit);
    }

    /**
     * Returns a term for folders or labels with the given name.
     *
     * If there are none, the term doesn't match anything.
     */
    private Geary.SearchQuery.Term? new_folder_term(string name) {
        if (this.folder_source == null) {
            return null;
        }
        string key = name.casefold();
        Geary.Folder.SpecialUse use = NONE;
        switch (name.down()) {
        case "anywhere":
            return new Geary.SearchQuery.EmailFolderTerm.anywhere();

        case "unread":
            return new Geary.SearchQuery.EmailFlagTerm(Geary.EmailFlags.UNREAD);

        case "starred":
            return new Geary.SearchQuery.EmailFlagTerm(Geary.EmailFlags.FLAGGED);

        case "inbox":
            use = INBOX;
            break;
        case "sent":
            use = SENT;
            break;
        case "draft":
        case "drafts":
            use = DRAFTS;
            break;
        case "spam":
        case "junk":
            use = JUNK;
            break;
        case "trash":
            use = TRASH;
            break;
        case "important":
            use = IMPORTANT;
            break;
        case "archive":
            use = ARCHIVE;
            break;
        }

        // Gmail lets people write "work-big-project" for a label
        // called "Work/Big Project", since that needs no quotes
        var exact = new Gee.ArrayList<Geary.FolderPath>();
        var similar = new Gee.ArrayList<Geary.FolderPath>();
        var nested = new Gee.ArrayList<Geary.FolderPath>();
        foreach (var folder in this.folder_source.list_folders()) {
            if (folder.used_as == SEARCH || folder.used_as == OUTBOX) {
                continue;
            }
            string path = get_folder_search_name(folder).casefold();
            if ((use != NONE && folder.used_as == use) || path == key) {
                exact.add(folder.path);
            } else if (to_label_key(path) == to_label_key(key)) {
                similar.add(folder.path);
            } else if (folder.path.name.casefold() == key ||
                       (folder.used_as != NONE &&
                        Util.I18n.to_folder_display_name(folder).casefold() == key)) {
                nested.add(folder.path);
            }
        }
        return new Geary.SearchQuery.EmailFolderTerm(
            !exact.is_empty ? exact : (!similar.is_empty ? similar : nested)
        );
    }

    private static string to_label_key(string name) {
        return name.replace("/", "-").replace(" ", "-");
    }

    /** Returns the name to use for a folder with "in:" or "label:". */
    public static string get_folder_search_name(Geary.Folder folder) {
        return string.joinv("/", folder.path.as_array());
    }

    private inline Geary.SearchQuery.Strategy get_matching_strategy(bool is_quoted) {
        return (
            is_quoted
            ? Geary.SearchQuery.Strategy.EXACT
            : this.default_strategy
        );
    }

    private Gee.List<string> get_account_addresses() {
        Gee.List<Geary.RFC822.MailboxAddress>? mailboxes =
            this.account.sender_mailboxes;
        var addresses = new Gee.LinkedList<string>();
        if (mailboxes != null) {
            foreach (var mailbox in mailboxes) {
                addresses.add(mailbox.address);
            }
        }
        return addresses;
    }

    private void construct_factories() {
        // Maps of possibly translated search operator names and values
        // to English/internal names and values. We include the
        // English version anyway so that when translations provide a
        // localised version of the operator names but have not also
        // translated the user manual, the English version in the
        // manual still works.

        // Names
        ///////////////////////////////////////////////////////////

        foreach (string name in new string[] {
                "attachment", "bcc", "body", "cc", "from", "subject", "to",
                "is", "has", "in", "label", "before", "after",
                "older_than", "newer_than", "larger", "smaller"
            }) {
            this.operator_names.set(name, name);
        }
        for (int i = 0; i < SYNONYMS.length; i += 2) {
            this.operator_names.set(SYNONYMS[i], SYNONYMS[i + 1]);
        }

        // Text operators
        ///////////////////////////////////////////////////////////

        FactoryContext attachment_name = new FactoryContext(
            this.new_text_attachment_name_operator
        );
        this.text_operators.set("attachment", attachment_name);
        /// Translators: Can be typed in the search box like
        /// "attachment:file.txt" to find messages with attachments
        /// with a particular name.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        add_translated_name(C_("Search operator", "attachment"), "attachment");

        FactoryContext bcc = new FactoryContext(this.new_text_bcc_operator);
        this.text_operators.set("bcc", bcc);
        /// Translators: Can be typed in the search box like
        /// "bcc:johndoe@example.com" to find messages bcc'd to a
        /// particular person.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        add_translated_name(C_("Search operator", "bcc"), "bcc");

        FactoryContext body = new FactoryContext(this.new_text_body_operator);
        this.text_operators.set("body", body);
        /// Translators: Can be typed in the search box like
        /// "body:word" to find "word" only if it occurs in the body
        /// of a message.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        add_translated_name(C_("Search operator", "body"), "body");

        FactoryContext cc = new FactoryContext(this.new_text_cc_operator);
        this.text_operators.set("cc", cc);
        /// Translators: Can be typed in the search box like
        /// "cc:johndoe@example.com" to find messages cc'd to a
        /// particular person.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        add_translated_name(C_("Search operator", "cc"), "cc");

        FactoryContext from = new FactoryContext(this.new_text_from_operator);
        this.text_operators.set("from", from);
        /// Translators: Can be typed in the search box like
        /// "from:johndoe@example.com" to find messages from a
        /// particular sender.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        add_translated_name(C_("Search operator", "from"), "from");

        FactoryContext subject = new FactoryContext(
            this.new_text_subject_operator
        );
        this.text_operators.set("subject", subject);
        /// Translators: Can be typed in the search box like
        /// "subject:word" to find "word" only if it occurs in the
        /// subject of a message.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        add_translated_name(C_("Search operator", "subject"), "subject");

        FactoryContext to = new FactoryContext(this.new_text_to_operator);
        this.text_operators.set("to", to);
        /// Translators: Can be typed in the search box like
        /// "to:johndoe@example.com" to find messages received by a
        /// particular person.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        add_translated_name(C_("Search operator", "to"), "to");

        /// Translators: Can be typed in the search box after "to:",
        /// "cc:" and "bcc:" e.g.: "to:me". Matches conversations that
        /// are addressed to the user.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        this.search_op_to_me.add(
            C_("Search operator value - mail addressed to the user", "me")
        );
        this.search_op_to_me.add("me");

        /// Translators: Can be typed in the search box after "from:"
        /// i.e.: "from:me". Matches conversations were sent by the
        /// user.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        this.search_op_from_me.add(
            C_("Search operator value - mail sent by the user", "me")
        );
        this.search_op_from_me.add("me");

        // Boolean operators
        ///////////////////////////////////////////////////////////

        /// Translators: Can be typed in the search box like
        /// "is:unread" to find messages that are read, unread, or
        /// starred.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        string bool_is_name = C_("Search operator", "is");

        /// Translators: Can be typed in the search box after "is:"
        /// i.e.: "is:unread". Matches conversations that are flagged
        /// unread.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        string bool_is_unread_value = C_("'is:' search operator value", "unread");

        /// Translators: Can be typed in the search box after "is:"
        /// i.e.: "is:read". Matches conversations that are flagged as
        /// read.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        string bool_is_read_value = C_("'is:' search operator value", "read");

        /// Translators: Can be typed in the search box after "is:"
        /// i.e.: "is:starred". Matches conversations that are flagged
        /// as starred.
        ///
        /// The translated string must be a single word (use '-', '_'
        /// or similar to combine words into one), should be short,
        /// and also match the translation in "search.page" of the
        /// Geary User Guide.
        string bool_is_starred_value = C_("'is:' search operator value", "starred");

        FactoryContext is_unread = new FactoryContext(
            this.new_boolean_unread_operator
        );
        this.boolean_operators.set("is:unread", is_unread);
        this.boolean_operators.set(
            OPERATOR_TEMPLATE.printf(
                "is", bool_is_unread_value.down()
            ), is_unread
        );

        FactoryContext is_read = new FactoryContext(
            this.new_boolean_read_operator
        );
        this.boolean_operators.set("is:read", is_read);
        this.boolean_operators.set(
            OPERATOR_TEMPLATE.printf(
                "is", bool_is_read_value.down()
            ), is_read
        );

        FactoryContext is_starred = new FactoryContext(
            this.new_boolean_starred_operator
        );
        this.boolean_operators.set("is:starred", is_starred);
        this.boolean_operators.set("is:flagged", is_starred);
        this.boolean_operators.set(
            OPERATOR_TEMPLATE.printf(
                "is", bool_is_starred_value.down()
            ), is_starred
        );

        this.boolean_operators.set(
            OPERATOR_TEMPLATE.printf("has", ATTACHMENT_VALUE),
            new FactoryContext(this.new_boolean_attachment_operator)
        );

        add_translated_name(bool_is_name, "is");
    }

    private void add_translated_name(string translated, string name) {
        if (!this.operator_names.has_key(translated.down())) {
            this.operator_names.set(translated.down(), name);
        }
    }

    private Geary.SearchQuery.Term? new_text_all_operator(
        string value, bool is_quoted
    ) {
        return new Geary.SearchQuery.EmailTextTerm(
            ALL, get_matching_strategy(is_quoted), value
        );
    }

    private Geary.SearchQuery.Term? new_text_attachment_name_operator(
        string value, bool is_quoted
    ) {
        return new Geary.SearchQuery.EmailTextTerm(
            ATTACHMENT_NAME, get_matching_strategy(is_quoted), value
        );
    }

    private Geary.SearchQuery.Term? new_text_bcc_operator(
        string value, bool is_quoted
    ) {
        Geary.SearchQuery.Term? op = null;
        if (!is_quoted && value in this.search_op_to_me) {
            op = new Geary.SearchQuery.EmailTextTerm.disjunction(
                BCC, EXACT, get_account_addresses()
            );
        } else {
            op = new Geary.SearchQuery.EmailTextTerm(
                BCC, EXACT, value
            );
        }
        return op;
    }

    private Geary.SearchQuery.Term? new_text_body_operator(
        string value, bool is_quoted
    ) {
        return new Geary.SearchQuery.EmailTextTerm(
            BODY, get_matching_strategy(is_quoted), value
        );
    }

    private Geary.SearchQuery.Term? new_text_cc_operator(
        string value, bool is_quoted
    ) {
        Geary.SearchQuery.Term? op = null;
        if (!is_quoted && value in this.search_op_to_me) {
            op = new Geary.SearchQuery.EmailTextTerm.disjunction(
                CC, EXACT, get_account_addresses()
            );
        } else {
            op = new Geary.SearchQuery.EmailTextTerm(
                CC, get_matching_strategy(is_quoted), value
            );
        }
        return op;
    }

    private Geary.SearchQuery.Term? new_text_from_operator(
        string value, bool is_quoted
    ) {
        Geary.SearchQuery.Term? op = null;
        if (!is_quoted && value in this.search_op_from_me) {
            op = new Geary.SearchQuery.EmailTextTerm.disjunction(
                FROM, EXACT, get_account_addresses()
            );
        } else {
            op = new Geary.SearchQuery.EmailTextTerm(FROM, EXACT, value);
        }
        return op;
    }

    private Geary.SearchQuery.Term? new_text_subject_operator(
        string value, bool is_quoted
    ) {
        return new Geary.SearchQuery.EmailTextTerm(
            SUBJECT, get_matching_strategy(is_quoted), value
        );
    }

    private Geary.SearchQuery.Term? new_text_to_operator(
        string value, bool is_quoted
    ) {
        Geary.SearchQuery.Term? op = null;
        if (!is_quoted && value in this.search_op_to_me) {
            op = new Geary.SearchQuery.EmailTextTerm.disjunction(
                TO, EXACT, get_account_addresses()
            );
        } else {
            op = new Geary.SearchQuery.EmailTextTerm(
                TO, EXACT, value
            );
        }
        return op;
    }

    private Geary.SearchQuery.Term? new_boolean_unread_operator(
        string value, bool is_quoted
    ) {
        Geary.SearchQuery.Term? op = null;
        if (!is_quoted) {
            op = new Geary.SearchQuery.EmailFlagTerm(Geary.EmailFlags.UNREAD);
        }
        return op;
    }

    private Geary.SearchQuery.Term? new_boolean_read_operator(
        string value, bool is_quoted
    ) {
        Geary.SearchQuery.Term? op = null;
        if (!is_quoted) {
            op = new Geary.SearchQuery.EmailFlagTerm(Geary.EmailFlags.UNREAD);
            op.is_negated = true;
        }
        return op;
    }

    private Geary.SearchQuery.Term? new_boolean_starred_operator(
        string value, bool is_quoted
    ) {
        Geary.SearchQuery.Term? op = null;
        if (!is_quoted) {
            op = new Geary.SearchQuery.EmailFlagTerm(Geary.EmailFlags.FLAGGED);
        }
        return op;
    }

    private Geary.SearchQuery.Term? new_boolean_attachment_operator(
        string value, bool is_quoted
    ) {
        return new Geary.SearchQuery.EmailAttachmentTerm();
    }

}
