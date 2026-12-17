/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Indicates an {@link Account} supports labelling email.
 *
 * Only some accounts implement this, so check for it with `account as
 * Geary.AccountSupport.Labels`. {@link App.Conversation.get_labels}
 * provides the labels of conversations that have been loaded by a
 * {@link App.ConversationMonitor} without further queries.
 */
public interface Geary.AccountSupport.Labels : Geary.Account {

    /**
     * Fired when the account's labels have changed.
     *
     * This is fired after labels have been added, removed, renamed or
     * re-coloured.
     */
    public signal void labels_changed();

    /**
     * Fired when the labels applied to email have changed.
     *
     * The map contains the new labels of each changed email, in the
     * same form as returned by {@link get_email_labels}. This may be
     * due to a local change or one found when syncing, and is not
     * fired for newly arrived email.
     */
    public signal void email_labels_changed(
        Gee.Map<EmailIdentifier,Gee.List<EmailLabel>> changed
    );

    /**
     * Returns the labels that may be offered to the user, by name.
     *
     * Only labels the user has created and not hidden are
     * included. These are available as soon as the account is open,
     * before it has been synchronised.
     */
    public abstract Gee.List<EmailLabel> list_labels();

    /**
     * Returns the label with the given id, if known.
     *
     * Unlike {@link list_labels}, this may return system labels.
     */
    public abstract EmailLabel? get_label(string id);

    /**
     * Returns the folder that contains the email with a label, if any.
     *
     * @see get_folder_label
     */
    public abstract Folder? get_label_folder(EmailLabel label);

    /**
     * Returns the label that email in a folder has in common, if any.
     *
     * This is null for folders that don't present a label, such as
     * search results. Like {@link get_label}, this may return system
     * labels.
     */
    public abstract EmailLabel? get_folder_label(Folder folder);

    /**
     * Returns the colours that may be used for labels.
     *
     * The service accepts only these colours.
     */
    public abstract Gee.List<EmailLabel.Color> list_label_colors();

    /**
     * Returns the labels of a number of email in one go.
     *
     * The labels of each email are a subset of {@link list_labels},
     * in the same order. Email without labels have an empty list, and
     * email that cannot have labels, such as those in the outbox, are
     * not in the map.
     */
    public abstract async Gee.Map<EmailIdentifier,Gee.List<EmailLabel>>
        get_email_labels(Gee.Collection<EmailIdentifier> ids,
                         GLib.Cancellable? cancellable = null)
        throws GLib.Error;

    /**
     * Adds and removes labels from a number of email in one go.
     *
     * The change is applied locally at once. If the service rejects
     * it, it is undone locally and an error is thrown. No folder
     * needs to be open.
     *
     * Returns an object that can be used to undo the change, or null
     * if nothing needed to change. Undoing restores the labels each
     * email had, so email that already had an added label keeps it.
     */
    public abstract async Revokable?
        change_email_labels(Gee.Collection<EmailIdentifier> ids,
                            Gee.Collection<EmailLabel>? to_add,
                            Gee.Collection<EmailLabel>? to_remove,
                            GLib.Cancellable? cancellable = null)
        throws GLib.Error;

    /**
     * Creates a new label.
     *
     * The name may contain `/` to nest it in another label. If given,
     * the colour must be from {@link list_label_colors}.
     *
     * @throws EngineError.ALREADY_EXISTS if there is already a label
     * with this name
     * @throws EngineError.BAD_PARAMETERS if the name is not valid
     */
    public abstract async EmailLabel
        create_label(string name,
                     EmailLabel.Color? color = null,
                     GLib.Cancellable? cancellable = null)
        throws GLib.Error;

    /**
     * Sets the colour of a user's label, or clears it if null.
     *
     * If given, the colour must be from {@link list_label_colors}.
     */
    public abstract async void
        set_label_color(EmailLabel label,
                        EmailLabel.Color? color,
                        GLib.Cancellable? cancellable = null)
        throws GLib.Error;

}
