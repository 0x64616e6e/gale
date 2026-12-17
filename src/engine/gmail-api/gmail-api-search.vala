/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Conversion of search queries to Gmail's search syntax.
 *
 * The text the user typed can't be sent as is, since it may have
 * translated operators, or some that Gmail does not know about.
 */
namespace Geary.GmailApi.Search {

    /** Returns the label presented by a folder, or null if unknown. */
    internal delegate Label? LabelForFolder(FolderPath path);

    /**
     * Returns a query string for `users.messages.list`.
     *
     * Returns null if there is no equivalent, or if nothing can match.
     */
    internal string? to_query(Gee.Collection<SearchQuery.Term> expression,
                              LabelForFolder label_for) {
        string[] parts = {};
        foreach (var term in expression) {
            if (is_unknown_exclusion(term, label_for)) {
                continue;
            }
            string? part = term_to_query(term, label_for);
            if (part == null) {
                return null;
            }
            parts += part;
        }
        return parts.length == 0 ? null : string.joinv(" ", parts);
    }

    /**
     * Determines if a term excludes labels that don't exist.
     *
     * That makes no difference, and is likely when searching several
     * accounts, since others may have the label.
     */
    private bool is_unknown_exclusion(SearchQuery.Term term,
                                      LabelForFolder label_for) {
        var folders = term as SearchQuery.EmailFolderTerm;
        return (
            folders != null &&
            folders.is_negated &&
            !folders.is_anywhere &&
            !Geary.traverse(folders.folders).any(
                (path) => label_for(path) != null
            )
        );
    }

    private string? term_to_query(SearchQuery.Term term,
                                  LabelForFolder label_for) {
        string[] parts = {};
        if (term is SearchQuery.GroupTerm) {
            var group = (SearchQuery.GroupTerm) term;
            foreach (var child in group.terms) {
                string? part = term_to_query(child, label_for);
                if (part == null) {
                    return null;
                }
                parts += part;
            }
            return combine(parts, group.is_disjunction, term.is_negated);
        }

        if (term is SearchQuery.EmailTextTerm) {
            var text = (SearchQuery.EmailTextTerm) term;
            string name = "";
            switch (text.target) {
            case TO:
                name = "to:";
                break;
            case CC:
                name = "cc:";
                break;
            case BCC:
                name = "bcc:";
                break;
            case FROM:
                name = "from:";
                break;
            case SUBJECT:
                name = "subject:";
                break;
            case ATTACHMENT_NAME:
                name = "filename:";
                break;
            case ALL:
            case BODY:
                // There's nothing for only the body
                break;
            }
            foreach (string value in text.terms) {
                string? quoted = quote(value);
                if (quoted != null) {
                    parts += name + quoted;
                }
            }
        } else if (term is SearchQuery.EmailFlagTerm) {
            var flag = ((SearchQuery.EmailFlagTerm) term).value;
            if (flag.equal_to(EmailFlags.UNREAD)) {
                parts += "is:unread";
            } else if (flag.equal_to(EmailFlags.FLAGGED)) {
                parts += "is:starred";
            }
        } else if (term is SearchQuery.EmailAttachmentTerm) {
            parts += "has:attachment";
        } else if (term is SearchQuery.EmailDateTerm) {
            var date = (SearchQuery.EmailDateTerm) term;
            int64 time = date.date.to_unix();
            // Seconds since the epoch, since dates are taken to be in
            // some other time zone
            parts += (
                date.comparison == BEFORE
                ? "before:" + time.to_string()
                : "after:" + (time - 1).to_string()
            );
        } else if (term is SearchQuery.EmailSizeTerm) {
            var size = (SearchQuery.EmailSizeTerm) term;
            parts += (
                (size.is_larger ? "larger:" : "smaller:") +
                size.size.to_string()
            );
        } else if (term is SearchQuery.EmailFolderTerm) {
            var folders = (SearchQuery.EmailFolderTerm) term;
            if (folders.is_anywhere) {
                parts += "in:anywhere";
            }
            foreach (var path in folders.folders) {
                Label? label = label_for(path);
                if (label != null) {
                    parts += label_to_query(label);
                }
            }
        }
        return parts.length == 0
            ? null
            : combine(parts, true, term.is_negated);
    }

    private string? combine(string[] parts,
                            bool is_disjunction,
                            bool is_negated) {
        if (parts.length == 0) {
            return null;
        }
        string combined = parts[0];
        if (parts.length > 1 || (is_negated && combined.has_prefix("-"))) {
            combined = (is_disjunction ? "{%s}" : "(%s)").printf(
                string.joinv(" ", parts)
            );
        }
        return is_negated ? "-" + combined : combined;
    }

    private string label_to_query(Label label) {
        switch (label.id) {
        case Label.ALL_MAIL:
            return "(-in:spam -in:trash)";
        case Label.INBOX:
            return "in:inbox";
        case Label.SENT:
            return "in:sent";
        case Label.DRAFT:
            return "in:drafts";
        case Label.SPAM:
            return "in:spam";
        case Label.TRASH:
            return "in:trash";
        case Label.STARRED:
            return "is:starred";
        case Label.IMPORTANT:
            return "is:important";
        default:
            return "label:" + (quote(label.name) ?? label.name);
        }
    }

    private string? quote(string value) {
        // Gmail has no way to escape quotes, but ignores punctuation
        string stripped = value.replace("\"", " ").strip();
        if (stripped == "") {
            return null;
        }
        // Not just if needed, so that "OR" isn't an operator
        return "\"" + stripped + "\"";
    }

}
