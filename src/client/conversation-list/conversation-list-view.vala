/*
 * Copyright © 2022 John Renner <john@jrenner.net>
 * Copyright © 2022 Cédric Bellegarde <cedric.bellegarde@adishatz.org>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Represents in folder conversations list.
 *
 */
[GtkTemplate (ui = "/org/gnome/Geary/conversation-list-view.ui")]
public class ConversationList.View : Adw.Bin, Geary.BaseInterface {

    /**
     * The fields that must be available on any ConversationMonitor
     * passed to ConversationList.View
     */
    public const Geary.Email.Field REQUIRED_FIELDS = (
        Geary.Email.Field.ENVELOPE |
        Geary.Email.Field.FLAGS |
        Geary.Email.Field.PROPERTIES
    );

    [CCode(notify = false)]
    public bool selection_mode_enabled {
        get {
            return this.list.get_selection_mode() == Gtk.SelectionMode.MULTIPLE;
        }
        set {
            Gtk.SelectionMode mode = value ? Gtk.SelectionMode.MULTIPLE : Gtk.SelectionMode.SINGLE;
            if (this.list.get_selection_mode() != mode) {
                this.list.set_selection_mode(mode);
                notify_property("selection-mode-enabled");
            }
        }
    }

    public Gee.Set<Geary.App.Conversation> selected {
        get; set; default = new Gee.HashSet<Geary.App.Conversation>();
    }

    /**
     * Determines if conversations may be selected automatically.
     *
     * This should be false if the selected conversation isn't being
     * displayed. If true, the user's preference is followed.
     */
    public bool autoselect { get; set; default = true; }

    /** Whether nobody asked for the current selection. */
    public bool is_selection_automatic { get; private set; default = false; }

    /** Determines if conversations are being selected automatically. */
    public bool should_autoselect {
        get { return this.autoselect && this.config.autoselect; }
    }

    private Application.Configuration config;

    private Gtk.GestureLongPress long_press_gesture;
    private Gdk.ModifierType last_modifier_type;
    // Set after a touch tap activation to suppress the one spurious deselection
    // that follows when GtkGestureLongPress (CAPTURE phase) cancels the touch
    // sequence, causing GtkListBox to fire selected_rows_changed(0) and disable
    // the action buttons.
    private bool inhibit_deselect_once = false;
    private bool is_selecting = false;
    private bool is_removing = false;
    // Set when the list was emptied while it had the focus
    private bool restore_focus = false;

    [GtkChild] public unowned Gtk.ScrolledWindow scrolled_window;

    [GtkChild] private unowned Gtk.ListBox list;

    /*
     * Use to restore selected row when exiting selection/edition
     */
    private Gtk.ListBoxRow? to_restore_row = null;

    public View(Application.Configuration config) {
        this.config = config;

        this.notify["selection-mode-enabled"].connect(on_selection_mode_changed);

        this.list.selected_rows_changed.connect(on_selected_rows_changed);
        this.list.row_activated.connect(on_row_activated);

        this.scrolled_window.vadjustment.value_changed.connect(maybe_load_more);
        this.scrolled_window.vadjustment.value_changed.connect(update_visible_conversations);

        this.long_press_gesture = new Gtk.GestureLongPress();
        this.long_press_gesture.propagation_phase = CAPTURE;
        this.long_press_gesture.pressed.connect((n_press, x, y) => {
            Row? row = (Row) this.list.get_row_at_y((int) y);
            if (row != null && !is_on_row_actions(row, x, y)) {
                this.list.unselect_all();
                this.selection_mode_enabled = true;
            }
        });
        this.list.add_controller(this.long_press_gesture);

        // Handled first since the list would select only that row
        var toggle_gesture = new Gtk.GestureClick();
        toggle_gesture.propagation_phase = CAPTURE;
        toggle_gesture.released.connect(on_toggle_gesture_released);
        this.list.add_controller(toggle_gesture);

        var events = new Gtk.EventControllerLegacy();
        events.propagation_phase = CAPTURE;
        events.event.connect(on_list_event);
        this.list.add_controller(events);

        var drag_source = new Gtk.DragSource();
        drag_source.actions = COPY | MOVE;
        drag_source.prepare.connect(on_drag_prepare);
        this.list.add_controller(drag_source);
    }

    static construct {
        set_css_name("conversation-list");
    }

    // -------
    //   UI
    // -------

    /**
     * Updates the display of the received time on each list row.
     *
     * Because the received time is displayed as relative to the current time,
     * it must be periodically updated. ConversationList.View does not do this
     * automatically but instead it must be externally scheduled
     */
    public void refresh_times() {
        int i = 0;
        Row? row = this.list.get_row_at_index(0) as Row;
        while (row != null) {
            row.refresh_time();
            i++;
            row = this.list.get_row_at_index(i) as Row;
        }
    }

    // -------------------
    //  Model Management
    // -------------------

    /**
     * The currently bound model
     */
    private Model? model;

    // Set if conversations of several accounts may be shown
    private bool is_merged = false;

    /** Determines if there are older conversations to be shown. */
    public bool can_load_more {
        get { return this.model != null && this.model.can_load_more; }
    }

    /** The number of conversations in the list. */
    public uint conversation_count {
        get { return this.model != null ? this.model.get_n_items() : 0; }
    }

    /**
     * Determines if conversations are held back for other monitors.
     *
     * This is only the case shortly after {@link set_merged_monitors}.
     */
    public bool is_waiting_for_monitors {
        get {
            return (
                this.is_merged &&
                this.model != null &&
                this.model.is_waiting
            );
        }
    }

    /**
     * Emitted when more conversations were loaded into a merged list.
     *
     * This is not emitted for each of its monitors' signals, but also
     * when there are more since all monitors have been loaded.
     */
    public signal void merged_conversations_loaded();

    /**
     * Set the conversation monitor which the listview is displaying
     */
    public void set_monitor(Geary.App.ConversationMonitor? monitor) {
        this.is_merged = false;
        set_model(monitor != null ? new Model(monitor) : null);
    }

    /**
     * Displays conversations from a number of monitors.
     *
     * Their accounts are shown as well. Use {@link add_merged_monitor} to
     * add them and {@link set_awaiting_monitors} once that is done.
     */
    public void set_merged_monitors() {
        this.is_merged = true;
        var model = new Model.merged();
        model.is_awaiting_sources = true;
        set_model(model);
    }

    /** Also displays the conversations from another monitor. */
    public void add_merged_monitor(Geary.App.ConversationMonitor monitor) {
        this.model.add_monitor(monitor);
    }

    /** Sets if more monitors are known to be added soon. */
    public void set_awaiting_monitors(bool is_awaiting) {
        if (this.model.is_awaiting_sources != is_awaiting) {
            this.model.is_awaiting_sources = is_awaiting;
        }
    }

    /** Stops displaying conversations from a monitor. */
    public void remove_merged_monitor(Geary.App.ConversationMonitor monitor) {
        this.expected_removals.clear();
        this.model.remove_monitor(monitor);
    }

    /**
     * Informs the list that the user is acting on some conversations.
     *
     * If the selected one goes away for any other reason, e.g. since
     * that was done elsewhere, then nobody has asked for what gets
     * selected instead.
     */
    public void expect_removal(
        Gee.Collection<Geary.App.Conversation> conversations
    ) {
        this.expected_removals.clear();
        this.expected_removals.add_all(conversations);
        this.expected_until = (
            GLib.get_monotonic_time() + EXPECT_REMOVAL_USEC
        );
    }

    private void set_model(Model? model) {
        this.expected_removals.clear();
        // A row that is gone still claims to be selected
        this.autoselected_row = null;
        if (this.model != null) {
            this.model.conversations_loaded.disconnect(on_conversations_loaded);
            this.model.items_removed.disconnect(on_conversations_removed);
            this.model.item_moving.disconnect(on_conversation_moving);
            this.model.conversation_updated.disconnect(on_conversation_updated);
            this.model.close();
        }
        if (model == null) {
            // Otherwise removing the focused row would move the focus
            // somewhere random, e.g. to the undo button of a toast
            this.restore_focus = has_focus_within();
            this.model = null;
            // The list would keep a reference to this if given a
            // function, but never release it without a model
            this.list.bind_model(null, null);
            if (this.restore_focus) {
                this.list.grab_focus();
            }
        } else {
            this.model = model;
            this.list.bind_model(this.model, row_factory);
            this.model.conversations_loaded.connect(on_conversations_loaded);
            this.model.items_removed.connect(on_conversations_removed);
            this.model.item_moving.connect(on_conversation_moving);
            this.model.conversation_updated.connect(on_conversation_updated);
        }
    }

    /**
     * Attempt to load more conversations from the current monitor
     */
    public void load_more(int request) {
        if (model != null) {
            model.load_more(request);
        }
    }

    public void scroll(Gtk.ScrollType scroll_type) {
        Gtk.ListBoxRow row = this.list.get_selected_row();

        if (row == null) {
            return;
        }

        int index = row.get_index();
        if (scroll_type == Gtk.ScrollType.STEP_UP) {
            row = this.list.get_row_at_index(index - 1);
        } else {
            row = this.list.get_row_at_index(index + 1);
        }

        if (row != null) {
            this.list.select_row(row);
        }
    }

    private Gtk.Widget row_factory(Object convo_obj) {
        var convo = (Geary.App.Conversation) convo_obj;
        var row = new Row(
            config, convo, this.selection_mode_enabled, this.is_merged
        );
        row.toggle_flag.connect(on_toggle_flags);
        row.toggle_selection.connect(on_toggle_selection);
        row.action_activated.connect(on_row_action_activated);
        return row;
    }


    // --------------------
    //  Right-click Popup
    // --------------------
    private void context_menu(Row row, Gdk.Rectangle? rect=null) {
        if (!row.is_selected()) {
            this.list.unselect_all();
            this.list.select_row(row);
        }

        var popup_menu = construct_popover(row, this.list.get_selected_rows().length());
        if (rect != null) {
            popup_menu.set_pointing_to(rect);
        }
        popup_menu.popup();
    }

    /**
     * Shows a popover for the selected conversations.
     *
     * The popover is destroyed when closed. Returns false if no
     * selected conversation is visible.
     */
    public bool show_popover(Gtk.Popover popover) {
        var selected = this.list.get_selected_rows();
        Gtk.ListBoxRow? row = selected != null ? selected.data : null;
        if (row == null || !row.get_mapped()) {
            return false;
        }
        popover.set_parent(row);
        popover.closed.connect(() => {
            GLib.Idle.add(() => {
                Util.Gtk.dispose_popover(popover);
                grab_focus();
                return GLib.Source.REMOVE;
            });
        });
        popover.popup();
        return true;
    }

    private Gtk.Popover construct_popover(Row row, uint selection_size) {
        GLib.Menu context_menu_model = new GLib.Menu();
        var main = get_root() as Application.MainWindow;

        if (main != null) {
            if (!main.is_shift_down) {
                context_menu_model.append(
                    /// Translators: Context menu item
                    ngettext(
                        "Move conversation to _Trash",
                        "Move conversations to _Trash",
                        selection_size
                    ),
                    Action.Window.prefix(
                        Application.MainWindow.ACTION_TRASH_CONVERSATION
                    )
                );
            } else {
                context_menu_model.append(
                    /// Translators: Context menu item
                    ngettext(
                        "_Delete conversation",
                        "_Delete conversations",
                        selection_size
                    ),
                    Action.Window.prefix(
                        Application.MainWindow.ACTION_DELETE_CONVERSATION
                    )
                );
            }
        }

        if (row.conversation.is_unread()) {
            context_menu_model.append(
                _("Mark as _Read"),
                Action.Window.prefix(
                    Application.MainWindow.ACTION_MARK_AS_READ
                )
            );
        }

        if (row.conversation.has_any_read_message()) {
            context_menu_model.append(
                _("Mark as _Unread"),
                Action.Window.prefix(
                    Application.MainWindow.ACTION_MARK_AS_UNREAD
                )
            );
        }

        if (row.conversation.is_flagged()) {
            context_menu_model.append(
                _("U_nstar"),
                Action.Window.prefix(
                    Application.MainWindow.ACTION_MARK_AS_UNSTARRED
                )
            );
        } else {
            context_menu_model.append(
                _("_Star"),
                Action.Window.prefix(
                    Application.MainWindow.ACTION_MARK_AS_STARRED
                )
            );
        }

        if ((row.conversation.base_folder.used_as != ARCHIVE) &&
            (row.conversation.base_folder.used_as != ALL_MAIL)) {
                context_menu_model.append(
                    ngettext(
                        "_Archive conversation",
                        "_Archive conversations",
                        selection_size
                    ),
                    Action.Window.prefix(
                        Application.MainWindow.ACTION_ARCHIVE_CONVERSATION
                    )
                );
        }

        Menu actions_section = new Menu();
        actions_section.append(
            _("_Reply"),
            Action.Window.prefix(
                Application.MainWindow.ACTION_REPLY_CONVERSATION
            )
        );
        actions_section.append(
            _("R_eply All"),
            Action.Window.prefix(
                Application.MainWindow.ACTION_REPLY_ALL_CONVERSATION
            )
        );
        actions_section.append(
            _("_Forward"),
            Action.Window.prefix(
                Application.MainWindow.ACTION_FORWARD_CONVERSATION
            )
        );
        context_menu_model.append_section(null, actions_section);

        var context_menu = new Gtk.PopoverMenu.from_model(context_menu_model);
        context_menu.set_parent(row);
        context_menu.closed.connect(() => {
            GLib.Idle.add(() => {
                if (context_menu.get_parent() != null) {
                    context_menu.unparent();
                }
                return GLib.Source.REMOVE;
            });
        });

        return context_menu;
    }

    // -------------------
    //  Selection
    // -------------------

    /**
     * Emitted when one or more conversations are selected
     */
    public signal void conversations_selected(Gee.Set<Geary.App.Conversation> selected,
                                              bool is_automatic);

    /**
     * Emitted when one conversation is activated
     */
    public signal void conversation_activated(Geary.App.Conversation activated,
                                              uint button);

    /**
     * Gets the conversations represented by the current selection in the ListBox
     */
    public Gee.Set<Geary.App.Conversation> get_selected_conversations() {
        var selected = new Gee.HashSet<Geary.App.Conversation>();

        foreach (var row in this.list.get_selected_rows()) {
            selected.add(((Row) row).conversation);
        }
        return selected;
    }

    /**
     * Selects the rows for a given collection of conversations
     *
     * If a conversation is not present in the ListBox, it is ignored.
     *
     * If is_automatic is true, this is not treated as something that
     * the user has asked for.
     */
    public void select_conversations(Gee.Collection<Geary.App.Conversation> selection,
                                     bool is_automatic = false) {
        if (selection.size > 1) {
            this.selection_mode_enabled = true;
        }

        // Only notify when done, not for each row
        this.is_selecting = true;
        int i = 0;
        Row? row = this.list.get_row_at_index(0) as Row;
        while (row != null) {
            Geary.App.Conversation conversation = row.conversation;
            if (selection.contains(conversation)) {
                this.list.select_row(row);
            } else if (selection.size > 1) {
                // May be left from before, e.g. when undoing something
                this.list.unselect_row(row);
            }
            i++;
            row = this.list.get_row_at_index(i) as Row;
        }
        this.is_selecting = false;
        this.is_autoselecting = is_automatic;
        on_selected_rows_changed();
        this.is_autoselecting = false;
    }

    /**
     * Activate currently selected row
     *
     * If more than one selected, activate the first one
     */
    public void activate_selected() {
        Gee.Set<Geary.App.Conversation> conversations = get_selected_conversations();
        if (!conversations.is_empty) {
            conversation_activated(conversations.to_array()[0], 1);
        }
    }

    /**
     * Selects all conversations
     */
    public void select_all() {
        this.selection_mode_enabled = true;
        this.list.select_all();
    }

    public override bool grab_focus() {
        // Doing this for the list would also select the focused row,
        // and hence unselect all others and open its conversation
        var selected = this.list.get_selected_rows();
        Gtk.ListBoxRow? row = (
            selected != null ? selected.data : this.list.get_row_at_index(0)
        );
        return row != null ? row.grab_focus() : this.list.grab_focus();
    }

    /**
     * Unselects all conversations
     */
    public void unselect_all() {
        this.list.unselect_all();
    }

    private bool selection_changed(Gee.Set<Geary.App.Conversation> selection) {
        bool changed = this.selected.size != selection.size;
        if (changed) {
            return true;
        }
        foreach (Geary.App.Conversation conversation in selection) {
            if (!this.selected.contains(conversation)) {
                changed = true;
            }
        }
        return changed;
    }

    private void restore_row() {
        if (this.to_restore_row != null) {
            // Workaround GTK issue, activating/selecting row while model is
            // updated scrolls to top
            GLib.Timeout.add(100, () => {
                // Not activated, since that would open it
                Gtk.ListBoxRow? row = this.to_restore_row;
                this.to_restore_row = null;
                if (row != null &&
                    row.parent == this.list &&
                    this.is_search_changed) {
                    autoselect_first();
                } else if (row != null && row.parent == this.list) {
                    this.is_autoselecting = this.is_restoring_automatic;
                    this.list.select_row(row);
                    this.is_autoselecting = false;
                    if (has_focus_within()) {
                        // GTK moved it when the old row was removed
                        row.grab_focus();
                    }
                } else if (this.selected.is_empty) {
                    // This was held back, see on_selected_rows_changed()
                    conversations_selected(this.selected, false);
                }
                return false;
            });
        }
    }

    // -----------------
    //  Button Actions
    // ----------------

    /**
     * Emitted when the user expresses intent to update the flags on a set of conversations
     */
    public signal void mark_conversations(Gee.Collection<Geary.App.Conversation> conversations,
                                          Geary.NamedFlag flag);


    private void on_toggle_flags(ConversationList.Row row, Geary.NamedFlag flag) {
        if (row.is_selected()) {
            mark_conversations(this.selected, flag);
        } else {
            mark_conversations(Geary.Collection.single(row.conversation), flag);
        }
    }

    /**
     * Emitted when a conversation should be acted on from its row.
     *
     * This is only about the given conversation, whether or not it or
     * any others are selected.
     */
    public signal void row_action(Geary.App.Conversation target,
                                  RowAction action);

    private void on_row_action_activated(Row row, RowAction action) {
        // That was not for the automatically selected one
        this.autoselected_row = null;
        this.unopened_target = (
            (action == ARCHIVE || action == TRASH || action == DELETE) &&
            this.is_selection_automatic && row.is_selected()
            ? row.conversation
            : null
        );
        row_action(row.conversation, action);
    }

    private void on_toggle_selection(ConversationList.Row row, bool active) {
        if (active) {
            this.list.select_row(row);
        } else {
            this.list.unselect_row(row);
        }
    }

    // ----------------
    //  Visibility
    // ---------------

    /**
     * If the number of pixels between the bottom of the viewport and the bottom of
     * of the listbox is less than LOAD_MORE_THRESHOLD, request more from the
     * monitor.
     */
    private double LOAD_MORE_THRESHOLD = 100;
    private int LOAD_MORE_COUNT = 50;

    /**
     * Called on scroll to possibly load more conversations from the model
     */
    private void maybe_load_more(Gtk.Adjustment adjustment) {
        double upper = adjustment.get_upper();
        double threshold = upper - adjustment.page_size - LOAD_MORE_THRESHOLD;

        if (this.is_visible() && adjustment.get_value() >= threshold) {
            this.load_more(LOAD_MORE_COUNT);
        }
        fill_gaps();
    }

    /** Loads what is missing among the conversations that can be seen. */
    private void fill_gaps() {
        if (this.is_merged && this.model != null) {
            Gtk.Adjustment adjustment = this.scrolled_window.vadjustment;
            Gtk.ListBoxRow? last = this.list.get_row_at_y(
                (int) (adjustment.value + adjustment.page_size)
            );
            this.model.fill_gaps(
                last != null ? last.get_index() : uint.MAX, LOAD_MORE_COUNT
            );
        }
    }

    /**
     * Time in milliseconds to delay updating the set of visible conversations.
     * If another update is triggered during this delay, it will be discarded
     * and the delay begins again.
     */
    private int VISIBILITY_UPDATE_DELAY_MS = 1000;

    /**
     * The set of all conversations currently displayed in the viewport
     */
    public Gee.Set<Geary.App.Conversation> visible_conversations {get; private set; default = new Gee.HashSet<Geary.App.Conversation>(); }
    private Geary.Scheduler.Scheduled? scheduled_visible_update;

    /**
     * Called on scroll to update the set of visible conversations
     */
    private void update_visible_conversations() {
        if(scheduled_visible_update != null) {
            scheduled_visible_update.cancel();
        }

        scheduled_visible_update = Geary.Scheduler.after_msec(VISIBILITY_UPDATE_DELAY_MS, () => {
            var visible = new Gee.HashSet<Geary.App.Conversation>();
            Gtk.ListBoxRow? first = this.list.get_row_at_y((int) this.scrolled_window.vadjustment.value);

            if (first == null) {
                this.visible_conversations = visible;
                return Source.REMOVE;
            }

            uint start_index = ((uint) first.get_index());
            uint end_index = uint.min(
                // Assume that all messages are the same height
                start_index + (uint) (this.scrolled_window.vadjustment.page_size / first.get_height()),
                this.model.get_n_items()
            );

            for (uint i = start_index; i < end_index; i++) {
                visible_conversations.add(
                    this.model.get_item(i) as Geary.App.Conversation
                );
            }

            this.visible_conversations = visible;
            return Source.REMOVE;
        }, GLib.Priority.DEFAULT_IDLE);
    }

    // ------------
    // Model
    // ------------
    private bool should_inhibit_autoactivate = false;

    // Folders are first shown as they were when last synchronised (if
    // ever), then get updated. So for a short while after the first
    // conversation was selected automatically, follow it if it changes
    // unless the user did something with the list in the meantime.
    private const int64 AUTOSELECT_SETTLE_USEC = 3 * 1000 * 1000;
    private Gtk.ListBoxRow? autoselected_row = null;

    // For how long an action may take to remove conversations
    private const int64 EXPECT_REMOVAL_USEC = 5 * 1000 * 1000;

    // Rows that were touched and may still seem to be hovered
    private Gee.List<Row> touched_rows = new Gee.LinkedList<Row>();

    // The one that was last prepared for being swiped
    private GLib.WeakRef swipeable_row;

    private int64 autoselect_settled = 0;
    private bool is_autoselecting = false;

    // Set until the user selects something in the new results
    private bool is_search_changed = false;

    // Such a conversation that was acted on from its row. If that makes
    // it go away, nobody has asked for the next one either.
    private Geary.App.Conversation? unopened_target = null;
    // Conversations that the user has acted on just now
    private Gee.Set<Geary.App.Conversation> expected_removals =
        new Gee.HashSet<Geary.App.Conversation>();
    private int64 expected_until = 0;
    private bool is_restoring_automatic = false;

    // What it was like before conversations are removed, in case that
    // doesn't end selection mode
    private bool had_selection = false;
    private Gtk.ListBoxRow? before_selecting_row = null;
    private bool was_automatic_before = false;
    private int restore_index = 0;
    // Whether something was already about to be selected by then
    private bool was_restoring = false;

    private Gtk.ListBoxRow? moving_row = null;
    private bool is_moving_selected = false;
    private bool is_moving_focused = false;

    /**
     * Informs the listbox to suppress autoactivate behavior on the next update
     */
    public void inhibit_next_autoselect() {
        should_inhibit_autoactivate = true;
    }

    /**
     * Informs the list that its contents are about to be replaced.
     *
     * When the selected conversation goes away because of that, what
     * gets selected instead was not asked for by the user, unlike when
     * they have e.g. archived it.
     */
    public void search_changed() {
        this.is_search_changed = true;
    }

    /**
     * Find a selectable conversation near current selection
     */
    private Gtk.ListBoxRow? get_next_conversation(bool asc=true) {
        int index = asc ? 0 : int.MAX;
        GLib.List<unowned Gtk.ListBoxRow> selected_rows;

        selected_rows = this.list.get_selected_rows();
        if (selected_rows.length() == 0 ) {
            return null;
        }

        foreach (var row in selected_rows) {
            if ((asc && row.get_index() > index) ||
                (!asc && row.get_index() < index)) {
                index = row.get_index();
            }
        }
        if (asc) {
            index += 1;
        } else {
            index -= 1;
        }
        Gtk.ListBoxRow? row = this.list.get_row_at_index(index);
        return row != null || !asc ? row : get_next_conversation(false);
    }

    private void on_conversations_loaded() {
        var first_row = this.list.get_row_at_index(0);
        uint selected = this.list.get_selected_rows().length();
        if (selected == 0 && !this.should_inhibit_autoactivate) {
            autoselect_first();
        } else if (selected == 1 &&
                   this.autoselected_row != null &&
                   this.autoselected_row.is_selected() &&
                   this.autoselected_row != first_row &&
                   GLib.get_monotonic_time() < this.autoselect_settled) {
            // The folder is still being updated and there is newer
            // mail than when the first one was selected
            autoselect_first();
        }

        this.should_inhibit_autoactivate = false;

        if (this.restore_focus && first_row != null) {
            this.restore_focus = false;
            if (has_focus_within()) {
                grab_focus();
            }
        }

        if (this.is_merged) {
            fill_gaps();
            merged_conversations_loaded();
        }
    }

    private bool has_focus_within() {
        var window = get_root() as Gtk.Window;
        Gtk.Widget? focus = window != null ? window.get_focus() : null;
        return (
            focus != null &&
            (focus == this.list || focus.is_ancestor(this.list))
        );
    }

    /** Selects the newest conversation, if allowed and there is any. */
    public void autoselect_first() {
        var first_row = this.list.get_row_at_index(0);
        if (this.should_autoselect && first_row != null) {
            this.autoselected_row = first_row;
            this.autoselect_settled = (
                GLib.get_monotonic_time() + AUTOSELECT_SETTLE_USEC
            );
            this.is_autoselecting = true;
            this.list.select_row(first_row);
            this.is_autoselecting = false;
        }
    }

    /*
     * Select next conversation
     */
    private void on_conversations_removed(bool start) {
        this.is_removing = start;
        if (start) {
            this.was_restoring = (
                this.to_restore_row != null &&
                this.selected.is_empty &&
                !this.selection_mode_enabled
            );
        }
        // Before model update, just find a conversation
        if (this.was_restoring) {
            // Selection mode was just left for an action, so this only
            // has to ensure that there is still something to restore
            if (start) {
                this.restore_index = this.to_restore_row.get_index();
                if (has_focus_within()) {
                    // See below
                    this.to_restore_row.grab_focus();
                }
            } else if (this.to_restore_row.parent != this.list) {
                this.to_restore_row = (
                    this.list.get_row_at_index(this.restore_index) ??
                    this.list.get_row_at_index(this.restore_index - 1)
                );
                this.is_restoring_automatic = true;
            }
            return;
        }
        if (start) {
            this.had_selection = !this.selected.is_empty;
            this.before_selecting_row = this.to_restore_row;
            this.was_automatic_before = this.is_restoring_automatic;
            this.to_restore_row = (
                this.should_autoselect ? get_next_conversation() : null
            );
            this.is_restoring_automatic = (
                !is_removal_expected() ||
                (this.unopened_target != null &&
                 this.unopened_target in this.selected)
            );
            this.unopened_target = null;
            // If the focused row gets removed, GTK focuses and hence
            // also selects the first one. That would open it and mark
            // it as read.
            Gtk.ListBoxRow? to_focus = (
                has_focus_within() ? get_next_conversation() : null
            );
            if (to_focus != null) {
                to_focus.grab_focus();
            }
        } else if (this.selection_mode_enabled) {
            if (this.had_selection &&
                this.list.get_selected_rows().length() == 0) {
                // Leaving it selects the next one
                this.selection_mode_enabled = false;
            } else {
                // Something else went away, or only what was selected of
                // one account so far
                this.to_restore_row = this.before_selecting_row;
                this.is_restoring_automatic = this.was_automatic_before;
            }
        // Set next conversation
        } else if (this.list.get_selected_rows().length() == 0) {
            restore_row();
        } else {
            this.to_restore_row = null;
            if (has_focus_within()) {
                // The selected one is still there
                grab_focus();
            }
        }
    }

    /**
     * Keeps the state of a row when its conversation is moved.
     *
     * The list box creates another row for it. If that was selected,
     * something else would be, and hence be opened.
     */
    private void on_conversation_moving(GLib.Object conversation, bool start) {
        Gtk.ListBoxRow? row = null;
        int index = 0;
        do {
            row = this.list.get_row_at_index(index++);
        } while (row != null && ((Row) row).conversation != conversation);
        if (row == null) {
            return;
        }

        if (start) {
            this.is_selecting = true;
            this.moving_row = row;
            this.is_moving_selected = row.is_selected();
            var window = get_root() as Gtk.Window;
            Gtk.Widget? focus = window != null ? window.get_focus() : null;
            this.is_moving_focused = (
                focus != null && (focus == row || focus.is_ancestor(row))
            );
            Gtk.ListBoxRow? other = (
                this.list.get_row_at_index(index) ??
                this.list.get_row_at_index(index - 2)
            );
            if (this.is_moving_focused && other != null) {
                // Otherwise GTK chooses one and also selects that
                other.grab_focus();
            }
        } else {
            if (this.is_moving_selected) {
                this.list.select_row(row);
            }
            if (this.is_moving_focused) {
                row.grab_focus();
            }
            if (this.to_restore_row == this.moving_row) {
                this.to_restore_row = row;
            }
            if (this.before_selecting_row == this.moving_row) {
                this.before_selecting_row = row;
            }
            if (this.autoselected_row == this.moving_row) {
                this.autoselected_row = row;
            }
            this.moving_row = null;
            this.is_selecting = false;
            on_selected_rows_changed();
        }
    }

    private bool is_removal_expected() {
        return (
            GLib.get_monotonic_time() < this.expected_until &&
            Geary.traverse(this.selected).any(
                (conversation) => conversation in this.expected_removals
            )
        );
    }

    /*
     * Update conversation row
     */
    private void on_conversation_updated(Geary.App.Conversation convo) {
        int i = 0;
        Row? row = this.list.get_row_at_index(0) as Row;
        while (row != null) {
            if (convo == row.conversation) {
                row.update();
            }

            i++;
            row = this.list.get_row_at_index(i) as Row;
        }
    }

    // ----------
    // Gestures
    // ----------

    /**
     * Keeps track of how rows are being used.
     *
     * Gets a row ready for being swiped right before that may begin.
     */
    private bool on_list_event(Gtk.EventControllerLegacy controller,
                               Gdk.Event event) {
        switch (event.get_event_type()) {
        case TOUCH_BEGIN:
            var iter = this.touched_rows.iterator();
            while (iter.next()) {
                var touched = iter.get();
                if (!(Gtk.StateFlags.PRELIGHT in touched.get_state_flags()) ||
                    touched.get_root() == null) {
                    touched.is_touched = false;
                    iter.remove();
                }
            }
            double x;
            Row? row = get_row_for_event(event, out x);
            if (row != null) {
                if (!row.is_touched) {
                    row.is_touched = true;
                    this.touched_rows.add(row);
                }
                prepare_for_swipe(row, x);
            }
            break;

        case SCROLL:
            double x;
            Row? scrolled = get_row_for_event(event, out x);
            prepare_for_swipe(scrolled, x);
            break;

        case MOTION_NOTIFY:
            if (!this.touched_rows.is_empty) {
                // Others stay as they are, since GTK may still think
                // these are hovered
                Row? row = get_row_for_event(event, null);
                if (row != null && row.is_touched) {
                    row.is_touched = false;
                    this.touched_rows.remove(row);
                }
            }
            break;

        default:
            break;
        }
        return Gdk.EVENT_PROPAGATE;
    }

    private void prepare_for_swipe(Row? row, double x) {
        if (row != null &&
            this.config.swipe_actions &&
            !this.selection_mode_enabled) {
            // Scrolling moves any number of rows past the pointer, and
            // only one can be swiped at a time
            var previous = this.swipeable_row.get() as Row;
            if (previous != row) {
                if (previous != null) {
                    previous.release_from_swipe();
                }
                this.swipeable_row.set(row);
            }
            row.prepare_for_swipe(x);
        }
    }

    /** Returns the row an event happened on, and where in that. */
    private Row? get_row_for_event(Gdk.Event event, out double row_x) {
        row_x = 0;
        double x, y, surface_x, surface_y;
        if (!event.get_position(out x, out y)) {
            // Scrolling happens wherever the pointer is
            event.get_surface().get_device_position(
                event.get_seat().get_pointer(), out x, out y, null
            );
        }
        Gtk.Native native = get_native();
        native.get_surface_transform(out surface_x, out surface_y);
        Graphene.Point point;
        if (!native.compute_point(
                this.list,
                { (float) (x - surface_x), (float) (y - surface_y) },
                out point
            )) {
            return null;
        }
        var row = this.list.get_row_at_y((int) point.y) as Row;
        Graphene.Point row_point = Graphene.Point();
        if (row != null &&
            this.list.compute_point(row, point, out row_point)) {
            row_x = row_point.x;
        }
        return row;
    }

    /** Adds a row to the selection or removes it in selection mode. */
    private void on_toggle_gesture_released(Gtk.GestureClick gesture,
                                            int n_press,
                                            double x,
                                            double y) {
        Gtk.ListBoxRow? row = this.list.get_row_at_y((int) y);
        Gdk.ModifierType modifiers = gesture.get_current_event_state();
        if (row == null ||
            !this.selection_mode_enabled ||
            (modifiers & (Gdk.ModifierType.SHIFT_MASK |
                          Gdk.ModifierType.CONTROL_MASK)) != 0) {
            return;
        }
        // The check button does the same by itself
        Gtk.Widget? clicked = this.list.pick(x, y, DEFAULT);
        if (clicked == null ||
            clicked is Gtk.CheckButton ||
            clicked.get_ancestor(typeof(Gtk.CheckButton)) != null) {
            return;
        }
        gesture.set_state(CLAIMED);
        if (row.is_selected()) {
            this.list.unselect_row(row);
        } else {
            this.list.select_row(row);
        }
    }

    [GtkCallback]
    private void on_press_gesture_released(Gtk.GestureClick click_gesture, int n_press, double x, double y) {
        var row = (Row) this.list.get_row_at_y((int) y);

        this.autoselected_row = null;

        if (row == null)
            return;

        var button = click_gesture.get_current_button();
        if (button != Gdk.BUTTON_SECONDARY && is_on_row_actions(row, x, y)) {
            return;
        }
        if (button == Gdk.BUTTON_PRIMARY) {
            Gdk.EventSequence sequence = click_gesture.get_current_sequence();
            Gdk.Event event = click_gesture.get_last_event(sequence);
            this.last_modifier_type = event.get_modifier_state();
            if (!this.selection_mode_enabled) {
                if ((this.last_modifier_type & Gdk.ModifierType.SHIFT_MASK) ==
                        Gdk.ModifierType.SHIFT_MASK ||
                    (this.last_modifier_type & Gdk.ModifierType.CONTROL_MASK) ==
                        Gdk.ModifierType.CONTROL_MASK) {
                    this.selection_mode_enabled = true;
                } else {
                    this.is_selection_automatic = false;
                    conversation_activated(((Row) row).conversation, 1);
                    // For touch input, GtkGestureLongPress (CAPTURE phase) fires
                    // 'cancelled' on a quick tap, calling _gtk_widget_cancel_sequence()
                    // which causes GtkListBox to deselect and fire selected_rows_changed(0).
                    // Synthesized button events from touch have no GdkEventSequence, so
                    // detect touch via the source device instead of sequence != null.
                    var source_device = event.get_device();
                    if (source_device != null &&
                            source_device.get_source() == Gdk.InputSource.TOUCHSCREEN) {
                        this.inhibit_deselect_once = true;
                    }
                }
            }
        } else if (button == Gdk.BUTTON_MIDDLE) {
            conversation_activated(row.conversation, 2);
        } else if (button == Gdk.BUTTON_SECONDARY) {
            Graphene.Point p = { (float) x, (float) y };
            Graphene.Point p_row;
            this.list.compute_point(row, p, out p_row);
            Gdk.Rectangle rect = { (int) p_row.x, (int) p_row.y, 0, 0 };
            context_menu(row, rect);
        }
    }

    [GtkCallback]
    private bool on_key_pressed(uint keyval, uint keycode, Gdk.ModifierType modifier_type) {
        this.autoselected_row = null;
        switch (keyval) {
        case Gdk.Key.Up:
        case Gdk.Key.Down:
            if ((modifier_type & Gdk.ModifierType.SHIFT_MASK) ==
                    Gdk.ModifierType.SHIFT_MASK) {
                this.selection_mode_enabled = true;
            }
            break;
        case Gdk.Key.Escape:
            if (this.selection_mode_enabled) {
                this.selection_mode_enabled = false;
                return true;
            }
            break;
        }
        return false;
    }


    private bool is_on_row_actions(Row row, double x, double y) {
        Graphene.Point point;
        return (
            this.list.compute_point(
                row, { (float) x, (float) y }, out point
            ) &&
            row.is_on_row_actions(point.x, point.y)
        );
    }

    private Gdk.ContentProvider? on_drag_prepare(Gtk.DragSource source,
                                                 double x,
                                                 double y) {
        var row = this.list.get_row_at_y((int) y) as Row;
        if (row == null || is_on_row_actions(row, x, y)) {
            return null;
        }

        // That would begin before the row could be swiped
        var device = source.get_current_event_device();
        if (device != null &&
            device.get_source() == TOUCHSCREEN &&
            this.config.swipe_actions &&
            !this.selection_mode_enabled) {
            return null;
        }

        // If the user has a selection but drags starting from an unselected
        // row, we need to set the selection to that row
        if (!row.is_selected()) {
            this.list.unselect_all();
            this.list.select_row(row);
        }

        Graphene.Point hot;
        this.list.compute_point(row, { (float) x, (float) y }, out hot);
        source.set_icon(
            new Gtk.WidgetPaintable(row).get_current_image(),
            (int) hot.x, (int) hot.y
        );

        // Only used within the app, the folder list then applies the
        // action to the selected conversations
        var value = GLib.Value(typeof(View));
        value.set_object(this);
        return new Gdk.ContentProvider.for_value(value);
    }

    private void on_selected_rows_changed() {
        if (this.is_selecting) {
            return;
        }

        var selected = get_selected_conversations();

        // After a touch tap activation, GtkGestureLongPress (CAPTURE phase) fires
        // 'cancelled' on a quick tap, calling _gtk_widget_cancel_sequence() which
        // causes GtkListBox to deselect the activated row. Re-select the previously-
        // selected conversations to keep GTK list state consistent with this.selected,
        // then ignore this event so the action buttons remain enabled.
        if (selected.size == 0 && this.inhibit_deselect_once) {
            this.inhibit_deselect_once = false;
            select_conversations(this.selected);
            return;
        }
        this.inhibit_deselect_once = false;

        if (!selection_changed(selected)) {
            return;
        }

        this.selected = selected;
        if (selected.size > 0 && !this.is_autoselecting) {
            this.is_search_changed = false;
        }
        // Nobody asked for what is left after others were removed
        this.is_selection_automatic = (
            this.is_autoselecting || this.is_removing
        );
        // Don't notify about nothing being selected when another
        // conversation is about to be
        bool is_restoring = (
            this.to_restore_row != null &&
            (!this.selection_mode_enabled || this.is_removing)
        );
        if (this.selected.size > 0 || !is_restoring) {
            conversations_selected(
                this.selected, this.is_selection_automatic
            );
        }
    }

    private void on_row_activated() {
        var row = this.list.get_selected_row();
        if (row != null) {
            this.is_selection_automatic = false;
            conversation_activated(((Row) row).conversation, 1);
        }
    }

    private void on_selection_mode_changed() {
        int i = 0;
        Row? row = this.list.get_row_at_index(0) as Row;
        while (row != null) {
            row.set_selection_enabled(this.selection_mode_enabled);
            i++;
            row = this.list.get_row_at_index(i) as Row;
        }

        if (this.selection_mode_enabled) {
            this.to_restore_row = this.list.get_selected_row();
            this.is_restoring_automatic = this.is_selection_automatic;
        } else {
            restore_row();
        }
    }
}
