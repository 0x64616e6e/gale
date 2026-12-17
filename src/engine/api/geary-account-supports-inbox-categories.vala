/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Indicates an {@link Account} sorts email in its inbox into categories.
 *
 * Only some accounts implement this, so check for it with `account as
 * Geary.AccountSupport.InboxCategories`.
 */
public interface Geary.AccountSupport.InboxCategories : Geary.Account {

    /**
     * Returns a view of the inbox with only the given category.
     *
     * The same object is returned each time while the account is
     * open. Returns null if the inbox is not available yet.
     */
    public abstract InboxCategoryFolder?
        get_category_folder(InboxCategory category);

    /**
     * Returns the category of a number of email in one go.
     *
     * Each email has exactly one category, whether or not it is in
     * the inbox. Email that cannot have one, such as those in the
     * outbox, are not in the map.
     */
    public abstract async Gee.Map<EmailIdentifier,InboxCategory>
        get_email_categories(Gee.Collection<EmailIdentifier> ids,
                             GLib.Cancellable? cancellable = null)
        throws GLib.Error;

}
