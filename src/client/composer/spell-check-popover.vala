/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * A popover for selecting the languages to check spelling with.
 */
public class SpellCheckPopover : Gtk.Popover {

    /**
     * This signal is emitted then the selection of rows changes.
     *
     * @param active_langs The new set of active dictionaries after the
     *                     selection has changed.
     */
    public signal void selection_changed(string[] active_langs);

    private GLib.GenericSet<string> selected_rows;
    private Gtk.ListBox langs_list;
    private Gtk.SearchEntry search_box;
    private Gtk.ScrolledWindow view;
    private Application.Configuration config;

    private enum SpellCheckStatus {
        INACTIVE,
        ACTIVE
    }

    private class SpellCheckLangRow : Gtk.ListBoxRow {

        public string lang_code { get; private set; }

        private string lang_name;
        private string country_name;
        private bool is_lang_visible;
        private Gtk.Image active_image;
        private Gtk.Button visibility_button;
        private SpellCheckStatus lang_active = SpellCheckStatus.INACTIVE;

        /**
         * Emitted when the language has been enabled or disabled.
         */
        public signal void enabled_changed(bool is_enabled);

        /**
         * @brief Signal when the visibility has changed.
         */
        public signal void visibility_changed(bool is_visible);


        public SpellCheckLangRow(string lang_code,
                                 bool is_active,
                                 bool is_visible) {
            this.lang_code = lang_code;
            this.lang_active = is_active
                ? SpellCheckStatus.ACTIVE
                : SpellCheckStatus.INACTIVE;
            this.is_lang_visible = is_active || is_visible;

            var box = new Gtk.Box(HORIZONTAL, 6);

            lang_name = Util.I18n.language_name_from_locale(lang_code);
            country_name = Util.I18n.country_name_from_locale(lang_code);

            var label_box = new Gtk.Box(VERTICAL, 0);
            label_box.hexpand = true;
            label_box.valign = CENTER;
            box.append(label_box);

            var label = new Gtk.Label(lang_name);
            label.ellipsize = END;
            label.xalign = 0;
            label_box.append(label);

            if (country_name != null) {
                var country_label = new Gtk.Label(country_name);
                country_label.ellipsize = END;
                country_label.xalign = 0;
                country_label.add_css_class("dimmed");
                country_label.add_css_class("caption");
                label_box.append(country_label);
            }

            this.active_image = new Gtk.Image.from_icon_name(
                "object-select-symbolic"
            );
            box.append(this.active_image);

            this.visibility_button = new Gtk.Button();
            this.visibility_button.add_css_class("flat");
            this.visibility_button.valign = CENTER;
            this.visibility_button.clicked.connect(on_visibility_clicked);
            box.append(this.visibility_button);

            update_images();
            this.child = box;
        }

        public bool is_lang_active() {
            return lang_active == SpellCheckStatus.ACTIVE;
        }

        private void update_images() {
            // Keep the space for the image so the names don't move
            this.active_image.opacity = is_lang_active() ? 1.0 : 0.0;
            update_state(
                Gtk.AccessibleState.CHECKED,
                is_lang_active()
                ? Gtk.AccessibleTristate.TRUE
                : Gtk.AccessibleTristate.FALSE,
                -1
            );

            if (is_lang_visible) {
                this.visibility_button.icon_name = "list-remove-symbolic";
                this.visibility_button.set_tooltip_text(_("Remove this language from the preferred list"));
            }
            else {
                this.visibility_button.icon_name = "list-add-symbolic";
                this.visibility_button.set_tooltip_text(_("Add this language to the preferred list"));
            }
        }

        public bool match_filter(string filter) {
            string filter_down = filter.down();
            return ((lang_name != null ? filter_down in lang_name.down() : false) ||
                    (country_name != null ? filter_down in country_name.down() : false));
        }

        private void set_lang_active(SpellCheckStatus active) {
            this.lang_active = active;

            switch (active) {
                case SpellCheckStatus.ACTIVE:
                    // If the lang is not visible make it visible now
                    if (!this.is_lang_visible) {
                        set_lang_visible(true);
                    }
                    break;
                case SpellCheckStatus.INACTIVE:
                    break;
            }

            update_images();
            this.enabled_changed(active == SpellCheckStatus.ACTIVE);
        }

        private void set_lang_visible(bool is_visible) {
            this.is_lang_visible = is_visible;

            update_images();
            if (!this.is_lang_visible &&
                this.lang_active == SpellCheckStatus.ACTIVE) {
                set_lang_active(SpellCheckStatus.INACTIVE);
            }

            visibility_changed(is_visible);
        }

        public void handle_activation(SpellCheckPopover spell_check_popover) {
            // Make sure that we do not enable the language when the user is just
            // trying to remove it from the list.
            if (!visible)
                return;

            switch (lang_active) {
                case SpellCheckStatus.ACTIVE:
                    set_lang_active(SpellCheckStatus.INACTIVE);
                    break;
                case SpellCheckStatus.INACTIVE:
                    set_lang_active(SpellCheckStatus.ACTIVE);
                    break;
            }
        }

        public bool is_row_visible(bool is_expanded) {
            return is_lang_visible || is_expanded;
        }

        private void on_visibility_clicked() {
            set_lang_visible(!this.is_lang_visible);
        }

    }

    public SpellCheckPopover(Application.Configuration config) {
        this.config = config;
        this.selected_rows = new GLib.GenericSet<string>(GLib.str_hash, GLib.str_equal);
        setup_popover();
    }

    // Static so that the list doesn't hold a reference to the popover,
    // which would then never be released
    private static bool filter_function(Gtk.ListBoxRow row) {
        var popover = row.get_ancestor(
            typeof(SpellCheckPopover)
        ) as SpellCheckPopover;
        if (popover == null) {
            return true;
        }
        string text = popover.search_box.text.strip();
        // Search in all languages, not just those in the list
        var lang_row = (SpellCheckLangRow) row;
        return (
            lang_row.is_row_visible(text != "") && lang_row.match_filter(text)
        );
    }

    private void setup_popover() {
        // We populate the popover with the list of languages that the user wants to see
        string[] languages = Util.I18n.get_available_dictionaries();
        string[] enabled_langs = this.config.get_spell_check_languages();
        string[] visible_langs = this.config.get_spell_check_visible_languages();

        var content = new Gtk.Box(VERTICAL, 6);
        search_box = new Gtk.SearchEntry();
        search_box.set_placeholder_text(_("Search for more languages"));
        search_box.search_changed.connect(on_search_box_changed);
        search_box.stop_search.connect(popdown);
        search_box.set_key_capture_widget(this);
        content.append(search_box);

        view = new Gtk.ScrolledWindow();
        view.hscrollbar_policy = NEVER;
        view.vexpand = true;

        var placeholder = new Gtk.Label(
            /// Translators: Displayed when a search for spell checking
            /// languages did not find any
            _("No languages found")
        );
        placeholder.add_css_class("dimmed");

        langs_list = new Gtk.ListBox();
        langs_list.selection_mode = NONE;
        langs_list.add_css_class("navigation-sidebar");
        langs_list.set_placeholder(placeholder);
        foreach (string lang in languages) {
            SpellCheckLangRow row = new SpellCheckLangRow(
                lang,
                lang in enabled_langs,
                lang in visible_langs
            );
            langs_list.append(row);

            if (row.is_lang_active())
                selected_rows.add(lang);

            row.enabled_changed.connect(this.on_row_enabled_changed);
            row.visibility_changed.connect(this.on_row_visibility_changed);
        }
        langs_list.row_activated.connect(on_row_activated);
        view.child = langs_list;

        content.append(view);

        langs_list.set_filter_func(filter_function);

        this.child = content;
        this.set_size_request(300, 350);
    }

    public override void map() {
        search_box.text = "";
        langs_list.invalidate_filter();
        base.map();
        // Make sure that the search box does not get the focus first. We want it to have it only
        // if the user wants to perform an extended search.
        langs_list.child_focus(TAB_FORWARD);
    }

    private void on_row_activated(Gtk.ListBoxRow row) {
        SpellCheckLangRow r = row as SpellCheckLangRow;
        r.handle_activation(this);
        // Make sure that we update the visible languages based on the
        // possibly updated is_lang_visible_properties.
        langs_list.invalidate_filter();
    }

    private void on_search_box_changed() {
        langs_list.invalidate_filter();
    }

    private void on_row_enabled_changed(SpellCheckLangRow row,
                                        bool is_active) {
        string lang = row.lang_code;
        if (is_active) {
            selected_rows.add(lang);
        } else {
            selected_rows.remove(lang);
        }

        // Signal that the selection has changed
        string[] active_langs = {};
        selected_rows.foreach((lang) => active_langs += lang);
        this.selection_changed(active_langs);
    }

    private void on_row_visibility_changed(SpellCheckLangRow row,
                                           bool is_visible) {
        langs_list.invalidate_filter();

        string[] visible_langs = this.config.get_spell_check_visible_languages();
        string lang = row.lang_code;
        if (is_visible) {
            if (!(lang in visible_langs)) {
                visible_langs += lang;
            }
        } else {
            string[] new_langs = {};
            foreach (string lang_code in visible_langs) {
                if (lang != lang_code) {
                    new_langs += lang_code;
                }
            }
            visible_langs = new_langs;
        }
        this.config.set_spell_check_visible_languages(visible_langs);
    }

}
