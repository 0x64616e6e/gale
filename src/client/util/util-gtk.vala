/*
 * Copyright 2016 Software Freedom Conservancy Inc.
 * Copyright 2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

// Not included in the binding for GLib
[CCode (cname = "g_object_run_dispose")]
private extern void g_object_run_dispose(GLib.Object object);

namespace Util.Gtk {

    /** Returns a texture with the contents of the given pixbuf. */
    public Gdk.Texture to_texture(Gdk.Pixbuf pixbuf) {
        return new Gdk.MemoryTexture(
            pixbuf.width,
            pixbuf.height,
            pixbuf.has_alpha
            ? Gdk.MemoryFormat.R8G8B8A8
            : Gdk.MemoryFormat.R8G8B8,
            pixbuf.read_pixel_bytes(),
            pixbuf.rowstride
        );
    }

    /**
     * Wraps a toast's title if there is little room for it.
     *
     * Adwaita only ellipsizes it, so in a narrow window the part that
     * says what has happened would often be missing.
     */
    public void wrap_toast_title(Adw.Toast toast, global::Gtk.Widget overlay) {
        const int NARROW_WIDTH = 500;
        string? title = toast.title;
        if (title == null || overlay.get_width() >= NARROW_WIDTH) {
            return;
        }
        var label = new global::Gtk.Label(title);
        label.xalign = 0;
        label.wrap = true;
        label.wrap_mode = WORD_CHAR;
        // Leaves enough room for the label of its button
        label.max_width_chars = 22;
        label.lines = 4;
        label.ellipsize = END;
        label.add_css_class("heading");
        // Adwaita only does this for its own titles
        label.map.connect((widget) => {
            // Not using the local variable, that would keep it alive
            ((global::Gtk.Label) widget).announce(title, MEDIUM);
        });
        toast.custom_title = label;
    }

    /**
     * Makes sure the right button of confirmation dialogs is focused.
     *
     * Alert dialogs change their layout just after being shown in a
     * small window. The focus then ends up on another button than the
     * default one, such as that for deleting something, or when the
     * window is resized later, on none at all.
     */
    public void keep_alert_dialog_focus(Adw.ApplicationWindow window) {
        window.notify["visible-dialog"].connect((obj, param) => {
            focus_alert_dialog.begin((Adw.ApplicationWindow) obj, true);
        });
        window.notify["focus-widget"].connect((obj, param) => {
            focus_alert_dialog.begin((Adw.ApplicationWindow) obj, false);
        });
    }

    private async void focus_alert_dialog(Adw.ApplicationWindow window,
                                          bool is_new) {
        var dialog = window.visible_dialog as Adw.AlertDialog;
        // Those with an extra child have something else to focus
        if (dialog == null || dialog.extra_child != null) {
            return;
        }

        // Let the dialog finish changing its layout
        GLib.Idle.add(focus_alert_dialog.callback);
        yield;

        if (window.visible_dialog != dialog || !dialog.get_mapped()) {
            return;
        }
        global::Gtk.Widget? focus = window.get_focus();
        // The text can also be focused, to scroll it
        bool is_lost = !(
            focus is global::Gtk.Button ||
            focus is global::Gtk.Label ||
            focus is global::Gtk.ScrolledWindow
        );
        if (dialog.default_widget != null) {
            if (is_new || is_lost) {
                dialog.default_widget.grab_focus();
            }
        } else if (is_lost) {
            dialog.child_focus(TAB_FORWARD);
        }
    }

    /**
     * Removes a popover that was created for a single use.
     *
     * Signal handlers connected to it often refer to the popover
     * itself, along with the widget it was shown for. These are also
     * removed, since neither would ever be freed otherwise.
     */
    public void dispose_popover(global::Gtk.Popover popover) {
        if (popover.get_parent() != null) {
            popover.unparent();
        }
        g_object_run_dispose(popover);
    }

    /** Delay before showing progress bar for background operations. */
    public const int SHOW_PROGRESS_TIMEOUT_MSEC = 1000;
    /** Minimum time for display of progress bar for background operations. */
    public const int HIDE_PROGRESS_TIMEOUT_MSEC = 1000;
    /** Frequency for pulse of progress bar for background operations. */
    public const int PROGRESS_PULSE_TIMEOUT_MSEC = 250;

    /**
     * Makes application accelerators work for the focused widget.
     *
     * GTK itself only looks for an accelerator's action on the window,
     * but some widgets in a window such as the composer have their own
     * actions, including some that override those of the window.
     */
    public void add_focus_accelerators(global::Gtk.Window window,
                                       global::Gtk.Application application) {
        var controller = new global::Gtk.ShortcutController();
        controller.propagation_phase = CAPTURE;
        foreach (string action in application.list_action_descriptions()) {
            foreach (string accel in application.get_accels_for_action(action)) {
                controller.add_shortcut(
                    new global::Gtk.Shortcut(
                        global::Gtk.ShortcutTrigger.parse_string(accel),
                        new_focus_action(action)
                    )
                );
            }
        }
        ((global::Gtk.Widget) window).add_controller(controller);
    }

    private global::Gtk.ShortcutAction new_focus_action(string detailed_name) {
        return new global::Gtk.CallbackAction((widget, args) => {
                unowned var window = (global::Gtk.Window) widget;
                unowned var focus = window.get_focus();
                // Popovers need to handle keys such as Escape
                // themselves
                if (focus == null || focus.get_native() != window) {
                    return false;
                }
                try {
                    string name;
                    GLib.Variant? target;
                    GLib.Action.parse_detailed_name(
                        detailed_name, out name, out target
                    );
                    return focus.activate_action_variant(name, target);
                } catch (GLib.Error err) {
                    warning("Invalid action: %s", err.message);
                    return false;
                }
            });
    }

    /**
     * Returns whether the close button is at the end of the headerbar.
     */
    bool close_button_at_end() {
        string layout = global::Gtk.Settings.get_default().gtk_decoration_layout;
        bool at_end = false;
        // Based on logic of close_button_at_end in gtkheaderbar.c:
        // Close button appears at end iff "close" follows a colon in
        // the layout string.
        if (layout != null) {
            int colon_ind = layout.index_of(":");
            at_end = (colon_ind >= 0 && layout.index_of("close", colon_ind) >= 0);
        }
        return at_end;
    }

    /**
     * Allows iterating over a GMenu, without having to handle MenuItems
     * @param menu - The menu to iterate over
     * @param foreach_func - The function which will be called on the
     * attributes of menu's children
     */
    void menu_foreach(Menu menu, MenuForeachFunc foreach_func) {
        for (int i = 0; i < menu.get_n_items(); i++) {
            // Get the attributes we're interested in
            Variant? label = menu.get_item_attribute_value(i, Menu.ATTRIBUTE_LABEL, VariantType.STRING);
            Variant? action_name = menu.get_item_attribute_value(i, Menu.ATTRIBUTE_ACTION, VariantType.STRING);
            Variant? action_target = menu.get_item_attribute_value(i, Menu.ATTRIBUTE_TARGET, VariantType.STRING);

            // Check if the child is a section
            Menu? section = (Menu) menu.get_item_link(i, Menu.LINK_SECTION);

            // Callback
            foreach_func((label != null) ? label.get_string() : null,
                         (action_name != null) ? action_name.get_string() : null,
                         action_target,
                         section);
        }
    }

    /*
     * Used for menu_foreach()
     * @param id - The id if one was set
     * @param label - The label if one was set
     * @param action_name - The action name, if set
     * @param action_target - The action target, if set
     * @param section - If the item represents a section, this will
     * return that section (or null otherwise)
     */
    delegate void MenuForeachFunc(string? label, string? action_name, Variant? target, Menu? section);

    /**
     * Returns the CSS border box height for a widget.
     *
     * This adjusts the GTK widget's allocated height to exclude extra
     * space added by the CSS margin property, if any.
     */
    public inline int get_border_box_height(global::Gtk.Widget widget) {
        global::Gtk.StyleContext style = widget.get_style_context();
        global::Gtk.Border margin = style.get_margin();

        return widget.get_height() - margin.top - margin.bottom;
    }

    /**
     * Constructs a frozen GMenu from an existing model using a visitor.
     *
     * The visitor is applied to the given template model to each of
     * its items, or recursively for any section or submenu. If the
     * visitor returns false when passed an item, section or submenu
     * then it will be skipped, otherwise it will be added to a new
     * menu.
     *
     * The constructed menu will be returned frozen.
     *
     * @see MenuVisitor
     */
    public GLib.Menu construct_menu(GLib.MenuModel template,
                                    MenuVisitor visitor) {
        GLib.Menu model = new GLib.Menu();
        for (int i = 0; i < template.get_n_items(); i++) {
            GLib.MenuItem item = new GLib.MenuItem.from_model(template, i);
            string? action = null;
            GLib.Variant? action_value = item.get_attribute_value(
                GLib.Menu.ATTRIBUTE_ACTION, GLib.VariantType.STRING
            );
            if (action_value != null) {
                action = (string) action_value;
            }
            GLib.Menu? section = (GLib.Menu) item.get_link(
                GLib.Menu.LINK_SECTION
            );
            GLib.Menu? submenu = (GLib.Menu) item.get_link(
                GLib.Menu.LINK_SUBMENU
            );

            bool append = false;
            if (section != null) {
                if (visitor(template, section, action, item)) {
                    append = true;
                    section = construct_menu(section, visitor);
                    item.set_section(section);
                }
            } else if (submenu != null) {
                if (visitor(template, submenu, action, item)) {
                    append = true;
                    submenu = construct_menu(submenu, visitor);
                    item.set_submenu(submenu);
                }
            } else {
                append = visitor(template, null, action, item);
            }

            if (append) {
                model.append_item(item);
            }
        }
        model.freeze();
        return model;
    }

    /**
     * Visitor for {@link construct_menu}.
     *
     * Implementations should return true to accept the given child
     * menu or menu item, causing it to be included in the new model,
     * or false to reject it and cause it to be skipped.
     *
     * @param existing_menu - current menu or submenu being visited
     * @param existing_child_menu - if not null, a child menu that is
     * about to be descended into
     * @param existing_action - existing fully qualified action name
     * of the current item, if any
     * @param new_item - copy of the menu item being visited, which if
     * accepted will be added to the new model
     */
    public delegate bool MenuVisitor(GLib.MenuModel existing_menu,
                                     GLib.MenuModel? existing_child_menu,
                                     string? existing_action,
                                     GLib.MenuItem? new_item);

    /** Copies a GLib menu, setting targets for the given actions. */
    public GLib.Menu copy_menu_with_targets(GLib.Menu template,
                                            string group,
                                            Gee.Map<string,GLib.Variant> targets) {
        string group_prefix = group + ".";
        GLib.Menu copy = new GLib.Menu();
        for (int i = 0; i < template.get_n_items(); i++) {
            GLib.MenuItem item = new GLib.MenuItem.from_model(template, i);
            GLib.Menu? section = (GLib.Menu) item.get_link(
                GLib.Menu.LINK_SECTION
            );
            GLib.Menu? submenu = (GLib.Menu) item.get_link(
                GLib.Menu.LINK_SUBMENU
            );

            if (section != null) {
                item.set_section(
                    copy_menu_with_targets(section, group, targets)
                );
            } else if (submenu != null) {
                item.set_submenu(
                    copy_menu_with_targets(submenu, group, targets)
                );
            } else {
                string? action = (string) item.get_attribute_value(
                    GLib.Menu.ATTRIBUTE_ACTION, GLib.VariantType.STRING
                );
                if (action != null && action.has_prefix(group_prefix)) {
                    GLib.Variant? target = targets.get(
                        action.substring(group_prefix.length)
                    );
                    if (target != null) {
                        item.set_action_and_target_value(action, target);
                    }
                }
            }
            copy.append_item(item);
        }
        return copy;
    }

    /** Returns a truncated form of a URL if it is too long for display. */
    public string shorten_url(string url) {
        string new_url = url;
        if (url.length >= 90) {
            new_url = url.substring(0,40) + "…" + url.substring(-40);
        }
        return new_url;
    }

    /* Connect this to Gtk.Widget.query_tooltip signal, will only show tooltip if label ellipsized */
    public bool query_tooltip_label(global::Gtk.Widget widget, int x, int y, bool keyboard, global::Gtk.Tooltip tooltip) {
        global::Gtk.Label label = widget as global::Gtk.Label;
        if (label.get_layout().is_ellipsized()) {
            tooltip.set_markup(label.label);
            return true;
        }
        return false;
    }
}
