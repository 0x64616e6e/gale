/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A Gmail label, as returned by `users.labels.list`.
 */
internal class Geary.GmailApi.Label : BaseObject {

    public const string INBOX = "INBOX";
    public const string SENT = "SENT";
    public const string DRAFT = "DRAFT";
    public const string SPAM = "SPAM";
    public const string TRASH = "TRASH";
    public const string STARRED = "STARRED";
    public const string IMPORTANT = "IMPORTANT";
    public const string UNREAD = "UNREAD";

    /**
     * Pseudo label id used for the All Mail folder.
     *
     * Gmail has no All Mail label: a message is in All Mail if it is
     * in neither Spam nor Trash.
     */
    public const string ALL_MAIL = "$ALL_MAIL";

    /** The label's opaque id. */
    public string id { get; private set; }

    /** The label's display name, with `/` separating levels. */
    public string name { get; private set; }

    /** Determines if this is a system label. */
    public bool is_system { get; private set; }

    /** Determines if the label should be listed. */
    public bool is_hidden { get; private set; }

    /** Determines if the label should be shown next to messages. */
    public bool is_shown_on_email { get; internal set; default = true; }

    /** The label's colours, if it has any. */
    public EmailLabel.Color? color { get; internal set; default = null; }


    public Label(string id, string name, bool is_system, bool is_hidden) {
        this.id = id;
        this.name = name;
        this.is_system = is_system;
        this.is_hidden = is_hidden;
    }

    public Label.from_json(Json.Object obj) throws ApiError {
        if (!obj.has_member("id") || !obj.has_member("name")) {
            throw new ApiError.PARSE_ERROR("Label without id or name");
        }
        this(
            obj.get_string_member("id"),
            obj.get_string_member("name"),
            obj.has_member("type") && obj.get_string_member("type") == "system",
            obj.has_member("labelListVisibility") &&
            obj.get_string_member("labelListVisibility") == "labelHide"
        );
        this.is_shown_on_email = !(
            obj.has_member("messageListVisibility") &&
            obj.get_string_member("messageListVisibility") == "hide"
        );
        if (obj.has_member("color") &&
            obj.get_member("color").get_node_type() == Json.NodeType.OBJECT) {
            Json.Object color = obj.get_object_member("color");
            if (color.has_member("backgroundColor") &&
                color.has_member("textColor")) {
                this.color = new EmailLabel.Color(
                    color.get_string_member("backgroundColor"),
                    color.get_string_member("textColor")
                );
            }
        }
    }

    /** Prefix of Gmail's inbox category labels. */
    public const string CATEGORY_PREFIX = "CATEGORY_";

    public const string CATEGORY_SOCIAL = "CATEGORY_SOCIAL";
    public const string CATEGORY_PROMOTIONS = "CATEGORY_PROMOTIONS";
    public const string CATEGORY_UPDATES = "CATEGORY_UPDATES";
    public const string CATEGORY_FORUMS = "CATEGORY_FORUMS";

    /**
     * Determines if this is one of Gmail's inbox categories.
     *
     * Categories (Personal, Social, Promotions, Updates, Forums) tab
     * Gmail's inbox; they are not folders, so they are not listed.
     */
    public bool is_category {
        get { return this.is_system && this.id.has_prefix(CATEGORY_PREFIX); }
    }

    /**
     * Determines if this label is presented as a folder.
     *
     * Category, chat and other internal system labels are not
     * presented, and nor are user labels the user has hidden.
     * Important is presented.
     */
    public bool is_materialised() {
        if (this.is_category) {
            return false;
        }
        if (this.is_system) {
            return Labels.system_folder_name(this.id) != null;
        }
        return !this.is_hidden;
    }

    /**
     * Returns the folder path components for this label.
     *
     * System labels map to fixed names, user labels are split on
     * `/` so nested labels become nested folders.
     */
    public string[] to_path_components() {
        string? system = Labels.system_folder_name(this.id);
        if (system != null) {
            return { system };
        }
        string[] parts = {};
        foreach (string part in this.name.split("/")) {
            if (part != "") {
                parts += part;
            }
        }
        if (parts.length == 0) {
            parts += this.name;
        }
        return parts;
    }

}

/**
 * Mapping between Gmail labels and Geary concepts.
 */
namespace Geary.GmailApi.Labels {

    /** Returns the folder name for materialised system labels. */
    internal string? system_folder_name(string label_id) {
        switch (label_id) {
        case Label.INBOX:
            // Must be the canonical IMAP inbox name so ImapDB treats
            // it as the inbox
            return Imap.MailboxSpecifier.CANONICAL_INBOX_NAME;
        case Label.SENT:
            return "Sent";
        case Label.DRAFT:
            return "Drafts";
        case Label.SPAM:
            return "Spam";
        case Label.TRASH:
            return "Trash";
        case Label.STARRED:
            return "Starred";
        case Label.IMPORTANT:
            return "Important";
        case Label.ALL_MAIL:
            return "All Mail";
        default:
            return null;
        }
    }

    /** Returns the special use for a label id. */
    internal Geary.Folder.SpecialUse special_use_for(string label_id) {
        switch (label_id) {
        case Label.INBOX:
            return INBOX;
        case Label.SENT:
            return SENT;
        case Label.DRAFT:
            return DRAFTS;
        case Label.SPAM:
            return JUNK;
        case Label.TRASH:
            return TRASH;
        case Label.STARRED:
            return FLAGGED;
        case Label.IMPORTANT:
            return IMPORTANT;
        case Label.ALL_MAIL:
            return ALL_MAIL;
        default:
            return NONE;
        }
    }

    /**
     * Returns the ids of folders a message with the given labels is in.
     *
     * As in the Gmail web interface, messages in Spam or Trash are
     * only shown in those folders. Otherwise the result includes the
     * {@link Label.ALL_MAIL} pseudo-label and any of the message's
     * labels that are in `materialised`.
     */
    internal Gee.Set<string> folders_for(Gee.Collection<string> label_ids,
                                        Gee.Set<string> materialised) {
        var result = new Gee.HashSet<string>();
        foreach (string hidden_in in new string[] { Label.TRASH, Label.SPAM }) {
            if (hidden_in in label_ids) {
                if (hidden_in in materialised) {
                    result.add(hidden_in);
                }
                return result;
            }
        }
        foreach (string id in label_ids) {
            if (id in materialised) {
                result.add(id);
            }
        }
        if (Label.ALL_MAIL in materialised) {
            result.add(Label.ALL_MAIL);
        }
        return result;
    }

    /** The inbox categories that have a label, in order of precedence. */
    private const InboxCategory[] LABELLED_CATEGORIES = {
        SOCIAL, PROMOTIONS, UPDATES, FORUMS
    };

    /**
     * Returns the label for an inbox category.
     *
     * Returns null for the primary category: Gmail does have a
     * `CATEGORY_PERSONAL` label, but it is not on all messages shown
     * as primary.
     */
    internal string? label_for_category(InboxCategory category) {
        switch (category) {
        case SOCIAL:
            return Label.CATEGORY_SOCIAL;
        case PROMOTIONS:
            return Label.CATEGORY_PROMOTIONS;
        case UPDATES:
            return Label.CATEGORY_UPDATES;
        case FORUMS:
            return Label.CATEGORY_FORUMS;
        default:
            return null;
        }
    }

    /** Returns the category of a message with the given labels. */
    internal InboxCategory category_for(Gee.Collection<string> label_ids) {
        foreach (InboxCategory category in LABELLED_CATEGORIES) {
            if (label_for_category(category) in label_ids) {
                return category;
            }
        }
        return PRIMARY;
    }

    /**
     * Returns an SQL expression equivalent to {@link category_for}.
     *
     * The parameter is a column containing labels separated by
     * spaces. The value is that of the category as an integer.
     */
    internal string category_sql(string column) {
        var sql = new GLib.StringBuilder("(CASE");
        foreach (InboxCategory category in LABELLED_CATEGORIES) {
            sql.append_printf(
                " WHEN %s THEN %d",
                has_label_sql(column, label_for_category(category)),
                (int) category
            );
        }
        sql.append_printf(" ELSE %d END)", (int) InboxCategory.PRIMARY);
        return sql.str;
    }

    /** Returns an SQL condition for a label being in a column. */
    internal string has_label_sql(string column, string label_id) {
        return "instr(' ' || ifnull(%s, '') || ' ', ' %s ') > 0".printf(
            column, label_id.replace("'", "''")
        );
    }

    /** Determines if a message is in the given category of the inbox. */
    internal bool is_in_category(Gee.Collection<string> label_ids,
                                 InboxCategory category) {
        return (
            Label.INBOX in label_ids &&
            !(Label.TRASH in label_ids) &&
            !(Label.SPAM in label_ids) &&
            category_for(label_ids) == category
        );
    }

    /**
     * Returns the colours Gmail offers for labels.
     *
     * The API rejects any that are not in its fixed palette, these
     * are the combinations from it used by the web interface.
     */
    internal Gee.List<EmailLabel.Color> palette() {
        const string[] PALETTE = {
            "#e7e7e7", "#464646", "#b6cff5", "#0d3472",
            "#98d7e4", "#0d3b44", "#e3d7ff", "#3d188e",
            "#fbd3e0", "#711a36", "#f2b2a8", "#8a1c0a",
            "#c2c2c2", "#ffffff", "#4986e7", "#ffffff",
            "#2da2bb", "#ffffff", "#b99aff", "#ffffff",
            "#994a64", "#ffffff", "#f691b2", "#ffffff",
            "#ffc8af", "#7a2e0b", "#ffdeb5", "#7a4706",
            "#fbe983", "#594c05", "#fdedc1", "#684e07",
            "#b3efd3", "#0b4f30", "#a2dcc1", "#04502e",
            "#ff7537", "#ffffff", "#ffad46", "#ffffff",
            "#662e37", "#ebdbde", "#cca6ac", "#ffffff",
            "#42d692", "#094228", "#16a765", "#ffffff"
        };
        var colors = new Gee.ArrayList<EmailLabel.Color>();
        for (int i = 0; i < PALETTE.length; i += 2) {
            colors.add(new EmailLabel.Color(PALETTE[i], PALETTE[i + 1]));
        }
        return colors;
    }

    /**
     * Returns the subset of labels that are significant for sync.
     *
     * These are the labels that determine a message's folders, flags
     * and, for those given, its category.
     */
    internal Gee.Set<string> significant(Gee.Collection<string> label_ids,
                                         Gee.Set<string> materialised,
                                         Gee.Set<string> categories) {
        var result = new Gee.HashSet<string>();
        foreach (string id in label_ids) {
            if (id in materialised || id in categories || id == Label.UNREAD ||
                id == Label.STARRED || id == Label.DRAFT) {
                result.add(id);
            }
        }
        return result;
    }

    /** Returns Geary email flags for a message's labels. */
    internal Imap.EmailFlags flags_for(Gee.Collection<string> label_ids) {
        var flags = new Gee.ArrayList<Imap.MessageFlag>();
        if (!(Label.UNREAD in label_ids)) {
            flags.add(Imap.MessageFlag.SEEN);
        }
        if (Label.STARRED in label_ids) {
            flags.add(Imap.MessageFlag.FLAGGED);
        }
        if (Label.DRAFT in label_ids) {
            flags.add(Imap.MessageFlag.DRAFT);
        }
        return new Imap.EmailFlags(new Imap.MessageFlags(flags));
    }

    /**
     * Converts Geary flag changes to Gmail label changes.
     */
    internal void labels_for_flag_change(Geary.EmailFlags? to_add,
                                         Geary.EmailFlags? to_remove,
                                         Gee.Collection<string> add_labels,
                                         Gee.Collection<string> remove_labels) {
        if (to_add != null) {
            if (to_add.contains(Geary.EmailFlags.UNREAD)) {
                add_labels.add(Label.UNREAD);
            }
            if (to_add.contains(Geary.EmailFlags.FLAGGED)) {
                add_labels.add(Label.STARRED);
            }
        }
        if (to_remove != null) {
            if (to_remove.contains(Geary.EmailFlags.UNREAD)) {
                remove_labels.add(Label.UNREAD);
            }
            if (to_remove.contains(Geary.EmailFlags.FLAGGED)) {
                remove_labels.add(Label.STARRED);
            }
        }
    }

}
