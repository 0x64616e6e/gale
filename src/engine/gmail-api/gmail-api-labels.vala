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
    }

    /** Prefix of Gmail's inbox category labels. */
    public const string CATEGORY_PREFIX = "CATEGORY_";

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

    /**
     * Returns the subset of labels that are significant for sync.
     *
     * These are the labels that determine a message's folders and
     * flags.
     */
    internal Gee.Set<string> significant(Gee.Collection<string> label_ids,
                                         Gee.Set<string> materialised) {
        var result = new Gee.HashSet<string>();
        foreach (string id in label_ids) {
            if (id in materialised || id == Label.UNREAD ||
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
