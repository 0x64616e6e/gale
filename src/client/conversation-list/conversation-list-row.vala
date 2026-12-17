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
internal class ConversationList.Row : Gtk.ListBoxRow {

    private Gee.List<Geary.RFC822.MailboxAddress>? user_accounts  {
        owned get {
            return conversation.base_folder.account.information.sender_mailboxes;
        }
    }

    [GtkChild] unowned Gtk.Label preview;
    [GtkChild] unowned Gtk.Label subject;
    [GtkChild] unowned Gtk.Label participants;
    [GtkChild] unowned Gtk.Label date;
    [GtkChild] unowned Gtk.Label count_badge;

    [GtkChild] unowned Gtk.Image flagged_icon;

    [GtkChild] unowned Gtk.CheckButton selected_button;

    [GtkChild] unowned Gtk.Box subject_line;
    [GtkChild] unowned Gtk.Box preview_line;

    // Only created when needed, since most conversations have no labels
    private Components.LabelStrip? label_strip = null;

    internal Geary.App.Conversation conversation;
    private Application.Configuration config;
    private DateTime? recv_time;

    internal signal void toggle_flag(ConversationList.Row row,
                                     Geary.NamedFlag flag);
    internal signal void toggle_selection(ConversationList.Row row,
                                          bool active);

    internal Row(Application.Configuration config,
                 Geary.App.Conversation conversation,
                 bool selection_mode_enabled) {
        this.config = config;
        this.conversation = conversation;

        conversation.email_flags_changed.connect(update_flags);

        conversation.labels_changed.connect(on_labels_changed);

        config.bind(Application.Configuration.DISPLAY_PREVIEW_KEY,
                    this.preview, "visible");
        this.preview.notify["visible"].connect(update_label_strip_position);

        if (selection_mode_enabled) {
            set_selection_enabled(true);
        }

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
            refresh_time();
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
    }

    internal void refresh_time() {
        if (this.recv_time != null) {
            // conversation list store sorts by date-received, so display that
            // instead of the sent time
            this.date.set_text(Util.Date.pretty_print(
                this.recv_time,
                this.config.clock_format
            ));
            update_accessible_description();
        }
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
        update_accessible_description();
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
        if (this.label_strip == null && !labels.is_empty) {
            this.label_strip = new Components.LabelStrip();
            update_label_strip_position();
        }
        if (this.label_strip != null) {
            this.label_strip.set_labels(labels);
            this.label_strip.visible = !labels.is_empty;
        }
    }

    /**
     * Adds the labels to the least important line that is visible.
     */
    private void update_label_strip_position() {
        if (this.label_strip != null) {
            bool has_preview = this.preview.visible;
            Gtk.Box line = has_preview ? this.preview_line : this.subject_line;
            if (this.label_strip.get_parent() != line) {
                if (this.label_strip.get_parent() != null) {
                    this.label_strip.unparent();
                }
                line.insert_child_after(
                    this.label_strip,
                    has_preview ? this.preview : this.subject
                );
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
        var labels = get_shown_labels();
        if (!labels.is_empty) {
            /// Translators: Part of a conversation's accessible
            /// description, the substitution is the names of its labels
            parts += _("Labels: %s").printf(Util.Label.join_names(labels));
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
        foreach (Geary.Email message in emails) {
            Geary.RFC822.MailboxAddresses? addrs =
                is_outgoing
                ? message.to
                : message.from;
            addresses = addresses.merge_list(addrs);
        }

        Gee.List<Geary.RFC822.MailboxAddress> list = Geary.traverse(
            addresses.get_all()
        ).filter((address) => {
            // In sent, we only want to show "Me"
            if (is_outgoing && addresses.size > 1) {
                foreach (var account in this.user_accounts) {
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
            return participants[0].get_full_markup(this.user_accounts);
        }

        StringBuilder builder = new StringBuilder();
        bool first = true;
        foreach (Participant participant in participants) {
            if (!first) {
                builder.append(", ");
            }

            builder.append(participant.get_short_markup(this.user_accounts));
            first = false;
        }

        return builder.str;
    }
}
