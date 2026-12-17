/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Lets the user choose the labels of a number of conversations.
 *
 * Nothing is changed until the user applies the new choice, so that
 * any number of labels can be changed in one go. This is only for
 * accounts that support labels, others have a {@link FolderPopover}.
 */
[GtkTemplate (ui = "/org/gnome/Geary/components-label-popover.ui")]
public class Components.LabelPopover : Gtk.Popover {


    /** A row for either a label or for creating a new one. */
    private class Row : Gtk.ListBoxRow {

        /** The row's label, null for creating one. */
        public Geary.EmailLabel? label { get; private set; }

        /** The number of conversations having the label. */
        public Gtk.AccessibleTristate initial { get; private set; }

        public Gtk.AccessibleTristate state {
            get { return this._state; }
            set {
                this._state = value;
                update_check();
            }
        }
        private Gtk.AccessibleTristate _state;

        public bool is_changed {
            get { return this.label != null && this.state != this.initial; }
        }

        public bool is_busy {
            set {
                this.icon.visible = !value;
                this.spinner.visible = value;
            }
        }

        private Gtk.CheckButton check = new Gtk.CheckButton();
        private Gtk.Image icon = new Gtk.Image.from_icon_name("list-add-symbolic");
        private Adw.Spinner spinner = new Adw.Spinner();
        private Gtk.Label name_label = new Gtk.Label(null);


        public Row(Geary.EmailLabel? label, Gtk.AccessibleTristate state) {
            Object(
                accessible_role: label != null
                ? Gtk.AccessibleRole.CHECKBOX
                : Gtk.AccessibleRole.BUTTON
            );
            this.label = label;
            this.initial = state;

            var box = new Gtk.Box(HORIZONTAL, 8);
            if (label != null) {
                // The row as a whole is what gets activated
                this.check.can_target = false;
                this.check.can_focus = false;
                box.append(this.check);
                box.append(new LabelDot(label.color));
                set_text(label.name);
            } else {
                box.append(this.icon);
                this.spinner.visible = false;
                box.append(this.spinner);
            }
            this.name_label.xalign = 0;
            this.name_label.hexpand = true;
            // The end of a nested label's name is what's specific
            this.name_label.ellipsize = (
                label != null
                ? Pango.EllipsizeMode.MIDDLE
                : Pango.EllipsizeMode.END
            );
            box.append(this.name_label);
            this.child = box;
            this.state = state;
        }

        public void set_text(string text) {
            this.name_label.label = text;
            this.tooltip_text = text;
            update_property(Gtk.AccessibleProperty.LABEL, text, -1);
        }

        public void toggle() {
            // There's no way back to some having it once applied, but
            // until then it can be left as it was
            switch (this.state) {
            case TRUE:
                this.state = FALSE;
                break;
            case FALSE:
                this.state = (
                    this.initial == MIXED
                    ? Gtk.AccessibleTristate.MIXED
                    : Gtk.AccessibleTristate.TRUE
                );
                break;
            default:
                this.state = TRUE;
                break;
            }
        }

        private void update_check() {
            if (this.label != null) {
                this.check.inconsistent = (this.state == MIXED);
                this.check.active = (this.state == TRUE);
                update_state(Gtk.AccessibleState.CHECKED, this.state, -1);
            }
        }

    }


    [GtkChild] private unowned Gtk.SearchEntry search_entry;
    [GtkChild] private unowned Gtk.Label error_label;
    [GtkChild] private unowned Gtk.ScrolledWindow scrolled;
    [GtkChild] private unowned Gtk.ListBox label_list;
    [GtkChild] private unowned Gtk.Button apply_button;

    private Geary.AccountSupport.Labels? account = null;
    private Gee.Collection<Geary.App.Conversation>? conversations = null;
    private Row? create_row = null;
    private bool is_creating = false;


    /** Fired when shown, {@link load} must be called in response. */
    public signal void load_requested();

    /** Fired when the user wants to apply their changes. */
    public signal void apply(Gee.Collection<Geary.App.Conversation> conversations,
                             Gee.Collection<Geary.EmailLabel> to_add,
                             Gee.Collection<Geary.EmailLabel> to_remove);


    public LabelPopover() {
        this.label_list.set_filter_func(filter_row);
        this.label_list.set_sort_func(sort_rows);
        // Typing always goes to the entry, wherever the focus is
        this.search_entry.set_key_capture_widget(this);

        var shortcuts = new Gtk.ShortcutController();
        shortcuts.propagation_phase = CAPTURE;
        shortcuts.add_shortcut(
            new Gtk.Shortcut(
                Gtk.ShortcutTrigger.parse_string("<Control>Return|<Control>KP_Enter"),
                new Gtk.CallbackAction(on_apply_shortcut)
            )
        );
        // The entry would otherwise get this instead of the focused row
        shortcuts.add_shortcut(
            new Gtk.Shortcut(
                new Gtk.KeyvalTrigger(Gdk.Key.space, 0),
                new Gtk.CallbackAction(on_space_shortcut)
            )
        );
        // Not the method of Gtk.ShortcutManager with the same name
        ((Gtk.Widget) this).add_controller(shortcuts);
    }

    public override void show() {
        // Too late when mapped, since the size is known by then
        load_requested();
        base.show();
        this.search_entry.grab_focus();
    }

    public override void unmap() {
        base.unmap();
        // If closed by a key press, GTK may still be about to pass it
        // to the focused row, so keep that for now
        GLib.Idle.add(() => {
                if (!get_mapped()) {
                    clear();
                }
                return GLib.Source.REMOVE;
            });
    }

    /** Sets the conversations to choose labels for. */
    public void load(Geary.AccountSupport.Labels account,
                     Gee.Collection<Geary.App.Conversation> conversations) {
        clear();
        this.account = account;
        this.conversations = conversations;

        var counts = new Gee.HashMap<Geary.EmailLabel,int>();
        foreach (var conversation in conversations) {
            foreach (var label in conversation.get_labels()) {
                counts.set(
                    label, counts.has_key(label) ? counts.get(label) + 1 : 1
                );
            }
        }
        foreach (var label in account.list_labels()) {
            int count = counts.has_key(label) ? counts.get(label) : 0;
            this.label_list.append(
                new Row(
                    label,
                    count == 0
                    ? Gtk.AccessibleTristate.FALSE
                    : count == conversations.size
                    ? Gtk.AccessibleTristate.TRUE
                    : Gtk.AccessibleTristate.MIXED
                )
            );
        }
        this.create_row = new Row(null, FALSE);
        this.label_list.append(this.create_row);
        this.scrolled.vadjustment.value = 0;
    }

    private void clear() {
        this.account = null;
        this.conversations = null;
        this.create_row = null;
        this.label_list.remove_all();
        this.scrolled.height_request = -1;
        this.search_entry.text = "";
        this.error_label.visible = false;
        this.apply_button.sensitive = false;
    }

    private Gee.List<Row> get_rows() {
        var rows = new Gee.ArrayList<Row>();
        Row? row = this.label_list.get_row_at_index(0) as Row;
        while (row != null) {
            rows.add(row);
            row = this.label_list.get_row_at_index(rows.size) as Row;
        }
        return rows;
    }

    private Row? get_first_visible_row() {
        return get_rows().first_match(
            (row) => row.get_child_visible()
        );
    }

    private string get_search_text() {
        return this.search_entry.text.strip();
    }

    // These are static so that the list doesn't hold a reference to the
    // popover, which would then never be released

    private static bool filter_row(Gtk.ListBoxRow list_row) {
        var row = (Row) list_row;
        var popover = row.get_ancestor(typeof(LabelPopover)) as LabelPopover;
        if (popover == null) {
            return true;
        }
        string text = popover.get_search_text().casefold();
        if (row.label != null) {
            return row.label.name.casefold().contains(text);
        }
        // Also offered if there are labels that just contain the text
        return (
            text != "" &&
            !popover.get_rows().any_match(
                (other) => (
                    other.label != null &&
                    other.label.name.casefold() == text
                )
            )
        );
    }

    private static int sort_rows(Gtk.ListBoxRow list_a, Gtk.ListBoxRow list_b) {
        var a = (Row) list_a;
        var b = (Row) list_b;
        if (a.label == null || b.label == null) {
            return (int) (a.label == null) - (int) (b.label == null);
        }
        // A row being added isn't in the list yet, but the other is
        var popover = (
            a.get_ancestor(typeof(LabelPopover)) ??
            b.get_ancestor(typeof(LabelPopover))
        ) as LabelPopover;
        string text = (
            popover != null ? popover.get_search_text().casefold() : ""
        );
        // Those starting with the text are more likely meant, and
        // without any text those that could be removed go first
        int cmp = (
            text != ""
            ? (int) is_prefix(b.label, text) - (int) is_prefix(a.label, text)
            : (int) (b.initial != FALSE) - (int) (a.initial != FALSE)
        );
        return cmp != 0 ? cmp : a.label.compare_to(b.label);
    }

    private static bool is_prefix(Geary.EmailLabel label, string text) {
        return (
            label.name.casefold().has_prefix(text) ||
            label.display_name.casefold().has_prefix(text)
        );
    }

    private void update_apply_button() {
        this.apply_button.sensitive = get_rows().any_match(
            (row) => row.is_changed
        );
    }

    // These are static since the actions would otherwise keep the
    // popover alive

    private static bool on_apply_shortcut(Gtk.Widget widget,
                                          GLib.Variant? args) {
        ((LabelPopover) widget).on_apply();
        return true;
    }

    private static bool on_space_shortcut(Gtk.Widget widget,
                                          GLib.Variant? args) {
        var popover = (LabelPopover) widget;
        var row = popover.label_list.get_focus_child() as Row;
        if (row == null || !row.has_focus) {
            return false;
        }
        popover.activate_row(row);
        return true;
    }

    private void activate_row(Row row) {
        if (row.label != null) {
            row.toggle();
            update_apply_button();
        } else if (!this.is_creating) {
            this.create_label.begin(get_search_text());
        }
    }

    private async void create_label(string name) {
        var account = this.account;
        var row = this.create_row;
        this.is_creating = true;
        row.is_busy = true;
        string? error = null;
        try {
            var label = yield account.create_label(name, null, null);
            // May have been closed, or even shown again, since
            if (row == this.create_row) {
                var added = new Row(label, FALSE);
                added.toggle();
                this.label_list.append(added);
                finish_search(added);
                update_apply_button();
            }
        } catch (Geary.EngineError.ALREADY_EXISTS err) {
            /// Translators: Error shown when creating a label, e.g. if
            /// there is one the user has chosen not to be shown
            error = _("There already is a label with this name, but it may be hidden");
        } catch (Geary.EngineError.BAD_PARAMETERS err) {
            /// Translators: Error shown when creating a label
            error = _("This name can’t be used for a label");
        } catch (GLib.Error err) {
            debug("Error creating label: %s", err.message);
            /// Translators: Error shown when creating a label
            error = _("The label could not be created");
        }
        this.is_creating = false;
        if (row == this.create_row) {
            row.is_busy = false;
            if (error != null) {
                this.error_label.label = error;
                this.error_label.visible = true;
            }
        }
    }

    /** Shows all labels again after one was found and toggled. */
    private void finish_search(Row found) {
        this.search_entry.text = "";
        this.search_entry.grab_focus();
        // The row only gets its new position when allocated
        var weak_row = GLib.WeakRef(found);
        this.scrolled.add_tick_callback((widget, clock) => {
                var row = weak_row.get() as Row;
                var bounds = Graphene.Rect();
                if (row != null &&
                    row.get_parent() != null &&
                    row.compute_bounds(row.get_parent(), out bounds)) {
                    ((Gtk.ScrolledWindow) widget).vadjustment.clamp_page(
                        bounds.get_y(), bounds.get_y() + bounds.get_height()
                    );
                }
                return GLib.Source.REMOVE;
            });
    }

    [GtkCallback]
    private void on_row_activated(Gtk.ListBoxRow row) {
        activate_row((Row) row);
    }

    [GtkCallback]
    private bool on_keynav_failed(Gtk.DirectionType direction) {
        if (direction == UP) {
            this.search_entry.grab_focus();
            return true;
        }
        return false;
    }

    [GtkCallback]
    private void on_search_activate() {
        if (get_search_text() == "") {
            on_apply();
        } else {
            var row = get_first_visible_row();
            if (row != null) {
                activate_row(row);
                if (row.label != null) {
                    finish_search(row);
                }
            }
        }
    }

    [GtkCallback]
    private void on_search_changed() {
        bool is_searching = (get_search_text() != "");
        if (is_searching && this.scrolled.height_request < 0) {
            // Otherwise the popover would change its size, and hence
            // may also move the entry, while typing
            this.scrolled.height_request = this.scrolled.get_height();
        }
        this.error_label.visible = false;
        if (this.create_row != null) {
            this.create_row.set_text(
                /// Translators: Item in the list of labels, creates a
                /// new one. The substitution is its name.
                _("Create label “%s”").printf(get_search_text())
            );
        }
        this.label_list.invalidate_filter();
        this.label_list.invalidate_sort();
        this.scrolled.vadjustment.value = 0;

        // Show what Enter would do
        Row? first = is_searching ? get_first_visible_row() : null;
        foreach (var row in get_rows()) {
            if (row == first) {
                row.add_css_class("geary-match");
            } else {
                row.remove_css_class("geary-match");
            }
        }
    }

    [GtkCallback]
    private void on_stop_search() {
        // The entry handles Escape, so the popover doesn't get it
        popdown();
    }

    [GtkCallback]
    private void on_apply() {
        var to_add = new Gee.ArrayList<Geary.EmailLabel>();
        var to_remove = new Gee.ArrayList<Geary.EmailLabel>();
        foreach (var row in get_rows()) {
            if (row.is_changed) {
                (row.state == TRUE ? to_add : to_remove).add(row.label);
            }
        }
        if (!to_add.is_empty || !to_remove.is_empty) {
            var conversations = this.conversations;
            popdown();
            apply(conversations, to_add, to_remove);
        }
    }

}
