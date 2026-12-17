/*
 * Copyright 2018-2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * A simple dialog that allows adding/editing Mailboxes (e.g. when configuring
 * sender addresses).
 */
[GtkTemplate (ui = "/org/gnome/Geary/accounts-mailbox-editor-dialog.ui")]
internal class Accounts.MailboxEditorDialog : Adw.Dialog {


    [GtkChild] private unowned Gtk.Button apply_button;
    [GtkChild] private unowned Adw.EntryRow name_row;
    [GtkChild] private unowned Adw.EntryRow address_row;
    [GtkChild] private unowned Adw.PreferencesGroup remove_group;

    private Geary.RFC822.MailboxAddress? original = null;


    // Must not be a construct property, the value from the template would
    // be overwritten by the default value then
    public Components.ValidatorGroup validators { get; set; }


    /** Fired when the user has added or changed the address. */
    public signal void apply(Geary.RFC822.MailboxAddress mailbox);

    /** Fired when the user wants to remove the address. */
    public signal void remove_address();


    static construct {
        typeof(Components.ValidatorGroup).ensure();
        typeof(Components.EmailValidator).ensure();
    }


    /**
     * Creates a MailboxEditorDialog for creating a new mailbox.
     * @param display_name A suggestion for the name
     */
    public MailboxEditorDialog.for_new(string? display_name) {
        // Translators: Dialog title for adding a sender address to an
        // account
        this.title = _("Add Address");
        this.apply_button.label = _("_Add");
        this.name_row.text = display_name ?? "";
        this.focus_widget = this.address_row;
    }

    public MailboxEditorDialog.for_existing(Geary.RFC822.MailboxAddress mailbox,
                                            bool can_remove) {
        // Translators: Dialog title for editing a sender address of an
        // account
        this.title = _("Edit Address");
        this.original = mailbox;
        this.name_row.text = mailbox.name ?? "";
        this.address_row.text = mailbox.address;
        this.remove_group.visible = can_remove;
        update_apply_button();
    }

    private void update_apply_button() {
        bool has_changed = (
            this.original == null ||
            this.name_row.text.strip() != (this.original.name ?? "") ||
            this.address_row.text.strip() != this.original.address
        );
        this.apply_button.sensitive = (
            has_changed && this.validators.is_valid()
        );
    }

    [GtkCallback]
    private void on_name_changed() {
        update_apply_button();
    }

    [GtkCallback]
    private void on_validators_changed() {
        update_apply_button();
    }

    [GtkCallback]
    private void on_apply_clicked() {
        apply(
            new Geary.RFC822.MailboxAddress(
                this.name_row.text.strip(), this.address_row.text.strip()
            )
        );
        close();
    }

    [GtkCallback]
    private void on_cancel_clicked() {
        close();
    }

    [GtkCallback]
    private void on_remove_activated() {
        remove_address();
        close();
    }

}
