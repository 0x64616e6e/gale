/*
 * Copyright © 2022 John Renner <john@jrenner.net>
 * Copyright © 2022 Cédric Bellegarde <cedric.bellegarde@adishatz.org>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */


/**
 * A conversation list row displaying an email summary
 */
[GtkTemplate (ui = "/org/gnome/Geary/conversation-list-row.ui")]
internal class ConversationList.Row : Gtk.ListBoxRow, Adw.Swipeable {

    // How far a row needs to be swiped for something to happen, as a
    // part of its width but within limits
    private const double SWIPE_THRESHOLD = 0.3;
    private const int SWIPE_THRESHOLD_MIN = 72;
    private const int SWIPE_THRESHOLD_MAX = 160;

    // Space at both sides that is left for swiping between the window's
    // panes, if these can be swiped
    private const int SWIPE_EDGE = 28;

    private const int SWIPE_FINISH_MSEC = 150;
    private const int SWIPE_RETURN_MSEC = 250;

    // For how long to wait for a swiped row to be removed
    private const int SWIPE_REMOVE_TIMEOUT_MSEC = 3000;

    /**
     * Determines if the row is only hovered since it was touched.
     *
     * That lasts until something else is touched, and the buttons would
     * then be in the way of the next tap.
     */
    internal bool is_touched {
        get { return this._is_touched; }
        set {
            if (this._is_touched != value) {
                this._is_touched = value;
                update_row_actions();
            }
        }
    }
    private bool _is_touched = false;

    [GtkChild] unowned Gtk.Label preview;
    [GtkChild] unowned Gtk.Label subject;
    [GtkChild] unowned Gtk.Label participants;
    [GtkChild] unowned Gtk.Label date;
    [GtkChild] unowned Gtk.Label count_badge;

    [GtkChild] unowned Gtk.Image flagged_icon;

    [GtkChild] unowned Gtk.CheckButton selected_button;

    [GtkChild] unowned Gtk.Overlay overlay;
    [GtkChild] unowned Gtk.Box subject_line;
    [GtkChild] unowned Gtk.Box preview_line;

    // Only created if the list has conversations of several accounts
    private Gtk.Label? account_label = null;

    // Only created when needed, since most conversations have no labels
    private Components.LabelStrip? label_strip = null;
    private Gee.List<Geary.EmailLabel> shown_labels =
        Gee.List.empty<Geary.EmailLabel>();

    // Only created when first shown
    private RowActions? row_actions = null;
    private uint hide_row_actions_id = 0;

    // These only exist while, or shortly after, the row is being swiped
    private Adw.SwipeTracker? swipe_tracker = null;
    private Adw.TimedAnimation? swipe_animation = null;
    private SwipeBackdrop? swipe_backdrop = null;
    private uint swipe_timeout = 0;

    // How far the row is swiped as a part of its width, positive is
    // towards the start
    private double swipe_progress = 0.0;

    private double swipe_start_x = 0.0;

    internal Geary.App.Conversation conversation;
    private Application.Configuration config;
    private DateTime? recv_time;

    internal signal void toggle_flag(ConversationList.Row row,
                                     Geary.NamedFlag flag);
    internal signal void toggle_selection(ConversationList.Row row,
                                          bool active);

    /** Emitted when something should be done to the row's conversation. */
    internal signal void action_activated(ConversationList.Row row,
                                          RowAction action);

    internal Row(Application.Configuration config,
                 Geary.App.Conversation conversation,
                 bool selection_mode_enabled,
                 bool show_account) {
        this.config = config;
        this.conversation = conversation;

        conversation.email_flags_changed.connect(update_flags);

        conversation.labels_changed.connect(on_labels_changed);

        config.bind(Application.Configuration.DISPLAY_PREVIEW_KEY,
                    this.preview, "visible");
        this.preview.notify["visible"].connect(update_label_strip_position);

        if (show_account) {
            this.account_label = new Gtk.Label(null);
            this.account_label.ellipsize = END;
            this.account_label.max_width_chars = 16;
            this.account_label.add_css_class("account");
            this.account_label.add_css_class("tertiary");
            conversation.base_folder.account.information.changed.connect(
                update_account
            );
            update_account();
            update_label_strip_position();
        }

        if (selection_mode_enabled) {
            set_selection_enabled(true);
        }

        this.state_flags_changed.connect(update_row_actions);

        update();
    }

    internal void update() {
        Geary.Email? last_email = conversation.get_latest_recv_email(
            Geary.App.Conversation.Location.ANYWHERE
        );

        if (last_email != null) {
            var text = Util.Email.strip_subject_prefixes(last_email);
            this.subject.set_text(text);
            this.preview.set_text(last_email.get_preview_as_string());
            this.recv_time = last_email.properties.date_received.to_local();
            update_time();
        }

        this.participants.set_markup(get_participants());

        var count = conversation.get_count();
        if (count > 1) {
            this.count_badge.set_text(count.to_string());
        }
        this.count_badge.visible = (count > 1);

        update_labels();
        update_flags(null);
    }

    public override void dispose() {
        if (this.hide_row_actions_id != 0) {
            GLib.Source.remove(this.hide_row_actions_id);
            this.hide_row_actions_id = 0;
        }
        stop_swipe();
        Gtk.Widget? child = get_first_child();
        while (child != null) {
            Gtk.Widget? next = child.get_next_sibling();
            if (child is Gtk.Popover) {
                child.unparent();
            }
            child = next;
        }
        base.dispose();
    }

    internal void set_selection_enabled(bool enabled) {
        if (enabled) {
            set_button_active(this.is_selected());
            this.state_flags_changed.connect(update_button);
            this.selected_button.toggled.connect(update_state_flags);
            this.selected_button.show();
        } else {
            this.state_flags_changed.disconnect(update_button);
            this.selected_button.toggled.disconnect(update_state_flags);
            set_button_active(false);
            this.selected_button.hide();
        }
        update_row_actions();
    }

    internal void refresh_time() {
        // This is called regularly for all rows, but most are not recent
        // and hence stay the same
        if (update_time()) {
            update_accessible_description();
        }
    }

    /** Updates the displayed date and returns if it has changed. */
    private bool update_time() {
        if (this.recv_time == null) {
            return false;
        }
        // conversation list store sorts by date-received, so display that
        // instead of the sent time
        string text = Util.Date.pretty_print(
            this.recv_time,
            this.config.clock_format
        );
        bool is_changed = (text != this.date.get_text());
        if (is_changed) {
            this.date.set_text(text);
        }
        return is_changed;
    }

    private void set_button_active(bool active) {
        this.selected_button.set_active(active);
        if (active) {
            this.add_css_class("selected");
            this.set_state_flags(Gtk.StateFlags.SELECTED, false);
        } else {
            this.remove_css_class("selected");
            this.unset_state_flags(Gtk.StateFlags.SELECTED);
        }
    }
    private void update_button() {
        bool is_selected = (Gtk.StateFlags.SELECTED in this.get_state_flags());

        this.selected_button.toggled.disconnect(update_state_flags);
        set_button_active(is_selected);
        this.selected_button.toggled.connect(update_state_flags);

    }

    private void update_state_flags() {
        this.state_flags_changed.disconnect(update_button);
        toggle_selection(this, this.selected_button.get_active());
        this.state_flags_changed.connect(update_button);
    }

    private void update_flags(Geary.Email? email) {
        if (conversation.is_unread()) {
            add_css_class("unread");
        } else {
            remove_css_class("unread");
        }

        if (conversation.is_flagged()) {
            this.flagged_icon.show();
        } else {
            this.flagged_icon.hide();
        }
        if (this.row_actions != null && this.row_actions.visible) {
            this.row_actions.update(this.conversation);
        }
        update_accessible_description();
    }

    /** Determines if a point in the row is on one of its buttons. */
    internal bool is_on_row_actions(double x, double y) {
        Gtk.Widget? target = pick(x, y, DEFAULT);
        return (
            target != null &&
            this.row_actions != null &&
            (target == this.row_actions ||
             target.is_ancestor(this.row_actions))
        );
    }

    /**
     * Shows the buttons if the row is being pointed at or has the focus.
     */
    private void update_row_actions() {
        bool is_shown = should_show_row_actions();
        if (!is_shown &&
            this.row_actions != null &&
            this.row_actions.visible &&
            this.swipe_backdrop == null) {
            // The state is also unset for a moment when the pointer or
            // the focus moves within the row, and hiding a button
            // means that it doesn't notice being clicked
            if (this.hide_row_actions_id == 0) {
                this.hide_row_actions_id = GLib.Idle.add(() => {
                    this.hide_row_actions_id = 0;
                    set_row_actions_visible(should_show_row_actions());
                    return GLib.Source.REMOVE;
                }, GLib.Priority.HIGH_IDLE);
            }
        } else {
            set_row_actions_visible(is_shown);
        }
    }

    private bool should_show_row_actions() {
        var flags = get_state_flags();
        bool has_focus = (
            Gtk.StateFlags.FOCUS_VISIBLE in flags ||
            (this.row_actions != null &&
             this.row_actions.visible &&
             Gtk.StateFlags.FOCUS_WITHIN in this.row_actions.get_state_flags())
        );
        return (
            ((Gtk.StateFlags.PRELIGHT in flags && !this.is_touched) ||
             has_focus) &&
            this.config.quick_actions &&
            !this.selected_button.visible &&
            this.swipe_backdrop == null
        );
    }

    private void set_row_actions_visible(bool is_shown) {
        if (is_shown) {
            if (this.row_actions == null) {
                this.row_actions = new RowActions();
                this.row_actions.visible = false;
                this.row_actions.activated.connect(on_row_action_activated);
                this.overlay.add_overlay(this.row_actions);
            }
            if (!this.row_actions.visible) {
                this.row_actions.update(this.conversation);
                this.row_actions.visible = (
                    this.row_actions.get_first_child() != null
                );
            }
        } else if (this.row_actions != null) {
            this.row_actions.visible = false;
        }
        // The buttons may be narrower than the date
        this.date.opacity = (
            this.row_actions != null && this.row_actions.visible ? 0.0 : 1.0
        );
    }

    private void on_row_action_activated(RowAction action) {
        action_activated(this, action);
    }

    // ----------
    //  Swiping
    // ----------

    /**
     * Makes the row react to being swiped, if it doesn't already.
     *
     * This is called when there is a chance for that to happen, since
     * having a number of gestures for each row would be wasteful. The
     * position is where in the row that would begin.
     */
    internal void prepare_for_swipe(double x) {
        this.swipe_start_x = x;
        if (this.swipe_tracker == null) {
            this.swipe_tracker = new Adw.SwipeTracker(this);
            this.swipe_tracker.begin_swipe.connect(on_swipe_begin);
            this.swipe_tracker.update_swipe.connect(set_swipe_progress);
            this.swipe_tracker.end_swipe.connect(on_swipe_end);
        }
        this.swipe_tracker.reversed = (get_direction() == RTL);
    }

    /** Undoes prepare_for_swipe(), unless the row is being swiped. */
    internal void release_from_swipe() {
        if (this.swipe_backdrop == null) {
            this.swipe_tracker = null;
        }
    }

    public double get_distance() {
        return double.max(get_width(), 1);
    }

    public double get_progress() {
        return this.swipe_progress;
    }

    public double get_cancel_progress() {
        return 0.0;
    }

    public double[] get_snap_points() {
        double[] points = {};
        if (is_swipe_possible()) {
            var actions = RowAction.list_for_folder(
                this.conversation.base_folder
            );
            if (RowAction.TOGGLE_READ in actions) {
                points += -1.0;
            }
            points += 0.0;
            if (RowAction.ARCHIVE in actions) {
                points += 1.0;
            }
        } else {
            points += 0.0;
        }
        return points;
    }

    public Gdk.Rectangle get_swipe_area(Adw.NavigationDirection direction,
                                        bool is_drag) {
        // The size of a widget doesn't include its padding
        Graphene.Rect bounds;
        if (!compute_bounds(this, out bounds)) {
            return {};
        }
        // A split view only contains a navigation view when collapsed.
        // The tracker doesn't know where the pointer is yet when using a
        // touchpad, so don't leave checking that to it.
        if (get_ancestor(typeof(Adw.NavigationView)) != null &&
            (this.swipe_start_x < bounds.get_x() + SWIPE_EDGE ||
             this.swipe_start_x >
             bounds.get_x() + bounds.get_width() - SWIPE_EDGE)) {
            return {};
        }
        return {
            (int) bounds.get_x(),
            (int) bounds.get_y(),
            (int) bounds.get_width(),
            (int) bounds.get_height()
        };
    }

    protected override void unroot() {
        stop_swipe();
        // Keeps a reference to the row
        this.swipe_tracker = null;
        base.unroot();
    }

    protected override void snapshot(Gtk.Snapshot snapshot) {
        var bounds = Graphene.Rect();
        if (this.swipe_backdrop == null ||
            !this.swipe_backdrop.compute_bounds(this, out bounds)) {
            base.snapshot(snapshot);
            return;
        }

        float offset = (float) (this.swipe_progress * bounds.get_width());
        if (get_direction() != RTL) {
            offset = -offset;
        }

        // The row may have a translucent background, so only draw the
        // part of the backdrop that the contents have been moved from
        var uncovered = Graphene.Rect();
        uncovered.init(
            offset > 0
            ? bounds.get_x()
            : bounds.get_x() + bounds.get_width() + offset,
            bounds.get_y(),
            offset.abs(),
            bounds.get_height()
        );
        snapshot.push_clip(uncovered);
        snapshot_child(this.swipe_backdrop, snapshot);
        snapshot.pop();

        snapshot.push_clip(bounds);
        snapshot.save();
        snapshot.translate({ offset, 0 });
        snapshot_child(this.overlay, snapshot);
        snapshot.restore();
        snapshot.pop();
    }

    private bool is_swipe_possible() {
        return this.config.swipe_actions && !this.selected_button.visible;
    }

    private bool is_swipe_far_enough() {
        double needed = (get_width() * SWIPE_THRESHOLD).clamp(
            SWIPE_THRESHOLD_MIN, SWIPE_THRESHOLD_MAX
        );
        return this.swipe_progress.abs() * get_width() >= needed;
    }

    private void set_swipe_progress(double progress) {
        this.swipe_progress = progress;
        if (progress == 0.0) {
            remove_swipe_backdrop();
        } else {
            RowAction action = progress > 0 ? RowAction.ARCHIVE
                                            : RowAction.TOGGLE_READ;
            if (this.swipe_backdrop != null &&
                this.swipe_backdrop.action != action) {
                remove_swipe_backdrop();
            }
            if (this.swipe_backdrop == null) {
                this.swipe_backdrop = new SwipeBackdrop(
                    action,
                    action.get_icon_name(this.conversation),
                    progress > 0 ? Gtk.Align.END : Gtk.Align.START
                );
                this.swipe_backdrop.set_parent(this);
                update_row_actions();
            }
        }
        if (this.swipe_backdrop != null) {
            this.swipe_backdrop.is_armed = is_swipe_far_enough();
        }
        queue_draw();
    }

    private void remove_swipe_backdrop() {
        if (this.swipe_backdrop != null) {
            this.swipe_backdrop.unparent();
            this.swipe_backdrop = null;
            update_row_actions();
        }
    }

    private void animate_swipe(double to, int duration) {
        stop_swipe_animation();
        this.swipe_animation = new Adw.TimedAnimation(
            this, this.swipe_progress, to, duration,
            new Adw.CallbackAnimationTarget(set_swipe_progress)
        );
        this.swipe_animation.easing = EASE_OUT_CUBIC;
        this.swipe_animation.done.connect(on_swipe_animation_done);
        this.swipe_animation.play();
    }

    private void stop_swipe_animation() {
        if (this.swipe_animation != null) {
            this.swipe_animation.done.disconnect(on_swipe_animation_done);
            this.swipe_animation.pause();
            this.swipe_animation = null;
        }
        if (this.swipe_timeout != 0) {
            GLib.Source.remove(this.swipe_timeout);
            this.swipe_timeout = 0;
        }
    }

    /** Immediately puts everything back where it belongs. */
    private void stop_swipe() {
        stop_swipe_animation();
        this.swipe_progress = 0.0;
        if (this.swipe_backdrop != null) {
            this.swipe_backdrop.unparent();
            this.swipe_backdrop = null;
        }
    }

    private void on_swipe_begin() {
        stop_swipe_animation();
    }

    private void on_swipe_end(double velocity, double to) {
        // Where a quick swipe would end up is ignored, since it's too
        // easy to do that by accident
        bool do_action = (
            this.swipe_backdrop != null && is_swipe_far_enough()
        );
        if (do_action && this.swipe_backdrop.action == ARCHIVE) {
            animate_swipe(1.0, SWIPE_FINISH_MSEC);
        } else {
            if (do_action) {
                action_activated(this, this.swipe_backdrop.action);
            }
            animate_swipe(0.0, SWIPE_RETURN_MSEC);
        }
    }

    private void on_swipe_animation_done() {
        this.swipe_animation = null;
        if (this.swipe_progress > 0) {
            // Comes back if it turns out the conversation stays
            this.swipe_timeout = GLib.Timeout.add(
                SWIPE_REMOVE_TIMEOUT_MSEC,
                () => {
                    this.swipe_timeout = 0;
                    animate_swipe(0.0, SWIPE_RETURN_MSEC);
                    return GLib.Source.REMOVE;
                }
            );
            action_activated(this, ARCHIVE);
        }
    }

    /** Returns the labels to show, leaving out that of the folder. */
    private Gee.List<Geary.EmailLabel> get_shown_labels() {
        var shown = new Gee.ArrayList<Geary.EmailLabel>();
        var account = (
            this.conversation.base_folder.account as Geary.AccountSupport.Labels
        );
        if (account != null) {
            Geary.EmailLabel? current = account.get_folder_label(
                this.conversation.base_folder
            );
            foreach (var label in this.conversation.get_labels()) {
                if (label.is_shown_on_email && label != current) {
                    shown.add(label);
                }
            }
        }
        return shown;
    }

    private void update_labels() {
        var labels = get_shown_labels();
        this.shown_labels = labels;
        if (this.label_strip == null && !labels.is_empty) {
            this.label_strip = new Components.LabelStrip();
            update_label_strip_position();
        }
        if (this.label_strip != null) {
            this.label_strip.set_labels(labels);
            this.label_strip.visible = !labels.is_empty;
        }
    }

    private void update_account() {
        string name = (
            this.conversation.base_folder.account.information.display_name
        );
        this.account_label.label = name;
        this.account_label.tooltip_text = name;
        update_accessible_description();
    }

    /**
     * Adds the labels to the least important line that is visible.
     *
     * The same goes for the name of the account, if shown.
     */
    private void update_label_strip_position() {
        bool has_preview = this.preview.visible;
        Gtk.Box line = has_preview ? this.preview_line : this.subject_line;
        Gtk.Widget before = has_preview ? this.preview : this.subject;
        foreach (var widget in new Gtk.Widget?[] {
                this.account_label, this.label_strip }) {
            if (widget != null && widget.get_parent() != line) {
                if (widget.get_parent() != null) {
                    widget.unparent();
                }
                line.insert_child_after(widget, before);
            }
        }
    }

    /**
     * Describes the row as a whole for assistive technologies.
     *
     * Otherwise only the text of the labels would be read, so what is
     * conveyed by icons and colours would be missing.
     */
    private void update_accessible_description() {
        update_property(
            Gtk.AccessibleProperty.LABEL,
            /// Translators: Accessible name of a conversation in the
            /// list. The first substitution is the names of the people
            /// in it, the second is its subject.
            _("%s: %s").printf(
                this.participants.get_text(), this.subject.get_text()
            ),
            -1
        );

        string[] parts = {};
        if (this.conversation.is_unread()) {
            /// Translators: Part of a conversation's accessible description
            parts += _("Unread");
        }
        if (this.conversation.is_flagged()) {
            /// Translators: Part of a conversation's accessible description
            parts += _("Starred");
        }
        int count = this.conversation.get_count();
        if (count > 1) {
            /// Translators: Part of a conversation's accessible description
            parts += ngettext("%d message", "%d messages", count).printf(count);
        }
        parts += this.date.get_text();
        if (this.account_label != null) {
            /// Translators: Part of a conversation's accessible
            /// description, the substitution is the name of the account
            /// that has received it
            parts += _("Account: %s").printf(this.account_label.label);
        }
        if (!this.shown_labels.is_empty) {
            /// Translators: Part of a conversation's accessible
            /// description, the substitution is the names of its labels
            parts += _("Labels: %s").printf(
                Util.Label.join_names(this.shown_labels)
            );
        }
        update_property(
            Gtk.AccessibleProperty.DESCRIPTION, string.joinv(", ", parts), -1
        );
    }

    private void on_labels_changed() {
        update_labels();
        update_accessible_description();
    }

    private string get_participants() {
        var participants = new Gee.ArrayList<Participant>();
        var addresses = new Geary.RFC822.MailboxAddresses();
        Gee.List<Geary.Email> emails = conversation.get_emails(
                          Geary.App.Conversation.Ordering.RECV_DATE_ASCENDING);
        bool is_outgoing = conversation.base_folder.used_as.is_outgoing();
        Gee.List<Geary.RFC822.MailboxAddress> user_accounts =
            Util.Email.list_senders(conversation.base_folder.account);
        foreach (Geary.Email message in emails) {
            Geary.RFC822.MailboxAddresses? addrs =
                is_outgoing
                ? message.to
                : message.from;
            // May be missing, e.g. if only sent to undisclosed recipients
            if (addrs != null) {
                addresses = addresses.merge_list(addrs);
            }
        }

        Gee.List<Geary.RFC822.MailboxAddress> list = Geary.traverse(
            addresses.get_all()
        ).filter((address) => {
            // In sent, we only want to show "Me"
            if (is_outgoing && addresses.size > 1) {
                foreach (var account in user_accounts) {
                    if (account.equal_to(address)) {
                        return false;
                    }
                }
            }
            return true;
        }).to_array_list();

        foreach (Geary.RFC822.MailboxAddress address in list) {
            Participant participant_display = new Participant(address);
            int existing_index = participants.index_of(participant_display);
            if (existing_index < 0) {
                participants.add(participant_display);
                continue;
            }
        }

        if (participants.size == 0) {
            return "";
        }

        if(participants.size == 1) {
            return participants[0].get_full_markup(user_accounts);
        }

        StringBuilder builder = new StringBuilder();
        bool first = true;
        foreach (Participant participant in participants) {
            if (!first) {
                builder.append(", ");
            }

            builder.append(participant.get_short_markup(user_accounts));
            first = false;
        }

        return builder.str;
    }
}
