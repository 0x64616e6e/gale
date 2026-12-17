/*
 * Copyright © 2017 Software Freedom Conservancy Inc.
 * Copyright © 2021 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A container of conversation-related actions.
 */
[GtkTemplate (ui = "/io/github/dragosboca/Gale/components-conversation-actions.ui")]
public class Components.ConversationActions : Gtk.Box {

    public bool show_conversation_actions {
        get { return this.action_buttons.visible; }
        set {
            if (this.action_buttons.visible == value)
                return;
            this.action_buttons.visible = value;
            notify_property("show-conversation-actions");
        }
    }

    public bool show_response_actions {
        get { return this.response_buttons.visible; }
        set {
            if (this.response_buttons.visible == value)
                return;
            this.response_buttons.visible = value;
            notify_property("show-response-actions");
        }
    }

    /**
     * Determines if response actions other than reply are shown.
     *
     * These are also in the menu.
     */
    public bool show_other_responses { get; set; default = true; }

    /** Determines if the menu with the less used actions is shown. */
    public bool show_menu {
        get { return this.mark_message_button.visible; }
        set {
            if (this.mark_message_button.visible == value)
                return;
            this.mark_message_button.visible = value;
            notify_property("show-menu");
        }
    }

    /**
     * Copies or moves conversations to another folder.
     *
     * If the account supports labels, this can only move them.
     */
    public FolderPopover copy_move_popover { get; private set; }

    /** Changes labels, if supported by the account. */
    public LabelPopover label_popover {
        get; private set; default = new LabelPopover();
    }

    public int selected_conversations { get; set; }

    private Gale.Account _account;
    public Gale.Account account {
        get {
            return this._account;
        }
        set {
            this._account = value;
            update_popovers();
            this.update_conversation_buttons();
        }
    }

    [GtkChild] private unowned Gtk.Box response_buttons { get; }
    [GtkChild] private unowned Gtk.Button reply_all_button;
    [GtkChild] private unowned Gtk.Button forward_button;

    [GtkChild] private unowned Gtk.MenuButton mark_message_button { get; }
    [GtkChild] private unowned Gtk.MenuButton copy_message_button { get;  }
    [GtkChild] private unowned Gtk.MenuButton move_message_button;

    [GtkChild] private unowned Gtk.Box action_buttons;
    [GtkChild] private unowned Gtk.Button archive_button;
    [GtkChild] private unowned Gtk.Button trash_delete_button;

    private bool show_trash_button = true;

    static construct {
        set_css_name("components-conversation-actions");
    }

    // GObject style construction to support loading via GTK Builder files
    construct {
        // Assemble the mark menus
        Gtk.Builder menu_builder = new Gtk.Builder.from_resource(
            "/io/github/dragosboca/Gale/components-menu-conversation.ui"
        );
        GLib.MenuModel mark_menu = (MenuModel) menu_builder.get_object(
            "mark_message_menu"
        );

        this.notify["selected-conversations"].connect(() => update_conversation_buttons());
        this.notify["service-provider"].connect(() => update_conversation_buttons());
        this.mark_message_button.menu_model = mark_menu;

        this.bind_property(
            "show-other-responses", this.reply_all_button, "visible", SYNC_CREATE
        );
        this.bind_property(
            "show-other-responses", this.forward_button, "visible", SYNC_CREATE
        );

        update_conversation_buttons();
    }

    public void init(Application.Configuration config) {
        this.copy_move_popover = new FolderPopover(config);
        this.bind_property(
            "account", this.copy_move_popover,
            "account", BindingFlags.SYNC_CREATE
        );
        update_popovers();

        // With both groups shown, they go to opposite ends
        this.action_buttons.hexpand = (
            this.show_response_actions && this.show_conversation_actions
        );
    }

    /** Determines if conversations can be labelled, or copied if not supported. */
    public void set_copy_sensitive(bool is_sensitive) {
        this.copy_message_button.sensitive = is_sensitive;
    }

    /** Determines if conversations can be moved, where that has its own button. */
    public void set_move_sensitive(bool is_sensitive) {
        this.move_message_button.sensitive = is_sensitive;
    }

    public void set_menu_sensitive(bool is_sensitive) {
        this.mark_message_button.sensitive = is_sensitive;
    }

    /** Determines if the copy menu's button is visible and usable. */
    public bool can_show_copy_menu {
        get {
            return (
                this.copy_message_button.get_mapped() &&
                this.copy_message_button.is_sensitive()
            );
        }
    }

    public void show_copy_menu() {
        this.copy_message_button.active = true;
    }

    /** Determines if the move menu's button is visible and usable. */
    public bool can_show_move_menu {
        get {
            return (
                this.move_message_button.get_mapped() &&
                this.move_message_button.is_sensitive()
            );
        }
    }

    public void show_move_menu() {
        this.move_message_button.active = true;
    }

    public void update_trash_button(bool show_trash) {
        this.show_trash_button = show_trash;
        update_conversation_buttons();
    }

    /** Assigns the popovers to the buttons, as needed by the account. */
    private void update_popovers() {
        if (this.copy_move_popover == null) {
            return;
        }
        bool has_labels = (this.account is Gale.AccountSupport.Labels);
        unowned Gtk.MenuButton folder_button = (
            has_labels ? this.move_message_button : this.copy_message_button
        );
        if (folder_button.popover != this.copy_move_popover) {
            // Needs to be removed from one before adding it to the other
            this.copy_message_button.popover = null;
            this.move_message_button.popover = null;
            folder_button.popover = this.copy_move_popover;
            if (has_labels) {
                this.copy_message_button.popover = this.label_popover;
            }
        }
        this.copy_move_popover.move_only = has_labels;
        this.move_message_button.visible = has_labels;
    }

    /** Updates tooltip text depending on number of conversations selected. */
    private void update_conversation_buttons() {
        this.archive_button.tooltip_text = ngettext(
            "Archive conversation",
            "Archive conversations",
            this.selected_conversations
            );

        if (this.account != null) {
            this.move_message_button.tooltip_text = ngettext(
                /// Translators: Tooltip for the button of the menu for
                /// moving conversations to another folder
                "Move conversation",
                "Move conversations",
                this.selected_conversations
                );
            switch (this.account.information.service_provider) {
            case Gale.ServiceProvider.GMAIL:
                this.copy_message_button.tooltip_text = (
                    (this.account is Gale.AccountSupport.Labels)
                    ? ngettext(
                        "Change labels of conversation",
                        "Change labels of conversations",
                        this.selected_conversations
                    )
                    : ngettext(
                        "Add label to conversation",
                        "Add label to conversations",
                        this.selected_conversations
                    )
                );
                this.copy_message_button.icon_name = "tag-symbolic";
                break;
            default:
                this.copy_message_button.tooltip_text = ngettext(
                    "Copy conversation",
                    "Copy conversations",
                    this.selected_conversations
                    );
                this.copy_message_button.icon_name = "folder-symbolic";
                break;
            }
        }

        if (this.show_trash_button) {
            this.trash_delete_button.action_name = Action.Window.prefix(
                Application.MainWindow.ACTION_TRASH_CONVERSATION
                );
            this.trash_delete_button.icon_name = "user-trash-symbolic";
            this.trash_delete_button.tooltip_text = ngettext(
                "Move conversation to Trash",
                "Move conversations to Trash",
                this.selected_conversations
                );
        } else {
            this.trash_delete_button.action_name = Action.Window.prefix(
                Application.MainWindow.ACTION_DELETE_CONVERSATION
                );
            this.trash_delete_button.icon_name = "edit-delete-symbolic";
            this.trash_delete_button.tooltip_text = ngettext(
                "Delete conversation",
                "Delete conversations",
                this.selected_conversations
                );
        }
    }
}
