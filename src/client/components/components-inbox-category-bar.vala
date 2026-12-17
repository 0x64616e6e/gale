/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Lets people choose which category of an inbox is shown.
 *
 * Only categories that have any email are offered. The names are shown
 * if there is enough space, or else just that of the current one, or
 * none at all.
 */
public class Components.InboxCategoryBar : Gtk.Widget {


    // Identifies the whole inbox, others are identified by get_category_id()
    private const string ID_ALL = "all";

    private const uint MAX_SHOWN_COUNT = 999;


    /** Specifies what is shown on each toggle, from widest to narrowest. */
    private enum Detail { NAMES, CURRENT_NAME, ICONS; }


    /** The contents of a toggle. */
    private class Tab : Gtk.Box {

        public string id { get; private set; }

        private Geary.InboxCategoryFolder? folder;
        private Detail detail;

        private Gtk.Label name_label;
        private Gtk.Label count_label = new Gtk.Label(null);


        public Tab(Geary.InboxCategoryFolder? folder, Detail detail) {
            this.folder = folder;
            this.detail = detail;
            this.id = folder != null ? get_category_id(folder.category) : ID_ALL;
            this.spacing = 4;
            this.halign = CENTER;

            append(new Gtk.Image.from_icon_name(
                folder != null
                ? get_icon_name(folder.category)
                : "mail-inbox-symbolic"
            ));
            this.name_label = new Gtk.Label(get_title());
            append(this.name_label);
            this.count_label.add_css_class("numeric");
            this.count_label.add_css_class("count");
            append(this.count_label);
        }

        public void update(bool is_current, Adw.Toggle toggle) {
            // The window's title already has the number for all
            int count = (
                this.folder != null
                ? this.folder.properties.email_unread
                : 0
            );
            this.name_label.visible = (
                this.detail == NAMES ||
                (this.detail == CURRENT_NAME && is_current)
            );
            this.count_label.visible = (count > 0);
            this.count_label.label = (
                count > MAX_SHOWN_COUNT
                /// Translators: Shown if there are more unread messages
                /// in a category of the inbox than fit
                ? _("%u+").printf(MAX_SHOWN_COUNT)
                : count.to_string()
            );

            string description = get_title();
            if (count > 0) {
                /// Translators: Tooltip of a category of the inbox, e.g.
                /// "Social, 3 unread"
                description = ngettext(
                    "%s, %d unread", "%s, %d unread", count
                ).printf(description, count);
            }
            toggle.tooltip = description;
            Gtk.Widget? button = get_parent();
            if (button != null) {
                button.update_property(
                    Gtk.AccessibleProperty.LABEL, description, -1
                );
            }
        }

        /** Returns the width the name has, or would have if shown. */
        public int get_name_width() {
            int width;
            this.name_label.create_pango_layout(
                get_title()
            ).get_pixel_size(out width, null);
            return width;
        }

        private unowned string get_title() {
            return this.folder != null
                ? get_display_name(this.folder.category)
                /// Translators: Shows email in all categories of the inbox
                : C_("inbox category", "All");
        }

    }


    /** Returns an identifier for a category that can be saved. */
    public static unowned string get_category_id(Geary.InboxCategory category) {
        switch (category) {
        case SOCIAL:
            return "social";
        case PROMOTIONS:
            return "promotions";
        case UPDATES:
            return "updates";
        case FORUMS:
            return "forums";
        default:
            return "primary";
        }
    }

    /** Returns the category's name as used by Gmail. */
    public static unowned string
        get_display_name(Geary.InboxCategory category) {
        switch (category) {
        case SOCIAL:
            /// Translators: Category of email in the inbox, use the same
            /// name as Gmail
            return C_("inbox category", "Social");
        case PROMOTIONS:
            /// Translators: Category of email in the inbox, use the same
            /// name as Gmail
            return C_("inbox category", "Promotions");
        case UPDATES:
            /// Translators: Category of email in the inbox, use the same
            /// name as Gmail
            return C_("inbox category", "Updates");
        case FORUMS:
            /// Translators: Category of email in the inbox, use the same
            /// name as Gmail
            return C_("inbox category", "Forums");
        default:
            /// Translators: Category of email in the inbox, use the same
            /// name as Gmail
            return C_("inbox category", "Primary");
        }
    }

    private static unowned string
        get_icon_name(Geary.InboxCategory category) {
        switch (category) {
        case SOCIAL:
            return "system-users-symbolic";
        case PROMOTIONS:
            return "mail-promotions-symbolic";
        case UPDATES:
            return "mail-updates-symbolic";
        case FORUMS:
            return "mail-forums-symbolic";
        default:
            return "avatar-default-symbolic";
        }
    }

    /**
     * Returns the categories of an inbox to choose from, if any.
     *
     * This is empty if it wouldn't make a difference, that is if all
     * email is in the same one.
     */
    public static Gee.List<Geary.InboxCategoryFolder>
        list_categories(Geary.Account account) {
        var folders = new Gee.ArrayList<Geary.InboxCategoryFolder>();
        var categorised = account as Geary.AccountSupport.InboxCategories;
        if (categorised != null) {
            foreach (var category in Geary.InboxCategory.all()) {
                var folder = categorised.get_category_folder(category);
                if (folder != null && folder.properties.email_total > 0) {
                    folders.add(folder);
                }
            }
        }
        if (folders.size < 2) {
            folders.clear();
        }
        return folders;
    }


    /**
     * The folder being shown.
     *
     * This is either an inbox or one of its categories. If null there
     * is nothing to choose from.
     */
    public Geary.Folder? selected { get; private set; default = null; }

    /** Determines if there are any categories to choose from. */
    public bool has_categories { get; private set; default = false; }

    // All folders whose changes are being watched
    private Gee.List<Geary.InboxCategoryFolder> folders =
        new Gee.ArrayList<Geary.InboxCategoryFolder>();

    // The folder for each toggle, with null as the last one
    private Gee.List<Geary.InboxCategoryFolder?> shown =
        new Gee.ArrayList<Geary.InboxCategoryFolder?>();

    // One for each level of detail, only one is visible. Finding out how
    // much fits otherwise would need a second layout pass.
    private Adw.ToggleGroup[] groups = {};
    private unowned Adw.ToggleGroup? visible_group = null;

    private bool is_updating = false;
    private uint update_source = 0;


    /** Emitted when someone chose an inbox or one of its categories. */
    public signal void folder_chosen(Geary.Folder folder);


    static construct {
        set_css_name("inbox-category-bar");
    }

    public InboxCategoryBar() {
        for (int i = 0; i <= Detail.ICONS; i++) {
            var group = new Adw.ToggleGroup();
            group.add_css_class("flat");
            group.can_shrink = (i == Detail.ICONS);
            group.homogeneous = (i == Detail.ICONS);
            group.update_property(
                Gtk.AccessibleProperty.LABEL,
                /// Translators: Accessible name of the bar for choosing a
                /// category
                _("Inbox Categories"),
                -1
            );
            group.notify["active-name"].connect(on_active_changed);
            group.set_parent(this);
            this.groups += group;
        }
    }

    public override void dispose() {
        show_folder(null);
        foreach (var group in this.groups) {
            remove_toggles(group);
            group.unparent();
        }
        this.groups = {};
        this.visible_group = null;
        base.dispose();
    }

    /** Updates the bar for the folder that is now being shown. */
    public void show_folder(Geary.Folder? folder) {
        foreach (var watched in this.folders) {
            watched.properties.notify.disconnect(on_properties_changed);
        }
        this.folders.clear();
        this.selected = null;
        if (this.update_source != 0) {
            GLib.Source.remove(this.update_source);
            this.update_source = 0;
        }

        var categorised = (
            folder != null && folder.used_as == INBOX
            ? folder.account as Geary.AccountSupport.InboxCategories
            : null
        );
        if (categorised != null) {
            this.selected = folder;
            foreach (var category in Geary.InboxCategory.all()) {
                var watched = categorised.get_category_folder(category);
                if (watched != null) {
                    watched.properties.notify.connect(on_properties_changed);
                    this.folders.add(watched);
                }
            }
        }
        update();
    }

    /**
     * Chooses another category relative to the current one.
     *
     * This continues at the other end if needed.
     */
    public void choose_next(int step) {
        int size = this.shown.size;
        if (this.has_categories && size > 0) {
            int index = this.shown.index_of(
                this.selected as Geary.InboxCategoryFolder
            );
            bool had_focus = (get_focus_child() != null);
            choose(this.shown[(index + step + size) % size]);
            if (had_focus) {
                focus_current();
            }
        }
    }

    public override void measure(Gtk.Orientation orientation,
                                 int for_size,
                                 out int minimum,
                                 out int natural,
                                 out int minimum_baseline,
                                 out int natural_baseline) {
        minimum = natural = 0;
        minimum_baseline = natural_baseline = -1;
        foreach (var group in this.groups) {
            int child_min, child_nat;
            group.measure(
                orientation, -1, out child_min, out child_nat, null, null
            );
            natural = int.max(natural, child_nat);
            if (orientation == VERTICAL) {
                minimum = int.max(minimum, child_min);
            } else {
                // That of the last one, which is the smallest
                minimum = child_min;
            }
        }
    }

    public override void size_allocate(int width, int height, int baseline) {
        unowned Adw.ToggleGroup? fitting = null;
        for (int i = 0; i < this.groups.length; i++) {
            // This has to be called for all that are visible
            int natural;
            this.groups[i].measure(
                HORIZONTAL, -1, null, out natural, null, null
            );
            if (i == Detail.CURRENT_NAME) {
                natural += get_current_name_reserve(this.groups[i]);
            }
            if (fitting == null && (natural <= width || i == Detail.ICONS)) {
                fitting = this.groups[i];
            }
        }
        bool had_focus = (
            this.visible_group != null &&
            this.visible_group != fitting &&
            this.visible_group.get_focus_child() != null
        );
        foreach (unowned var group in this.groups) {
            group.set_child_visible(group == fitting);
        }
        this.visible_group = fitting;
        if (fitting != null) {
            fitting.allocate(width, height, baseline, null);
        }
        if (had_focus) {
            GLib.Idle.add(() => {
                focus_current();
                return GLib.Source.REMOVE;
            });
        }
    }

    /**
     * Returns how much wider a group would be with the widest name.
     *
     * Otherwise names could come and go depending on what is chosen.
     */
    private int get_current_name_reserve(Adw.ToggleGroup group) {
        int current = 0;
        int widest = 0;
        for (uint i = 0; i < group.n_toggles; i++) {
            int name = ((Tab) group.get_toggle(i).child).get_name_width();
            widest = int.max(widest, name);
            if (i == group.active) {
                current = name;
            }
        }
        return widest - current;
    }

    private void choose(Geary.InboxCategoryFolder? category) {
        Geary.Folder folder = (
            category != null ? (Geary.Folder) category : this.folders[0].inbox
        );
        if (this.selected != folder) {
            this.selected = folder;
            update();
            folder_chosen(folder);
        }
    }

    private void update() {
        var updated = new Gee.ArrayList<Geary.InboxCategoryFolder?>();
        var current = this.selected as Geary.InboxCategoryFolder;
        if (this.selected != null) {
            foreach (var folder in this.folders) {
                // Don't hide the one being looked at if it becomes empty
                if (folder.properties.email_total > 0 || folder == current) {
                    updated.add(folder);
                }
            }
        }
        this.has_categories = (updated.size > 1 || current != null);
        updated.add(null);

        bool is_same = (updated.size == this.shown.size);
        for (int i = 0; i < updated.size && is_same; i++) {
            is_same = (updated[i] == this.shown[i]);
        }

        this.is_updating = true;
        if (!is_same) {
            bool had_focus = (
                this.visible_group != null &&
                this.visible_group.get_focus_child() != null
            );
            this.shown = updated;
            for (int i = 0; i < this.groups.length; i++) {
                remove_toggles(this.groups[i]);
                foreach (var folder in updated) {
                    var tab = new Tab(folder, (Detail) i);
                    var toggle = new Adw.Toggle();
                    toggle.name = tab.id;
                    toggle.child = tab;
                    this.groups[i].add(toggle);
                }
            }
            if (had_focus) {
                focus_current();
            }
        }

        string current_id = (
            current != null ? get_category_id(current.category) : ID_ALL
        );
        foreach (var group in this.groups) {
            group.active_name = current_id;
            for (uint i = 0; i < group.n_toggles; i++) {
                var toggle = group.get_toggle(i);
                ((Tab) toggle.child).update(
                    toggle.name == current_id, toggle
                );
            }
        }
        this.is_updating = false;
    }

    private void remove_toggles(Adw.ToggleGroup group) {
        // Adwaita doesn't release the children of toggles by itself
        for (uint i = 0; i < group.n_toggles; i++) {
            group.get_toggle(i).child = null;
        }
        group.remove_all();
    }

    private void focus_current() {
        if (this.visible_group != null &&
            this.visible_group.active < this.visible_group.n_toggles) {
            // Moving the focus doesn't work for this, since the group
            // would be left if it already has it
            Gtk.Widget? target =
                this.visible_group.get_toggle(this.visible_group.active).child;
            while (target != null && !target.focusable) {
                target = target.get_parent();
            }
            if (target != null) {
                target.grab_focus();
            }
        }
    }

    private void on_active_changed(GLib.Object object, GLib.ParamSpec param) {
        if (!this.is_updating) {
            uint active = ((Adw.ToggleGroup) object).active;
            if (active < this.shown.size) {
                choose(this.shown[(int) active]);
            }
        }
    }

    private void on_properties_changed() {
        // Usually several change at once
        if (this.update_source == 0) {
            this.update_source = GLib.Idle.add(() => {
                this.update_source = 0;
                update();
                return GLib.Source.REMOVE;
            });
        }
    }

}
