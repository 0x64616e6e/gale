/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A category of email in the inbox.
 *
 * @see AccountSupport.InboxCategories
 */
public enum Geary.InboxCategory {

    /** Email from people, and any not in another category. */
    PRIMARY,
    /** Email from social networks and media-sharing sites. */
    SOCIAL,
    /** Deals, offers and other marketing email. */
    PROMOTIONS,
    /** Notifications, confirmations, receipts, bills and statements. */
    UPDATES,
    /** Email from online groups, discussion boards and mailing lists. */
    FORUMS;


    /** Returns all categories, in the order to present them. */
    public static InboxCategory[] all() {
        return { PRIMARY, SOCIAL, PROMOTIONS, UPDATES, FORUMS };
    }

}

/**
 * A view of the email in an account's inbox that is in one category.
 *
 * This may be used in place of the inbox, for example as the base
 * folder for an {@link App.ConversationMonitor}. It supports the same
 * operations as the inbox, but is not listed by {@link
 * Account.list_folders} and the account does not fire signals for it.
 *
 * The {@link FolderProperties.email_unread} property of its
 * properties is kept up to date even when it is not open.
 *
 * @see AccountSupport.InboxCategories.get_category_folder
 */
public abstract class Geary.InboxCategoryFolder : Geary.Folder {

    /** The category this folder is showing. */
    public abstract InboxCategory category { get; }

    /** The inbox this folder is a view of. */
    public abstract Geary.Folder inbox { get; }


    /**
     * Returns the inbox for one of its categories, else the folder given.
     *
     * Use this where it only matters which folder is being shown, not
     * how much of it.
     */
    public static Geary.Folder? get_actual_folder(Geary.Folder? folder) {
        var category = folder as InboxCategoryFolder;
        return category != null ? category.inbox : folder;
    }

}
