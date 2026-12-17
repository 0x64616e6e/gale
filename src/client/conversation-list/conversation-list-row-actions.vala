/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Buttons shown over a row for acting on its conversation.
 *
 * This is a single stop when moving the focus with Tab, the arrow keys
 * move between the buttons.
 */
internal class ConversationList.RowActions : Gtk.Widget {


    private class Button : Gtk.Button {

        public RowAction action;

        public Button(RowAction action) {
            this.action = action;
            // The focus needs to stay where it was for the mouse
            this.focus_on_click = false;
            add_css_class("flat");
            add_css_class("circular");
        }

    }


    /** Emitted when one of the buttons was used. */
    public signal void activated(RowAction action);


    static construct {
        set_layout_manager_type(typeof(Gtk.BoxLayout));
        set_css_name("row-actions");
        set_accessible_role(TOOLBAR);
    }

    public RowActions() {
        this.halign = END;
        this.valign = START;
        update_property(
            Gtk.AccessibleProperty.LABEL,
            /// Translators: Accessible name of the group of buttons in a
            /// row of the conversation list
            _("Conversation Actions"),
            -1
        );
    }

    public override void dispose() {
        remove_buttons();
        base.dispose();
    }

    /** Updates the buttons according to a conversation's state. */
    public void update(Geary.App.Conversation conversation) {
        var actions = RowAction.list_for_folder(conversation.base_folder);
        var button = get_first_child() as Button;
        int i = 0;
        while (button != null &&
               i < actions.length &&
               button.action == actions[i]) {
            button = button.get_next_sibling() as Button;
            i++;
        }
        if (button != null || i < actions.length) {
            remove_buttons();
            foreach (var action in actions) {
                var added = new Button(action);
                added.clicked.connect(on_clicked);
                added.set_parent(this);
            }
        }

        button = get_first_child() as Button;
        while (button != null) {
            unowned string label = button.action.get_label(conversation);
            button.icon_name = button.action.get_icon_name(conversation);
            button.tooltip_text = label;
            button.update_property(Gtk.AccessibleProperty.LABEL, label, -1);
            button = button.get_next_sibling() as Button;
        }
    }

    public override bool focus(Gtk.DirectionType direction) {
        if (get_focus_child() != null &&
            (direction == TAB_FORWARD || direction == TAB_BACKWARD)) {
            return false;
        }
        return base.focus(direction);
    }

    private void remove_buttons() {
        Gtk.Widget? child = get_first_child();
        while (child != null) {
            child.unparent();
            child = get_first_child();
        }
    }

    private void on_clicked(Gtk.Button button) {
        activated(((Button) button).action);
    }

}
