/*
 * Copyright 2016 Software Freedom Conservancy Inc.
 * Copyright 2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

public class SearchBar : Adw.Bin {

    /// Translators: Search entry placeholder text
    private const string DEFAULT_SEARCH_TEXT = _("Search");

    private unowned Gtk.SearchBar search_bar;
    public bool search_mode_enabled {
        get { return this.search_bar.search_mode_enabled; }
        set { this.search_bar.search_mode_enabled = value; }
    }

    public Gtk.SearchEntry entry {
        get; private set; default = new Gtk.SearchEntry();
    }

    /** Chips to filter the search with. */
    public Components.SearchFilters filters { get; private set; }

    /** Determines if a server is being asked for more results. */
    public bool is_searching_server { get; private set; default = false; }

    private Adw.Spinner server_spinner = new Adw.Spinner();
    private Gee.List<Application.AccountContext> contexts =
        new Gee.ArrayList<Application.AccountContext>();
    private bool is_updating_entry = false;

    private Components.EntryUndo search_undo;
    private Geary.Account? current_account = null;
    private Geary.Engine engine;

    public signal void search_text_changed(string search_text);

    /** Fired when the results are those for the current query. */
    public signal void results_updated();

    /** Fired when the results should be focused. */
    public signal void focus_results();


    public SearchBar(Geary.Engine engine, Application.Configuration config) {
        var bar = new Gtk.SearchBar();
        this.search_bar = bar;
        this.child = bar;

        this.engine = engine;
        this.search_undo = new Components.EntryUndo(this.entry);

        search_bar.notify["search-mode-enabled"].connect(on_search_mode_changed);

        this.entry.update_property(Gtk.AccessibleProperty.LABEL, _("Search"));
        this.entry.search_changed.connect(() => {
            search_text_changed(this.entry.text);
        });
        this.entry.activate.connect(() => {
            search_text_changed(this.entry.text);
        });
        this.entry.placeholder_text = DEFAULT_SEARCH_TEXT;

        // Would otherwise move to the filters, which are less likely to
        // be what is wanted next. Tab still does that.
        var keys = new Gtk.ShortcutController();
        keys.add_shortcut(
            new Gtk.Shortcut(
                new Gtk.KeyvalTrigger(Gdk.Key.Down, 0),
                new Gtk.CallbackAction(on_down_shortcut)
            )
        );
        this.entry.add_controller(keys);

        this.filters = new Components.SearchFilters(config);
        this.filters.query_changed.connect(on_query_changed);
        this.entry.changed.connect(() => {
            if (!this.is_updating_entry) {
                this.filters.update(this.entry.text);
            }
        });

        // The inner bar only does this for the entry. In a narrow window
        // it would go back to the folder list instead.
        var filter_keys = new Gtk.ShortcutController();
        filter_keys.add_shortcut(
            new Gtk.Shortcut(
                new Gtk.KeyvalTrigger(Gdk.Key.Escape, 0),
                new Gtk.CallbackAction(on_escape_shortcut)
            )
        );
        this.filters.add_controller(filter_keys);

        // In the entry since anywhere else it would move the results
        this.server_spinner.halign = END;
        this.server_spinner.valign = CENTER;
        this.server_spinner.margin_end = 36;
        this.server_spinner.visible = false;
        /// Translators: Tooltip of the spinner shown while a server
        /// is being asked for mail that isn't stored on the computer
        this.server_spinner.tooltip_text = _("Looking for older mail on the server");
        var overlay = new Gtk.Overlay();
        overlay.child = this.entry;
        overlay.add_overlay(this.server_spinner);

        var column = new Adw.Clamp();
        column.maximum_size = 400;
        column.child = overlay;

        on_information_changed();

        search_bar.connect_entry(this.entry);

        var box = new Gtk.Box(VERTICAL, 6);
        box.append(column);
        box.append(this.filters);
        search_bar.child = box;
    }

    /**
     * Shows the bar and focuses its entry.
     *
     * This must not be done when grabbing the focus, since GTK also
     * does that for the parents of a focused widget being hidden, so
     * the bar could not be closed.
     */
    public void start_search() {
        this.search_mode_enabled = true;
        Gtk.Widget? focus = this.entry.get_focus_child();
        if (focus == null || !focus.has_focus) {
            this.entry.grab_focus();
            // There may be an old search, so let typing replace it
            this.entry.select_region(0, -1);
        }
    }

    /** Removes all filters from the search, but not other text. */
    public void clear_filters() {
        on_query_changed(this.filters.get_unfiltered_query());
    }

    /** Sets the account to be searched and its context. */
    public void set_account(Geary.Account? account,
                            Gee.Collection<Application.AccountContext> contexts) {
        if (this.current_account == account &&
            this.contexts.size == contexts.size &&
            this.contexts.contains_all(contexts)) {
            // Would otherwise close an open popover of a filter
            on_information_changed();
            return;
        }

        if (current_account != null) {
            current_account.information.changed.disconnect(
                on_information_changed
            );
        }

        if (account != null) {
            account.information.changed.connect(
                on_information_changed
            );
        }

        current_account = account;
        foreach (var context in this.contexts) {
            context.search.notify["is-searching-remote"].disconnect(
                on_searching_remote_changed
            );
            context.search.notify["is-searching-local"].disconnect(
                on_searching_local_changed
            );
        }
        this.contexts = new Gee.ArrayList<Application.AccountContext>();
        this.contexts.add_all(contexts);
        foreach (var context in this.contexts) {
            context.search.notify["is-searching-remote"].connect(
                on_searching_remote_changed
            );
            context.search.notify["is-searching-local"].connect(
                on_searching_local_changed
            );
        }
        this.filters.set_accounts(this.contexts);
        on_searching_remote_changed();

        on_information_changed(); // Set new account name.
    }

    // These are static since the actions would otherwise keep the bar
    // alive

    private static bool on_down_shortcut(Gtk.Widget widget,
                                         GLib.Variant? args) {
        ((SearchBar) widget.get_ancestor(typeof(SearchBar))).focus_results();
        return Gdk.EVENT_STOP;
    }

    private static bool on_escape_shortcut(Gtk.Widget widget,
                                           GLib.Variant? args) {
        var bar = (SearchBar) widget.get_ancestor(typeof(SearchBar));
        bar.search_mode_enabled = false;
        return Gdk.EVENT_STOP;
    }

    private void on_information_changed() {
        if (this.engine.accounts_count < 2) {
            this.entry.placeholder_text = DEFAULT_SEARCH_TEXT;
        } else if (this.current_account == null) {
            this.entry.placeholder_text =
                /// Translators: Search entry placeholder
                _("Search all accounts");
            /// Translators: Search entry tooltip
            this.entry.tooltip_text = _("Search all mail in all accounts for keywords");
            return;
        } else {
            this.entry.placeholder_text =
                /// Translators: Search entry placeholder, string
                /// replacement is the name of an account
                _("Search %s account").printf(
                    this.current_account.information.display_name
                );
        }
        /// Translators: Search entry tooltip
        this.entry.tooltip_text = _("Search all mail in account for keywords");
    }

    private void on_searching_local_changed() {
        if (!Geary.traverse(this.contexts).any(
                (context) => context.search.is_searching_local
            )) {
            results_updated();
        }
    }

    private void on_searching_remote_changed() {
        this.is_searching_server = Geary.traverse(this.contexts).any(
            (context) => context.search.is_searching_remote
        );
        this.server_spinner.visible = this.is_searching_server;
    }

    private void on_query_changed(string query) {
        // This clears it first, which must not remove all chips
        this.is_updating_entry = true;
        this.entry.text = query;
        this.is_updating_entry = false;
        this.filters.update(query);
        this.entry.set_position(-1);
    }

    private void on_search_mode_changed() {
        // The inner bar also changes it by itself, e.g. on Escape
        notify_property("search-mode-enabled");
        if (!this.search_mode_enabled) {
            this.search_undo.reset();
        }
    }
}
