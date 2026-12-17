/*
 * Copyright 2016 Software Freedom Conservancy Inc.
 * Copyright 2016,2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Displays the messages in a conversation and in-window composers.
 */
[GtkTemplate (ui = "/org/gnome/Geary/conversation-viewer.ui")]
public class ConversationViewer : Adw.Bin, Geary.BaseInterface {

    /**
     * The current conversation listbox, if any.
     */
    public ConversationListBox? current_list {
        get; private set; default = null;
    }

    /** Returns the currently displayed composer if any. */
    public Composer.Widget? current_composer {
        get; private set; default = null;
    }

    /**
     * The most recent web view created in this viewer.
     *
     * Keep the last created web view around so others can share the
     * same WebKitGTK WebProcess.
     */
    internal ConversationWebView? previous_web_view { get; set; default = null; }

    /**
     * Determines if the viewer is too narrow for all header bar buttons.
     *
     * If so, most of them are shown in a bar at the bottom instead.
     */
    public bool compact { get; set; default = false; }

    private Application.Configuration config;

    private Gee.Set<Geary.App.Conversation>? selection_while_composing = null;
    private bool was_selection_automatic = false;

    [GtkChild] public unowned Components.ConversationHeaderBar headerbar;

    /** The conversation actions shown at the bottom when compact. */
    [GtkChild] public unowned Components.ConversationActions bottom_actions;

    [GtkChild] private unowned Adw.ToolbarView toolbar_view;

    [GtkChild] private unowned Gtk.Stack stack;

    // Stack pages
    [GtkChild] private unowned Adw.Spinner loading_page;
    [GtkChild] private unowned Adw.Bin blank_page;
    [GtkChild] private unowned Adw.StatusPage no_conversations_page;
    [GtkChild] private unowned Gtk.Box conversation_page;
    [GtkChild] private unowned Adw.StatusPage multiple_conversations_page;
    [GtkChild] private unowned Adw.Bin composer_page;

    [GtkChild] private unowned Adw.WrapBox label_box;

    [GtkChild] private unowned Gtk.ScrolledWindow conversation_scroller;

    [GtkChild] internal unowned Gtk.SearchBar conversation_find_bar;

    [GtkChild] internal unowned Gtk.SearchEntry conversation_find_entry;
    private Components.EntryUndo conversation_find_undo;

    [GtkChild] private unowned Gtk.Button conversation_find_next;

    [GtkChild] private unowned Gtk.Button conversation_find_prev;


    /* Emitted when a new conversation list was added to this view. */
    public signal void conversation_added(ConversationListBox list);

    /* Emitted when a new conversation list was removed from this view. */
    public signal void conversation_removed(ConversationListBox list);

    /** Emitted when the user activated one of the conversation's labels. */
    public signal void label_activated(Geary.EmailLabel label);

    /** Emitted when the user wants a label to be removed. */
    public signal void label_removed(Geary.App.Conversation conversation,
                                     Geary.EmailLabel label);


    static construct {
        set_css_name("geary-conversation-viewer");
    }

    /**
     * Constructs a new conversation view instance.
     */
    public ConversationViewer(Application.Configuration config) {
        base_ref();
        this.config = config;

        this.conversation_find_undo = new Components.EntryUndo(
            this.conversation_find_entry
        );

        // XXX Do this in Glade when possible.
        this.conversation_find_bar.connect_entry(this.conversation_find_entry);

        this.bind_property("compact", this.headerbar, "compact", SYNC_CREATE);
        this.notify["compact"].connect(update_bottom_bar);
        this.notify["current-composer"].connect(update_bottom_bar);
        this.stack.notify["visible-child"].connect(update_bottom_bar);

        var key = new Gtk.EventControllerKey();
        key.key_pressed.connect(on_key_pressed);
        add_controller(key);
    }

    ~ConversationViewer() {
        base_unref();
    }

    /**
     * Puts the view into composer mode, showing a full-height composer.
     */
    public void do_compose(Composer.Widget composer) {
        var main_window = get_root() as Application.MainWindow;
        if (main_window != null) {
            Composer.Box box = new Composer.Box(
                composer, this.headerbar
            );
            this.current_composer = composer;

            // XXX move the ConversationListView management code into
            // MainWindow or somewhere more appropriate
            ConversationList.View conversation_list = main_window.conversation_list_view;
            this.selection_while_composing = conversation_list.selected;
            this.was_selection_automatic = conversation_list.is_selection_automatic;
            conversation_list.unselect_all();

            box.vanished.connect(on_composer_closed);
            this.composer_page.child = box;
            set_visible_child(this.composer_page);
            composer.update_window_title();
        }
    }

    /**
     * Puts the view into composer mode, showing an embedded composer.
     */
    public void do_compose_embedded(Composer.Widget composer,
                                    Geary.Email? referred) {
        this.current_composer = composer;
        Composer.Embed embed = new Composer.Embed(
            referred,
            composer,
            this.conversation_scroller
        );
        embed.vanished.connect(on_composer_closed);

        // We need to temporarily disable kinetic scrolling so that if
        // it still has some momentum when the composer is inserted
        // and scrolled to, it won't jump away again. See Bug 778027.
        var kinetic = this.conversation_scroller.kinetic_scrolling;
        if (kinetic) this.conversation_scroller.kinetic_scrolling = false;

        if (this.current_list != null) {
            this.current_list.add_embedded_composer(
                embed,
                composer.saved_id != null
            );
            composer.update_window_title();
        }

        if (kinetic) this.conversation_scroller.kinetic_scrolling = true;
    }

    /**
     * Shows the loading UI.
     */
    public void show_loading() {
        set_visible_child(this.loading_page);
    }

    /**
     * Shows no UI at all, for when there are no conversations to select.
     */
    public void show_nothing() {
        set_visible_child(this.blank_page);
    }

    /**
     * Shows the UI when no conversations have been selected
     */
    public void show_none_selected() {
        set_visible_child(this.no_conversations_page);
    }

    /**
     * Shows the UI when multiple conversations have been selected
     */
    public void show_multiple_selected(int count) {
        this.multiple_conversations_page.title = ngettext(
            /// Translators: Title label for placeholder when multiple
            /// conversations have been selected, the substitution is
            /// their number
            "%d Conversation Selected",
            "%d Conversations Selected",
            count
        ).printf(count);
        set_visible_child(this.multiple_conversations_page);
    }

    /** Shows and focuses the find entry. */
    public void enable_find() {
        this.conversation_find_bar.set_search_mode(true);
        this.conversation_find_entry.grab_focus();
    }

    /**
     * Shows the next or previous match when finding something.
     *
     * If nothing is being looked for, this shows the find entry.
     */
    public void find_next_match(bool is_forward) {
        if (!this.conversation_find_bar.search_mode_enabled) {
            enable_find();
        } else if (this.current_list != null) {
            if (is_forward) {
                this.current_list.search.show_next_match.begin();
            } else {
                this.current_list.search.show_previous_match.begin();
            }
        }
    }

    /**
     * Shows a conversation in the viewer.
     */
    public async void load_conversation(Geary.App.Conversation conversation,
                                        Gee.Collection<Geary.EmailIdentifier> scroll_to,
                                        Geary.App.EmailStore store,
                                        Application.ContactStore contacts,
                                        bool start_mark_timer)
        throws GLib.Error {
        // Otherwise the focus ends up somewhere random, e.g. on a toast
        var window = get_root() as Gtk.Window;
        Gtk.Widget? focus = window != null ? window.get_focus() : null;
        bool had_focus = (
            focus != null &&
            this.current_list != null &&
            focus.is_ancestor(this.current_list)
        );
        var old_viewport = remove_current_list();

        ConversationListBox new_list = new ConversationListBox(
            conversation,
            !start_mark_timer,
            store,
            contacts,
            this.config,
            this.conversation_scroller.get_vadjustment()
        );

        // Need to fire this signal early so the the controller
        // can hook in to its signals to catch any emails added
        // during loading.
        this.conversation_added(new_list);

        // Also set up find infrastructure early so matching emails
        // are expanded and highlighted as they are added.
        this.conversation_find_next.set_sensitive(false);
        this.conversation_find_prev.set_sensitive(false);
        new_list.search.matches_updated.connect((count) => {
                bool found = count > 0;
                if (found) {
                    this.conversation_find_entry.remove_css_class("error");
                }
                this.conversation_find_next.sensitive = found;
                this.conversation_find_prev.sensitive = found;
            });
        add_new_list(new_list);
        set_visible_child(this.conversation_page);

        // Highlight matching terms from find if active, otherwise
        // from the search folder if that's where we are at
        var query = get_find_search_query(conversation.base_folder.account);
        if (query == null) {
            var search_folder = conversation.base_folder as Geary.App.SearchFolder;
            if (search_folder != null) {
                query = search_folder.query;
            }
        }

        yield new_list.load_conversation(scroll_to, query);
        if (had_focus && new_list == this.current_list) {
            new_list.child_focus(TAB_FORWARD);
        }
        old_viewport = null;
    }

    // Add a new conversation list to the UI
    private void add_new_list(ConversationListBox list) {
        this.current_list = list;
        list.show();

        list.conversation.labels_changed.connect(update_labels);
        update_labels();

        // Manually create a Viewport with scroll_to_focus disabled so
        // changing focus (e.g. when an info bar closes) does not cause
        // jumpy scrolling when a row or its web_view is larger than the
        // viewport.
        Gtk.Viewport viewport = new Gtk.Viewport(null, null);
        viewport.scroll_to_focus = false;
        viewport.child = list;

        this.conversation_scroller.child = viewport;
    }

    // Remove any existing conversation list, cancelling its loading
    private Gtk.Widget remove_current_list() {
        // Remove the viewport that contains the current list
        Gtk.Widget? scrolled_child = this.conversation_scroller.get_child();
        if (scrolled_child != null) {
            this.conversation_scroller.child = null;
        }

        // Reset the scrollbars to their initial positions
        this.conversation_scroller.hadjustment.set_value(0);
        this.conversation_scroller.vadjustment.set_value(0);

        if (this.current_list != null) {
            this.current_list.cancel_conversation_load();
            this.conversation_removed(this.current_list);
            this.current_list.conversation.labels_changed.disconnect(
                update_labels
            );
            this.current_list = null;
        }
        return scrolled_child;
    }

    public Gtk.Widget get_visible_child() {
        return this.stack.visible_child;
    }

    /**
     * Sets the currently visible page of the stack.
     */
    private void set_visible_child(Gtk.Widget widget) {
        debug("Showing: %s", widget.get_name());
        Gtk.Widget current = get_visible_child();
        if (current == this.conversation_page) {
            if (widget != this.conversation_page) {
                // By removing the current list, any load it is currently
                // performing is also cancelled, which is important to
                // avoid a possible crit warning when switching folders,
                // etc.
                remove_current_list();
            }
        }
        this.stack.set_visible_child(widget);
    }

    /** Updates the chips to match the current conversation's labels. */
    private void update_labels() {
        var labels = new Gee.ArrayList<Geary.EmailLabel>();
        if (this.current_list != null) {
            labels.add_all_iterator(
                this.current_list.conversation.get_labels().filter(
                    (label) => label.is_shown_on_email
                )
            );
        }

        // Keep existing chips, so that the focus isn't lost
        var window = get_root() as Gtk.Window;
        Gtk.Widget? focus = window != null ? window.get_focus() : null;
        bool had_focus = false;
        Gtk.Widget? to_focus = null;
        var chips = new Gee.HashMap<Geary.EmailLabel,Components.LabelChip>();
        Gtk.Widget? child = this.label_box.get_first_child();
        while (child != null) {
            Gtk.Widget? next = child.get_next_sibling();
            var chip = (Components.LabelChip) child;
            if (chip.label in labels) {
                chip.update();
                chips.set(chip.label, chip);
                if (!had_focus || to_focus == null) {
                    to_focus = chip;
                }
            } else {
                if (focus != null && focus.is_ancestor(chip)) {
                    had_focus = true;
                    to_focus = next;
                }
                this.label_box.remove(chip);
            }
            child = next;
        }

        Components.LabelChip? previous = null;
        foreach (var label in labels) {
            var chip = chips.get(label);
            if (chip == null) {
                chip = new_label_chip(label);
                this.label_box.insert_child_after(chip, previous);
            } else {
                this.label_box.reorder_child_after(chip, previous);
            }
            previous = chip;
        }
        this.label_box.visible = !labels.is_empty;

        if (had_focus && this.current_list != null) {
            (to_focus ?? this.current_list).child_focus(TAB_FORWARD);
        }
    }

    private Components.LabelChip new_label_chip(Geary.EmailLabel label) {
        var chip = new Components.LabelChip(label);
        chip.activated.connect((chip) => label_activated(chip.label));
        chip.removed.connect((chip) => {
                if (this.current_list != null) {
                    label_removed(this.current_list.conversation, chip.label);
                }
            });
        return chip;
    }

    private void update_bottom_bar() {
        // A composer has its own actions, and needs the space
        var page = this.stack.visible_child;
        this.toolbar_view.reveal_bottom_bars = (
            this.compact &&
            this.current_composer == null &&
            (page == this.conversation_page ||
             page == this.multiple_conversations_page)
        );
    }

    private async void update_find_results() {
        ConversationListBox? list = this.current_list;
        if (list != null) {
            try {
                var query = get_find_search_query(
                    list.conversation.base_folder.account
                );
                if (query != null) {
                    bool found = yield list.search.highlight_matching_email(
                        query, true
                    );
                    if (!found) {
                        this.conversation_find_entry.add_css_class("error");
                    }
                }
            } catch (GLib.IOError.CANCELLED err) {
                // All good, the text was changed again
            } catch (GLib.Error err) {
                warning("Error updating find results: %s", err.message);
            }
        }
    }

    private Geary.SearchQuery? get_find_search_query(Geary.Account account)
        throws GLib.Error {
        Geary.SearchQuery? query = null;
        if (this.conversation_find_bar.get_search_mode()) {
            string text = this.conversation_find_entry.get_text().strip();
            // Require find string of at least two chars to avoid
            // opening every message in the conversation as soon as
            // the user presses a key
            if (text.length >= 2) {
                var expr_factory = new Util.Email.SearchExpressionFactory(
                    this.config.get_search_strategy(),
                    account.information
                );
                query = account.new_search_query(
                    expr_factory.parse_query(text),
                    text
                );
            }
        }
        return query;
    }

    [GtkCallback]
    private void on_find_mode_changed(Object obj, ParamSpec param) {
        if (this.current_list != null) {
            if (this.conversation_find_bar.get_search_mode()) {
                // Find became enabled
                ConversationEmail? email_view =
                    this.current_list.get_selection_view();
                if (email_view != null) {
                    email_view.get_selection_for_find.begin((obj, res) => {
                            string text = email_view.get_selection_for_find.end(res);
                            if (text != null) {
                                this.conversation_find_entry.set_text(text);
                                this.conversation_find_entry.select_region(0, -1);
                            }
                        });
                }
            } else {
                // Find became disabled, re-show search terms if any
                this.current_list.search.unmark_terms();
                Geary.App.SearchFolder? search_folder = (
                    this.current_list.conversation.base_folder
                    as Geary.App.SearchFolder
                );
                this.conversation_find_undo.reset();
                if (search_folder != null) {
                    Geary.SearchQuery? query = search_folder.query;
                    if (query != null) {
                        this.current_list.search.highlight_matching_email.begin(
                            query,
                            true
                        );
                    }
                }
            }
        }
    }

    [GtkCallback]
    private void on_find_text_changed(Gtk.SearchEntry entry) {
        this.conversation_find_next.set_sensitive(false);
        this.conversation_find_prev.set_sensitive(false);
        this.conversation_find_entry.remove_css_class("error");
        if (this.current_list != null) {
            this.current_list.search.unmark_terms();
        }
        this.update_find_results.begin();
    }

    [GtkCallback]
    private void on_find_next(Gtk.Widget source) {
        find_next_match(true);
    }

    [GtkCallback]
    private void on_find_prev(Gtk.Widget source) {
        find_next_match(false);
    }

    private bool on_key_pressed(uint keyval,
                                uint keycode,
                                Gdk.ModifierType state) {
        if (keyval == Gdk.Key.Escape && this.current_composer != null) {
            // This discards the composer when it has the focus. If
            // something else in here has it, it would otherwise go back
            // to the conversation list, closing the composer as well.
            this.current_composer.set_focus();
            if (this.current_list != null) {
                this.current_list.scroll_to_composer();
            }
            return Gdk.EVENT_STOP;
        }
        return Gdk.EVENT_PROPAGATE;
    }

    private void on_composer_closed() {
        this.current_composer = null;
        if (get_visible_child() == this.composer_page) {
            set_visible_child(this.conversation_page);
            this.composer_page.child = null;

            // Restore the old selection
            var main_window = get_root() as Application.MainWindow;
            if (main_window != null) {
                main_window.update_title();

                if (this.selection_while_composing != null) {
                    var conversation_list = main_window.conversation_list_view;
                    if (this.selection_while_composing.is_empty) {
                        conversation_list.conversations_selected(
                            this.selection_while_composing, false
                        );
                    } else {
                        conversation_list.select_conversations(
                            this.selection_while_composing,
                            this.was_selection_automatic
                        );
                    }

                    this.selection_while_composing = null;
                }

                // Otherwise GTK picks one of the header bar's buttons
                if (main_window.is_conversation_list_shown) {
                    main_window.conversation_list_view.grab_focus();
                }
            }
        }
    }
}
