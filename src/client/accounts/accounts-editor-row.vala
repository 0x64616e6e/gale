/*
 * Copyright 2018 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * A list row that can be moved around in its list.
 *
 * Rows can be dragged by a handle, or moved with the keyboard using
 * Ctrl+Up and Ctrl+Down. The row itself does not move: that is up to
 * the pane, by handling the {@link move_to} and {@link dropped}
 * signals.
 */
internal class Accounts.EditorRow : Adw.ActionRow {


    /** Determines if it is currently possible to move the row. */
    public bool is_movable {
        get { return this.drag_handle.parent != null; }
        set {
            // Not just hidden, since the title would not line up with
            // other rows then
            if (value && !this.is_movable) {
                add_prefix(this.drag_handle);
            } else if (!value && this.is_movable) {
                remove(this.drag_handle);
            }
        }
    }

    private Gtk.Image drag_handle;


    /** Fired when the user moves the row using the keyboard. */
    public signal void move_to(int new_position);

    /** Fired when the user drops the row on another row. */
    public signal void dropped(EditorRow target);


    construct {
        this.activatable = true;

        this.drag_handle = new Gtk.Image.from_icon_name(
            "list-drag-handle-symbolic"
        );
        // Translators: Tooltip for dragging list items
        this.drag_handle.tooltip_text = _("Drag to move this item");
        this.drag_handle.set_cursor_from_name("grab");
        this.drag_handle.add_css_class("dimmed");
        add_prefix(this.drag_handle);

        var drag_source = new Gtk.DragSource();
        drag_source.actions = MOVE;
        drag_source.prepare.connect(on_drag_prepare);
        drag_source.drag_begin.connect(on_drag_begin);
        drag_source.drag_end.connect(on_drag_end);
        this.drag_handle.add_controller(drag_source);

        var drop_target = new Gtk.DropTarget(typeof(EditorRow), MOVE);
        // Need the row being dragged while it is hovering to be able
        // to tell if it can be dropped
        drop_target.preload = true;
        drop_target.enter.connect(on_drop_enter);
        drop_target.motion.connect(on_drop_enter);
        drop_target.leave.connect(on_drop_leave);
        drop_target.drop.connect(on_drop);
        add_controller(drop_target);

        var key_controller = new Gtk.EventControllerKey();
        key_controller.key_pressed.connect(on_key_pressed);
        add_controller(key_controller);
    }

    private bool on_key_pressed(uint keyval,
                                uint keycode,
                                Gdk.ModifierType state) {
        if (!this.is_movable ||
            (state & Gtk.accelerator_get_default_mod_mask()) !=
            Gdk.ModifierType.CONTROL_MASK) {
            return Gdk.EVENT_PROPAGATE;
        }

        int target = get_index();
        if (keyval == Gdk.Key.Up || keyval == Gdk.Key.KP_Up) {
            target--;
        } else if (keyval == Gdk.Key.Down || keyval == Gdk.Key.KP_Down) {
            target++;
        } else {
            return Gdk.EVENT_PROPAGATE;
        }

        var parent = get_parent() as Gtk.ListBox;
        if (parent != null &&
            target >= 0 &&
            parent.get_row_at_index(target) != null) {
            move_to(target);
        }
        return Gdk.EVENT_STOP;
    }

    private Gdk.ContentProvider? on_drag_prepare(double x, double y) {
        var value = GLib.Value(typeof(EditorRow));
        value.set_object(this);
        return new Gdk.ContentProvider.for_value(value);
    }

    private void on_drag_begin(Gtk.DragSource source, Gdk.Drag drag) {
        // Rows are transparent, so drag a copy that is in a list
        var icon_row = new Adw.ActionRow();
        icon_row.title = this.title;
        icon_row.subtitle = this.subtitle;
        icon_row.add_prefix(
            new Gtk.Image.from_icon_name("list-drag-handle-symbolic")
        );

        var icon_list = new Gtk.ListBox();
        icon_list.add_css_class("boxed-list");
        icon_list.set_size_request(get_width(), get_height());
        icon_list.append(icon_row);
        var icon = new Gtk.DragIcon.get_for_drag(drag);
        icon.child = icon_list;

        Graphene.Point hotspot;
        this.drag_handle.compute_point(
            this,
            { this.drag_handle.get_width() / 2, this.drag_handle.get_height() / 2 },
            out hotspot
        );
        drag.set_hotspot((int) hotspot.x, (int) hotspot.y);

        add_css_class("geary-drag-source");
    }

    private void on_drag_end(Gdk.Drag drag, bool delete_data) {
        remove_css_class("geary-drag-source");
    }

    private Gdk.DragAction on_drop_enter(Gtk.DropTarget target,
                                         double x,
                                         double y) {
        var parent = get_parent() as Gtk.ListBox;
        unowned GLib.Value? value = target.get_value();
        if (parent == null || value == null || !can_drop(value)) {
            return 0;
        }
        parent.drag_highlight_row(this);
        return MOVE;
    }

    private void on_drop_leave() {
        var parent = get_parent() as Gtk.ListBox;
        if (parent != null) {
            parent.drag_unhighlight_row();
        }
    }

    private bool on_drop(GLib.Value value, double x, double y) {
        on_drop_leave();
        if (!can_drop(value)) {
            return false;
        }
        ((EditorRow) value.get_object()).dropped(this);
        return true;
    }

    private bool can_drop(GLib.Value value) {
        var source = value.get_object() as EditorRow;
        return (
            source != null &&
            source != this &&
            source.get_parent() == this.get_parent()
        );
    }

}
