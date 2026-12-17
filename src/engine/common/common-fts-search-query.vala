/*
 * Copyright © 2016 Software Freedom Conservancy Inc.
 * Copyright © 2019-2020 Michael Gratton <mike@vee.net>.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A search query implementation that provides full-text search.
 */
internal class Geary.FtsSearchQuery : Geary.SearchQuery {


    private const string EMAIL_TEXT_STEMMED_TERMS = "geary-stemmed-terms";


    // Excludes the column for flags, otherwise searching for "unread"
    // would find all unread email
    private const string ALL_COLUMNS =
        "body attachments subject from receivers cc bcc";

    // Glob patterns for what may be next to a word or email address.
    // An address may be the end of a longer one.
    private const string WORD_BOUNDARY = "[^a-z0-9]";
    private const string ADDRESS_BOUNDARY = "[^a-z0-9._+-]";


    // An SQL condition being constructed, and values for its parameters
    private class Conditions {

        public GLib.StringBuilder sql = new GLib.StringBuilder();
        public Gee.List<GLib.Variant> values = new Gee.ArrayList<GLib.Variant>();


        public void bind(Db.Statement stmt, ref int index) throws GLib.Error {
            foreach (var value in this.values) {
                if (value.is_of_type(GLib.VariantType.STRING)) {
                    stmt.bind_string(index++, value.get_string());
                } else {
                    stmt.bind_int64(index++, value.get_int64());
                }
            }
        }

    }


    internal bool has_stemmed_terms { get; private set; default = false; }

    private unowned SnowBall.Stemmer stemmer;


    public FtsSearchQuery(Gee.List<SearchQuery.Term> expression,
                          string raw,
                          SnowBall.Stemmer stemmer) {
        base(expression, raw);
        this.stemmer = stemmer;

        // Pre-stem search terms up front since the stemmed form is
        // needed in a few different places
        stem_terms(this.expression);
    }

    /**
     * Returns a statement that lists the ids of matching email.
     *
     * The ids of the folders in the query's folder terms must be
     * given, those that are missing are treated as being empty.
     */
    internal Db.Statement get_search_query(
        Db.Connection cx,
        string? search_ids_sql,
        string? excluded_folder_ids_sql,
        bool exclude_folderless,
        int limit,
        int offset,
        Gee.Map<FolderPath,int64?>? folder_ids = null
    ) throws GLib.Error {
        var sql = new GLib.StringBuilder();

        // Select distinct since messages may exist in more than one
        // folder.
        sql.append("""
                SELECT DISTINCT mt.id
                FROM MessageTable AS mt
                INDEXED BY MessageTableInternalDateTimeTIndex""");

        // If excluding folderless messages, an inner join on
        // MessageLocationTable will cause them to be excluded
        // automatically. Otherwise a left join always required to
        // exclude messages marked for deletion, even if there are no
        // folder exclusions.
        if (exclude_folderless) {
            sql.append("""
                INNER JOIN MessageLocationTable AS mlt ON mt.id = mlt.message_id""");
        } else {
            sql.append("""
                LEFT JOIN MessageLocationTable AS mlt ON mt.id = mlt.message_id""");
        }

        sql.append("""
                WHERE""");

        // Folder exclusions
        if (excluded_folder_ids_sql != null) {
            sql.append_printf(
                " mlt.folder_id NOT IN (%s) AND",
                excluded_folder_ids_sql
            );
        }

        // Search terms
        var conditions = new Conditions();
        if (!this.expression.is_empty) {
            add_terms(conditions, this.expression, false, folder_ids);
            sql.append_c(' ');
            sql.append(conditions.sql.str);
            sql.append(" AND");
        }

        // Email id exclusions
        if (!String.is_empty(search_ids_sql)) {
            sql.append_printf(" mt.id IN (%s) AND", search_ids_sql);
        }

        // Marked as deleted (but not folderless) exclusions
        sql.append(" mlt.remove_marker IN (0, null)");

        // Ordering
        sql.append("""
                ORDER BY mt.internaldate_time_t DESC""");

        // Limit exclusions
        if (limit > 0) {
            sql.append("""
                LIMIT ? OFFSET ?""");
        }

        Db.Statement stmt = cx.prepare(sql.str);
        int bind_index = 0;
        conditions.bind(stmt, ref bind_index);
        if (limit > 0) {
            stmt.bind_int(bind_index++, limit);
            stmt.bind_int(bind_index++, offset);
        }

        return stmt;
    }

    /**
     * Returns a statement that lists the words matched in some email.
     *
     * Returns null if the query is not looking for any.
     */
    internal Db.Statement? get_match_query(
        Db.Connection cx,
        string? search_ids_sql
    ) throws GLib.Error {
        var matches = new Gee.ArrayList<string>();
        add_highlights(matches, this.expression);
        if (matches.is_empty) {
            return null;
        }
        Db.Statement stmt = cx.prepare("""
            SELECT mst.rowid, geary_matches(MessageSearchTable)
            FROM MessageSearchTable as mst
            WHERE rowid IN (%s) AND MessageSearchTable MATCH ?
        """.printf(search_ids_sql));
        stmt.bind_string(0, string.joinv(" OR ", matches.to_array()));
        return stmt;
    }

    private void stem_terms(Gee.Collection<SearchQuery.Term> terms) {
        foreach (var term in terms) {
            var text = term as SearchQuery.EmailTextTerm;
            if (text != null && text.matching_strategy.is_stemming_enabled()) {
                stem_search_terms(text);
            }
            var group = term as SearchQuery.GroupTerm;
            if (group != null) {
                stem_terms(group.terms);
            }
        }
    }

    /**
     * Applies stemming for the given term to a specific term value.
     *
     * Prior experience with the Snowball stemmer indicates it is too
     * aggressive for our tastes when coupled with prefix-matching of
     * all unquoted terms. See
     * https://bugzilla.gnome.org/show_bug.cgi?id=713179 and
     * https://bugzilla.gnome.org/show_bug.cgi?id=720361
     *
     * This method is part of a larger strategy designed to dampen
     * that aggressiveness without losing the benefits of stemming
     * entirely: The database's FTS table uses no stemming, but
     * libstemmer is used to generate stemmed search terms.
     * Post-search processing is then to strip results which are too
     * "greedy" due to prefix-matching the stemmed variant.
     *
     * Some heuristics are in place simply to determine if stemming
     * should occur:
     *
     * # If stemming is unallowed, no stemming occurs.
     * # If the term is < min. term length for stemming, no stemming
     *   occurs.
     * # If the stemmer returns a stem that is the same as the
     *   original term, no stemming occurs.
     * # If the difference between the stemmed word and the original
     *   term is more than maximum allowed, no stemming occurs.  This
     *   works under the assumption that if the user has typed a long
     *   word, they do not want to "go back" to searching for a much
     *   shorter version of it.  (For example, "accountancies" stems
     *   to "account").
     *
     * Otherwise, the stem for the term is returned.
     */
    private void stem_search_terms(SearchQuery.EmailTextTerm text) {
        var stemmed_terms = new Gee.ArrayList<string?>();
        foreach (var term in text.terms) {
            int term_length = term.length;
            string? stemmed = null;
            if (term_length > text.matching_strategy.get_min_term_length_for_stemming()) {
                stemmed = this.stemmer.stem(term, term_length);
                if (String.is_empty(stemmed) ||
                    term == stemmed ||
                    term_length - stemmed.length >
                    text.matching_strategy.get_max_difference_term_stem_lengths()) {
                    stemmed = null;
                }
            }
            if (stemmed != null) {
                this.has_stemmed_terms = true;
                debug(@"Search term \"$term\" stemmed to \"$stemmed\"");
            } else {
                debug(@"Search term \"$term\" not stemmed");
            }
            stemmed_terms.add(stemmed);
        }
        text.set_data(EMAIL_TEXT_STEMMED_TERMS, stemmed_terms);
    }

    /** Adds a condition for all or any of some terms, in parentheses. */
    private void add_terms(Conditions conditions,
                           Gee.Collection<SearchQuery.Term> terms,
                           bool is_disjunction,
                           Gee.Map<FolderPath,int64?>? folder_ids) {
        unowned string separator = is_disjunction ? " OR " : " AND ";
        unowned GLib.StringBuilder sql = conditions.sql;
        sql.append_c('(');

        // Searching the index once for as many terms as possible is
        // much faster than doing it for each. Not for negated terms,
        // since NOT in FTS5 is a binary operator.
        var matches = new Gee.ArrayList<string>();
        var others = new Gee.ArrayList<SearchQuery.Term>();
        foreach (var term in terms) {
            string? match = term.is_negated ? null : get_index_match(term);
            if (match != null) {
                matches.add(match);
            } else {
                others.add(term);
            }
        }
        bool is_first = true;
        if (!matches.is_empty) {
            add_index_condition(
                conditions, string.joinv(separator, matches.to_array())
            );
            is_first = false;
        }
        foreach (var term in others) {
            if (!is_first) {
                sql.append(separator);
            }
            is_first = false;
            if (term.is_negated) {
                sql.append("NOT ");
            }
            add_term(conditions, term, folder_ids);
        }
        if (is_first) {
            // None, so for a disjunction there is nothing to match
            sql.append(is_disjunction ? "0" : "1");
        }

        sql.append_c(')');
    }

    /** Adds a condition for a term, ignoring if it is negated. */
    private void add_term(Conditions conditions,
                          SearchQuery.Term term,
                          Gee.Map<FolderPath,int64?>? folder_ids) {
        unowned GLib.StringBuilder sql = conditions.sql;
        if (term is SearchQuery.GroupTerm) {
            var group = (SearchQuery.GroupTerm) term;
            add_terms(
                conditions, group.terms, group.is_disjunction, folder_ids
            );
        } else if (term is SearchQuery.EmailTextTerm) {
            add_text_term(conditions, (SearchQuery.EmailTextTerm) term);
        } else if (term is SearchQuery.EmailDateTerm) {
            var date = (SearchQuery.EmailDateTerm) term;
            sql.append("(ifnull(mt.internaldate_time_t, 0) ");
            sql.append(date.comparison == BEFORE ? "<" : ">=");
            sql.append(" ?)");
            conditions.values.add(date.date.to_unix());
        } else if (term is SearchQuery.EmailSizeTerm) {
            var size = (SearchQuery.EmailSizeTerm) term;
            sql.append("(ifnull(mt.rfc822_size, 0) ");
            sql.append(size.is_larger ? ">" : "<");
            sql.append(" ?)");
            conditions.values.add(size.size);
        } else if (term is SearchQuery.EmailAttachmentTerm) {
            // Images in the body have an id for it to refer to them.
            // "none" is what old versions used for no file name.
            sql.append_printf(
                "(mt.id IN (SELECT message_id FROM MessageAttachmentTable " +
                "WHERE disposition = %d OR (content_id IS NULL AND " +
                "ifnull(filename, 'none') != 'none')))",
                Mime.DispositionType.ATTACHMENT
            );
        } else if (term is SearchQuery.EmailFolderTerm) {
            add_folder_term(
                conditions, (SearchQuery.EmailFolderTerm) term, folder_ids
            );
        } else {
            string? match = get_index_match(term);
            if (match != null) {
                add_index_condition(conditions, match);
            } else {
                warning("Unsupported search term: %s", term.to_string());
                sql.append("(0)");
            }
        }
    }

    private void add_folder_term(Conditions conditions,
                                 SearchQuery.EmailFolderTerm term,
                                 Gee.Map<FolderPath,int64?>? folder_ids) {
        if (term.is_anywhere) {
            conditions.sql.append("(1)");
            return;
        }
        string[] ids = {};
        foreach (var path in term.folders) {
            int64? id = folder_ids != null ? folder_ids.get(path) : null;
            if (id != null) {
                ids += id.to_string();
            }
        }
        conditions.sql.append_printf(
            "(mt.id IN (SELECT message_id FROM MessageLocationTable " +
            "WHERE folder_id IN (%s) AND remove_marker = 0))",
            string.joinv(",", ids)
        );
    }

    private void add_text_term(Conditions conditions,
                               SearchQuery.EmailTextTerm term) {
        unowned GLib.StringBuilder sql = conditions.sql;
        sql.append_c('(');
        bool is_first = true;

        string? match = get_text_match(term, false);
        if (match != null) {
            add_index_condition(conditions, match);
            is_first = false;
        }
        foreach (string value in term.terms) {
            if (needs_scan(term, value)) {
                if (!is_first) {
                    sql.append(" OR ");
                }
                is_first = false;
                add_scan_condition(conditions, term, value);
            }
        }
        if (is_first) {
            sql.append("0");
        }

        sql.append_c(')');
    }

    private void add_index_condition(Conditions conditions, string match) {
        conditions.sql.append(
            "mt.id IN (SELECT rowid FROM MessageSearchTable " +
            "WHERE MessageSearchTable MATCH ?)"
        );
        conditions.values.add(match);
    }

    /**
     * Adds a condition that looks at the text of all email.
     *
     * This is slower than using the index, but can find things that
     * are not in there.
     */
    private void add_scan_condition(Conditions conditions,
                                    SearchQuery.EmailTextTerm term,
                                    string value) {
        string[] columns = {};
        switch (term.target) {
        case ALL:
            foreach (string column in ALL_COLUMNS.split(" ")) {
                columns += "\"%s\"".printf(column);
            }
            break;
        case BODY:
            columns = { "body" };
            break;
        case SUBJECT:
            // Old versions did not index the subject of email added in
            // parts, but that in MessageTable may be encoded
            columns = { "mt.subject" };
            if (!can_use_index(term, value)) {
                columns += "subject";
            }
            break;
        case FROM:
            columns = { "mt.from_field" };
            break;
        case TO:
            // As for the index, all recipients
            columns = { "mt.to_field", "mt.cc", "mt.bcc" };
            break;
        case CC:
            columns = { "mt.cc" };
            break;
        case BCC:
            columns = { "mt.bcc" };
            break;
        case ATTACHMENT_NAME:
            // Any part of it, so that its extension can be used
            conditions.sql.append(
                "mt.id IN (SELECT message_id FROM MessageAttachmentTable " +
                "WHERE filename LIKE ? ESCAPE '\\')"
            );
            conditions.values.add(
                "%" + value
                .replace("\\", "\\\\")
                .replace("%", "\\%")
                .replace("_", "\\_") + "%"
            );
            return;
        }

        string pattern = to_glob(term, value);
        string[] direct = {};
        string[] indexed = {};
        foreach (string column in columns) {
            string condition =
                "(' ' || lower(ifnull(%s, '')) || ' ') GLOB ?".printf(column);
            if (column.has_prefix("mt.")) {
                direct += condition;
            } else {
                indexed += condition;
            }
            conditions.values.add(pattern);
        }
        if (indexed.length > 0) {
            direct += (
                "mt.id IN (SELECT rowid FROM MessageSearchTable WHERE %s)"
            ).printf(string.joinv(" OR ", indexed));
        }
        conditions.sql.append_printf("(%s)", string.joinv(" OR ", direct));
    }

    private static bool is_address_target(SearchQuery.EmailTextTerm term) {
        return (
            term.target == FROM ||
            term.target == TO ||
            term.target == CC ||
            term.target == BCC
        );
    }

    /**
     * Determines if the index can be used to look for some text.
     *
     * The tokeniser leaves out words ending with a digit, so looking
     * for "jane.2@" would also find "jane@", and looking for "2024"
     * nothing at all. It also has no notion of an address being more
     * than two words.
     */
    private static bool can_use_index(SearchQuery.EmailTextTerm term,
                                      string value) {
        if (is_address_target(term) && "@" in value && value.is_ascii()) {
            return false;
        }
        if (term.target == ATTACHMENT_NAME && value.is_ascii()) {
            return false;
        }
        return has_only_indexed_words(value);
    }

    private static bool has_only_indexed_words(string value) {
        bool has_words = false;
        bool is_left_out = false;
        int index = 0;
        unichar c;
        while (value.get_next_char(ref index, out c)) {
            if (c.isalnum()) {
                is_left_out = c.isdigit();
                has_words = true;
            } else if (is_left_out) {
                return false;
            }
        }
        return has_words && !is_left_out;
    }

    /** Determines if all text has to be looked at for some text. */
    private static bool needs_scan(SearchQuery.EmailTextTerm term,
                                   string value) {
        if (String.is_empty_or_whitespace(value)) {
            return false;
        }
        // The index has "example.com" as one word, so this is needed
        // to find it when looking for "example". Also see
        // add_scan_condition() about subjects.
        return (
            !can_use_index(term, value) ||
            ((is_address_target(term) || term.target == SUBJECT) &&
             value.is_ascii())
        );
    }

    /** Returns a pattern for text that is not part of a longer word. */
    private static string to_glob(SearchQuery.EmailTextTerm term,
                                  string value) {
        string stripped = value.strip().down();
        unowned string boundary = (
            is_address_target(term) && "@" in stripped
            ? ADDRESS_BOUNDARY
            : WORD_BOUNDARY
        );
        var glob = new GLib.StringBuilder("*");
        if (stripped.get_char(0).isalnum()) {
            glob.append(boundary);
        }
        int index = 0;
        unichar c = 0;
        while (stripped.get_next_char(ref index, out c)) {
            if (c == '*' || c == '?' || c == '[') {
                glob.append_c('[');
                glob.append_unichar(c);
                glob.append_c(']');
            } else if (c.isspace()) {
                // Might be a line break
                glob.append_c('?');
            } else if (c > 127 && c.toupper() != c) {
                // SQLite's lower() only does this for ASCII
                glob.append_c('[');
                glob.append_unichar(c);
                glob.append_unichar(c.toupper());
                glob.append_c(']');
            } else {
                glob.append_unichar(c);
            }
        }
        // Others match words starting with the value
        if (term.matching_strategy == EXACT &&
            stripped.get_char(
                stripped.index_of_nth_char(stripped.char_count() - 1)
            ).isalnum()) {
            glob.append(boundary);
        }
        glob.append_c('*');
        return glob.str;
    }

    /**
     * Returns a full text search expression for a term.
     *
     * Returns null if the index alone is not enough.
     */
    private string? get_index_match(SearchQuery.Term term) {
        var flag = term as SearchQuery.EmailFlagTerm;
        if (flag != null) {
            return "{flags} : %s".printf(quote_match(flag.value.serialise()));
        }
        var text = term as SearchQuery.EmailTextTerm;
        if (text != null) {
            foreach (string value in text.terms) {
                if (needs_scan(text, value)) {
                    return null;
                }
            }
            return get_text_match(text, false);
        }
        return null;
    }

    private string? get_text_match(SearchQuery.EmailTextTerm term,
                                   bool is_highlight) {
        unowned string columns = ALL_COLUMNS;
        switch (term.target) {
        case ALL:
            columns = ALL_COLUMNS;
            break;
        case TO:
            columns = "receivers";
            break;
        case CC:
            columns = "cc";
            break;
        case BCC:
            columns = "bcc";
            break;
        case FROM:
            columns = "from";
            break;
        case SUBJECT:
            columns = "subject";
            break;
        case BODY:
            columns = "body";
            break;
        case ATTACHMENT_NAME:
            columns = "attachments";
            break;
        }

        var matches = new Gee.ArrayList<string>();
        var stemmed_values = term.get_data<Gee.List<string?>>(
            EMAIL_TEXT_STEMMED_TERMS
        );
        for (int i = 0; i < term.terms.size; i++) {
            string value = term.terms[i];
            if (String.is_empty_or_whitespace(value) ||
                !(is_highlight || can_use_index(term, value))) {
                continue;
            }
            string quoted = quote_match(value);
            if (stemmed_values != null && stemmed_values[i] != null) {
                // Original is not a prefix match, stemmed is
                matches.add("{%s} : %s".printf(columns, quoted));
                quoted = quote_match(stemmed_values[i]) + "*";
            } else if (term.matching_strategy != EXACT) {
                // A regular match, do a suffix match
                quoted += "*";
            }
            // The columns apply to a single phrase only
            matches.add("{%s} : %s".printf(columns, quoted));
        }
        return matches.is_empty
            ? null
            : "(%s)".printf(string.joinv(" OR ", matches.to_array()));
    }

    private static string quote_match(string value) {
        return "\"%s\"".printf(value.replace("\"", "\"\""));
    }

    /** Adds expressions for the words that should be highlighted. */
    private void add_highlights(Gee.Collection<string> matches,
                                Gee.Collection<SearchQuery.Term> terms) {
        foreach (var term in terms) {
            if (term.is_negated) {
                continue;
            }
            var text = term as SearchQuery.EmailTextTerm;
            if (text != null && text.target != ATTACHMENT_NAME) {
                string? match = get_text_match(text, true);
                if (match != null) {
                    matches.add(match);
                }
            }
            var group = term as SearchQuery.GroupTerm;
            if (group != null) {
                add_highlights(matches, group.terms);
            }
        }
    }

}
