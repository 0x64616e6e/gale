/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Something that can be done to a conversation directly from its row.
 *
 * @see View.row_action
 */
public enum ConversationList.RowAction {

    TOGGLE_READ,
    TOGGLE_STAR,
    ARCHIVE,
    TRASH,
    DELETE;


    /** Returns the actions possible in a folder, in order of display. */
    public static RowAction[] list_for_folder(Geary.Folder folder) {
        RowAction[] actions = {};
        Geary.Folder.SpecialUse use = folder.used_as;
        // Search results may be from any folder, but marking works for
        // these as well
        if ((folder is Geary.FolderSupport.Mark && use != OUTBOX) ||
            use == SEARCH) {
            actions += TOGGLE_READ;
            actions += TOGGLE_STAR;
        }
        // Archiving from the starred and important folders would only
        // remove the star or the marker
        if (folder is Geary.FolderSupport.Archive &&
            use != Geary.Folder.SpecialUse.ARCHIVE &&
            use != ALL_MAIL &&
            use != FLAGGED &&
            use != IMPORTANT) {
            actions += ARCHIVE;
        }
        if (Application.Controller.does_folder_support_trash(folder)) {
            actions += TRASH;
        } else if (folder is Geary.FolderSupport.Remove && use != SEARCH) {
            actions += DELETE;
        }
        return actions;
    }

    /** Returns the name of the icon for what would be done. */
    public unowned string get_icon_name(Geary.App.Conversation target) {
        switch (this) {
        case TOGGLE_READ:
            return target.is_unread()
                ? "mail-opened-symbolic" : "mail-unread-symbolic";
        case TOGGLE_STAR:
            return target.is_flagged()
                ? "starred-symbolic" : "non-starred-symbolic";
        case ARCHIVE:
            return "mail-archive-symbolic";
        case TRASH:
            return "user-trash-symbolic";
        default:
            return "edit-delete-symbolic";
        }
    }

    /** Returns a short description of what would be done. */
    public unowned string get_label(Geary.App.Conversation target) {
        switch (this) {
        case TOGGLE_READ:
            return target.is_unread()
                /// Translators: Tooltip of a button in the conversation list
                ? _("Mark as Read")
                /// Translators: Tooltip of a button in the conversation list
                : _("Mark as Unread");
        case TOGGLE_STAR:
            return target.is_flagged()
                /// Translators: Tooltip of a button in the conversation list
                ? _("Unstar")
                /// Translators: Tooltip of a button in the conversation list
                : _("Star");
        case ARCHIVE:
            /// Translators: Tooltip of a button in the conversation list
            return _("Archive");
        case TRASH:
            /// Translators: Tooltip of a button in the conversation list
            return _("Move to Trash");
        default:
            /// Translators: Tooltip of a button in the conversation list
            return _("Delete Permanently");
        }
    }

}
