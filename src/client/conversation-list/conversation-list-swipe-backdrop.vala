/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Shown behind a row while it is being swiped.
 *
 * Says what will happen by its icon, and by its colour whether the row
 * has been moved far enough for that.
 */
internal class ConversationList.SwipeBackdrop : Gtk.Widget {


    /** The action that will be carried out. */
    public RowAction action { get; private set; }

    /** Determines if the action will happen when let go. */
    public bool is_armed {
        get { return this._is_armed; }
        set {
            if (this._is_armed != value) {
                this._is_armed = value;
                if (value) {
                    add_css_class("armed");
                } else {
                    remove_css_class("armed");
                }
            }
        }
    }
    private bool _is_armed = false;

    private Gtk.Image icon;


    static construct {
        set_layout_manager_type(typeof(Gtk.BinLayout));
        set_css_name("swipe-backdrop");
        set_accessible_role(PRESENTATION);
    }

    /**
     * Constructs a backdrop.
     *
     * The side is where the icon is, which is the one that is
     * uncovered.
     */
    public SwipeBackdrop(RowAction action,
                         string icon_name,
                         Gtk.Align side) {
        this.action = action;
        this.can_target = false;
        this.icon = new Gtk.Image.from_icon_name(icon_name);
        this.icon.halign = side;
        this.icon.valign = CENTER;
        this.icon.set_parent(this);
        add_css_class(action == ARCHIVE ? "archive" : "read");
    }

    public override void dispose() {
        if (this.icon != null) {
            this.icon.unparent();
            this.icon = null;
        }
        base.dispose();
    }

}
