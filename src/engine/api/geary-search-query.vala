/*
 * Copyright © 2016 Software Freedom Conservancy Inc.
 * Copyright © 2019-2020 Michael Gratton <mike@vee.met>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Specifies an expression for searching email in a search folder.
 *
 * New instances can be constructed via {@link
 * Account.new_search_query} and then passed to search methods on
 * {@link Account} or {@link App.SearchFolder}.
 *
 * Actual search queries are specified by the given {@link
 * expression}, which is a list of {@link Term}. The expression
 * denotes the conjunction of all given terms, that is, each term is
 * combined by a Boolean AND function. While the order of the terms is
 * not important, the expression should attempt to reflect the
 * free-text search query it was built from (if any). Terms can be
 * combined in other ways with a {@link GroupTerm}.
 *
 * @see Account.new_search_query
 * @see Account.local_search_async
 * @see Account.get_search_matches_async
 * @see App.SearchFolder.update_query
 */

public abstract class Geary.SearchQuery : BaseObject {


    /**
     * An advisory parameter regarding search quality, scope, and breadth.
     *
     * The Engine can perform searches based on (unspecified, uncontracted) textual variations of
     * a query's search terms.  Some of those variations may produce undesirable results due to
     * "greedy" matching of terms.  The Strategy parameter allows for an advisory to the Engine
     * about how to use those textual variants, if any at all.
     *
     * This may be respected or ignored by the Engine.  In particular, there's no guarantee it will
     * have any effect on server search.
     */
    public enum Strategy {
        /**
         * Only return exact matches, perform no searches for textual variants.
         *
         * Note that Geary's search syntax does prefix-matching for unquoted strings.  EXACT means
         * exact ''prefix-''matching in this case.
         */
        EXACT,
        /**
         * Allow for searching for a small set of textual variants and small differences in search
         * terms.  This is a good default.
         */
        CONSERVATIVE,
        /**
         * Allow for searching for a broad set of textual variants and larger differences in
         * search terms.
         */
        AGGRESSIVE,
        /**
         * Search for all textual variants, i.e. "the sky's the limit."
         */
        HORIZON;


        /** Determines if stemming may be used for an operator. */
        internal bool is_stemming_enabled() {
            return this != EXACT;
        }

        /**
         * The minimum term length before stemming is allowed.
         *
         * This prevents short words that might be stemmed from being stemmed.
         */
        internal int get_min_term_length_for_stemming() {
            var min = 0;
            switch (this) {
            case EXACT:
                min = int.MAX;
                break;
            case CONSERVATIVE:
                min = 6;
                break;
            case AGGRESSIVE:
                min = 4;
                break;
            case HORIZON:
                min = 0;
                break;
            }
            return min;
        }

        /**
         * Maximum difference in lengths between term and stemmed variant.
         *
         * This prevents long words from being stemmed to much shorter
         * words (which creates opportunities for greedy matching).
         */
        internal int get_max_difference_term_stem_lengths() {
            var max = 0;
            switch (this) {
            case EXACT:
                max = 0;
                break;
            case CONSERVATIVE:
                max = 2;
                break;
            case AGGRESSIVE:
                max = 4;
                break;
            case HORIZON:
                max =int.MAX;
                break;
            }
            return max;
        }

    }


    /**
     * Parent class for terms that make up a search query's expression.
     *
     * @see SearchQuery.expression
     */
    public abstract class Term : BaseObject {

        /** Determines opposite of the term is matched. */
        public bool is_negated { get; set; default = false; }

        /** Determines if this term is equal to another. */
        public virtual bool equal_to(Term other) {
            return (
                this.is_negated == other.is_negated &&
                this.get_type() == other.get_type()
            );
        }

        /** Returns a string representation, for debugging. */
        public abstract string to_string();

    }

    /**
     * A term that matches text properties of an email.
     */
    public class EmailTextTerm : Term {


        /**
         * Supported text email properties that can be queried.
         *
         * @see EmailTextTerm
         */
        public enum Property {
            /** Search for a term in all supported properties. */
            ALL,

            /** Search for a term in the To field. */
            TO,

            /** Search for a term in the Cc field. */
            CC,

            /** Search for a term in the Bcc field. */
            BCC,

            /** Search for a term in the From field. */
            FROM,

            /** Search for a term in the email subject. */
            SUBJECT,

            /** Search for a term in the email body. */
            BODY,

            /** Search for a term in email attachment names. */
            ATTACHMENT_NAME;
        }


        /** The email property this term applies to. */
        public Property target { get; private set; }

        /** The strategy used for matching the given terms. */
        public Strategy matching_strategy { get; private set; }

        /**
         * The strings to match against the given target.
         *
         * If more than one term is given, they are treated as the
         * disjunction of all, that is they are combined using the
         * Boolean OR function.
         */
        public Gee.List<string> terms {
            get; private set; default = new Gee.ArrayList<string>();
        }


        public EmailTextTerm(Property target,
                             Strategy matching_strategy,
                             string term) {
            this.target = target;
            this.matching_strategy = matching_strategy;
            this.terms.add(term);
        }

        public EmailTextTerm.disjunction(Property target,
                                         Strategy matching_strategy,
                                         Gee.List<string> terms) {
            this.target = target;
            this.matching_strategy = matching_strategy;
            this.terms.add_all(terms);
        }

        public override bool equal_to(Term other) {
            if (this == other) {
                return true;
            }
            if (!base.equal_to(other)) {
                return false;
            }
            var text = (EmailTextTerm) other;
            if (this.target != text.target ||
                this.matching_strategy != text.matching_strategy ||
                this.terms.size != text.terms.size) {
                return false;
            }
            for (int i = 0; i < this.terms.size; i++) {
                if (this.terms[i] != text.terms[i]) {
                    return false;
                }
            }
            return true;
        }

        public override string to_string() {
            var builder = new GLib.StringBuilder();
            if (this.is_negated) {
                builder.append_c('!');
            }

            builder.append(
                ObjectUtils.to_enum_nick(
                    typeof(Property), this.target).up()
            );
            builder.append_c(':');
            builder.append(
                ObjectUtils.to_enum_nick(
                    typeof(Strategy), this.matching_strategy
                ).up()
            );
            builder.append_c('(');

            var iter = this.terms.iterator();
            if (iter.next()) {
                builder.append(iter.get().to_string());
            }
            while (iter.next()) {
                builder.append_c(',');
                builder.append(iter.get().to_string());
            }
            builder.append_c(')');
            return builder.str;
        }

    }


    /**
     * A term that matches a given flag in an email.
     */
    public class EmailFlagTerm : Term {


        public NamedFlag value { get; private set; }


        public EmailFlagTerm(NamedFlag value) {
            this.value = value;
        }

        public override bool equal_to(Term other) {
            if (this == other) {
                return true;
            }
            if (!base.equal_to(other)) {
                return false;
            }
            return this.value.equal_to(((EmailFlagTerm) other).value);
        }

        public override string to_string() {
            return "%s(%s)".printf(
                this.is_negated ? "!" : "",
                this.value.to_string()
            );
        }

    }


    /**
     * A term that matches email with at least one attachment.
     *
     * Images shown as part of the body do not count as attachments.
     */
    public class EmailAttachmentTerm : Term {


        public override string to_string() {
            return "%sATTACHMENT".printf(this.is_negated ? "!" : "");
        }

    }


    /**
     * A term that matches when an email was received.
     */
    public class EmailDateTerm : Term {


        /** Specifies how an email's date is compared. */
        public enum Comparison {
            /** Received before the date, not including it. */
            BEFORE,

            /** Received on the date or later. */
            SINCE;
        }


        /** Specifies how an email's date is compared. */
        public Comparison comparison { get; private set; }

        /** The date to compare with. */
        public GLib.DateTime date { get; private set; }


        public EmailDateTerm(Comparison comparison, GLib.DateTime date) {
            this.comparison = comparison;
            this.date = date;
        }

        public override bool equal_to(Term other) {
            if (this == other) {
                return true;
            }
            if (!base.equal_to(other)) {
                return false;
            }
            var date = (EmailDateTerm) other;
            return (
                this.comparison == date.comparison &&
                this.date.equal(date.date)
            );
        }

        public override string to_string() {
            return "%s%s(%s)".printf(
                this.is_negated ? "!" : "",
                ObjectUtils.to_enum_nick(
                    typeof(Comparison), this.comparison
                ).up(),
                this.date.format_iso8601()
            );
        }

    }


    /**
     * A term that matches the size of an email.
     */
    public class EmailSizeTerm : Term {


        /** If true matches larger email, else matches smaller. */
        public bool is_larger { get; private set; }

        /** The size to compare with, in bytes. */
        public int64 size { get; private set; }


        public EmailSizeTerm(bool is_larger, int64 size) {
            this.is_larger = is_larger;
            this.size = size;
        }

        public override bool equal_to(Term other) {
            if (this == other) {
                return true;
            }
            if (!base.equal_to(other)) {
                return false;
            }
            var size = (EmailSizeTerm) other;
            return this.is_larger == size.is_larger && this.size == size.size;
        }

        public override string to_string() {
            return "%s%s(%s)".printf(
                this.is_negated ? "!" : "",
                this.is_larger ? "LARGER" : "SMALLER",
                this.size.to_string()
            );
        }

    }


    /**
     * A term that matches the folders, including labels, email is in.
     *
     * Folders that a search would otherwise leave out, such as the
     * trash, are searched if there is a term for them.
     */
    public class EmailFolderTerm : Term {


        /**
         * The folders to match.
         *
         * If more than one, email in any of them is matched. If
         * empty, nothing is, unless {@link is_anywhere} is true.
         */
        public Gee.Set<FolderPath> folders {
            get; private set; default = new Gee.HashSet<FolderPath>();
        }

        /**
         * Determines if email in any folder at all is matched.
         */
        public bool is_anywhere { get; private set; default = false; }


        public EmailFolderTerm(Gee.Collection<FolderPath> folders) {
            this.folders.add_all(folders);
        }

        public EmailFolderTerm.anywhere() {
            this.is_anywhere = true;
        }

        public override bool equal_to(Term other) {
            if (this == other) {
                return true;
            }
            if (!base.equal_to(other)) {
                return false;
            }
            var folder = (EmailFolderTerm) other;
            return (
                this.is_anywhere == folder.is_anywhere &&
                this.folders.size == folder.folders.size &&
                this.folders.contains_all(folder.folders)
            );
        }

        public override string to_string() {
            var names = new GLib.StringBuilder();
            foreach (var path in this.folders) {
                if (names.len > 0) {
                    names.append_c(',');
                }
                names.append(path.to_string());
            }
            return "%sFOLDER(%s)".printf(
                this.is_negated ? "!" : "",
                this.is_anywhere ? "*" : names.str
            );
        }

    }


    /**
     * A term that combines others.
     */
    public class GroupTerm : Term {


        /**
         * Determines how the terms are combined.
         *
         * If true, at least one must match, otherwise all must.
         */
        public bool is_disjunction { get; private set; }

        /** The terms being combined. */
        public Gee.List<Term> terms {
            get; private set; default = new Gee.ArrayList<Term>();
        }


        public GroupTerm(bool is_disjunction, Gee.Collection<Term> terms) {
            this.is_disjunction = is_disjunction;
            this.terms.add_all(terms);
        }

        public override bool equal_to(Term other) {
            if (this == other) {
                return true;
            }
            if (!base.equal_to(other)) {
                return false;
            }
            var group = (GroupTerm) other;
            if (this.is_disjunction != group.is_disjunction ||
                this.terms.size != group.terms.size) {
                return false;
            }
            for (int i = 0; i < this.terms.size; i++) {
                if (!this.terms[i].equal_to(group.terms[i])) {
                    return false;
                }
            }
            return true;
        }

        public override string to_string() {
            var builder = new GLib.StringBuilder();
            builder.append(this.is_negated ? "!" : "");
            builder.append(this.is_disjunction ? "ANY(" : "EVERY(");
            for (int i = 0; i < this.terms.size; i++) {
                if (i > 0) {
                    builder.append_c(',');
                }
                builder.append(this.terms[i].to_string());
            }
            builder.append_c(')');
            return builder.str;
        }

    }


    /**
     * A read-only list of search terms to be evaluated.
     *
     * Each given term is used in a conjunction, that is combined
     * using a Boolean `AND` operator.
     */
    public Gee.List<Term> expression { get; private set; }
    private Gee.List<Term> _rw_expression = new Gee.ArrayList<Term>();

    /**
     * The original search text, if any.
     *
     * This is used mostly for debugging.
     */
    public string raw { get; private set; }


    protected SearchQuery(Gee.Collection<Term> expression,
                          string raw) {
        this._rw_expression.add_all(expression);
        this.expression = this._rw_expression.read_only_view;
        this.raw = raw;
    }

    /** Determines if this query's expression is equal to another's. */
    public bool equal_to(SearchQuery other) {
        if (this == other) {
            return true;
        }
        if (this.expression.size != other.expression.size) {
            return false;
        }
        for (int i = 0; i < this.expression.size; i++) {
            if (!this.expression[i].equal_to(other.expression[i])) {
                return false;
            }
        }
        return true;
    }

    /** Returns all folder terms in the query, including in groups. */
    internal Gee.List<EmailFolderTerm> get_folder_terms(bool include_negated) {
        var found = new Gee.ArrayList<EmailFolderTerm>();
        add_folder_terms(this.expression, include_negated, found);
        return found;
    }

    private void add_folder_terms(Gee.Collection<Term> terms,
                                  bool include_negated,
                                  Gee.Collection<EmailFolderTerm> found) {
        foreach (var term in terms) {
            if (term.is_negated && !include_negated) {
                continue;
            }
            if (term is EmailFolderTerm) {
                found.add((EmailFolderTerm) term);
            } else if (term is GroupTerm) {
                add_folder_terms(
                    ((GroupTerm) term).terms, include_negated, found
                );
            }
        }
    }

    /** Returns a string representation of this query, for debugging. */
    public string to_string() {
        var builder = new GLib.StringBuilder();
        builder.append_printf("\"%s\": ", this.raw);

        var iter = this.expression.iterator();
        if (iter.next()) {
            builder.append(iter.get().to_string());
        }
        while (iter.next()) {
            builder.append_c(',');
            builder.append(iter.get().to_string());
        }
        return builder.str;
    }

}
