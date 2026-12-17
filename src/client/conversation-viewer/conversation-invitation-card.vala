/*
 * Copyright 2026 Dragos Boca
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Shows a meeting invitation above a message's body.
 *
 * The card shows the event's details and any events in the desktop's
 * calendars that it overlaps with, and lets the user respond. A
 * response is saved in a calendar from evolution-data-server, so it
 * shows up in GNOME Calendar. If that calendar's server does not tell
 * the organizer by itself, as Google Calendar does, an iMIP reply is
 * sent by email.
 */
internal class ConversationInvitationCard : Adw.Bin, Geary.BaseInterface {


    private const string CARD_CLASS = "geary-invitation-card";
    private const string SELECTED_CLASS = "suggested-action";
    private const int MAX_CONFLICTS_SHOWN = 2;


    private Calendar.Invitation invitation;
    private Geary.Account account;
    private Geary.Email email;
    private Application.Configuration config;
    private GLib.Cancellable cancellable;

    private Gee.List<Geary.RFC822.MailboxAddress> addresses;
    private Calendar.Invitation.Attendee? attendee = null;
    private Calendar.Invitation.Response response = NEEDS_ACTION;

    private Calendar.Store? store = null;
    private Gee.List<Calendar.Store.Source> calendars =
        new Gee.ArrayList<Calendar.Store.Source>();
    private Gee.List<Calendar.Store.Source> writable =
        new Gee.ArrayList<Calendar.Store.Source>();
    private Calendar.Store.Source? calendar = null;
    private bool is_in_calendar = false;
    private bool is_busy = false;

    private Gtk.Label title = new Gtk.Label(null);
    private Gtk.Label when = new Gtk.Label(null);
    private Gtk.Label location = new Gtk.Label(null);
    private Gtk.LinkButton join;
    private Gtk.Label people = new Gtk.Label(null);
    private Gtk.Label conflicts = new Gtk.Label(null);
    private Adw.WrapBox actions = new Adw.WrapBox();
    /// Translators: Label for buttons to respond to a meeting
    /// invitation with.
    private Gtk.Label going = new Gtk.Label(_("Going?"));
    private Gtk.Box responses = new Gtk.Box(HORIZONTAL, 0);
    private Gtk.Button accept = new Gtk.Button.with_mnemonic(_("_Yes"));
    private Gtk.Button tentative = new Gtk.Button.with_mnemonic(_("_Maybe"));
    private Gtk.Button decline = new Gtk.Button.with_mnemonic(_("_No"));
    private Gtk.Button add_button = new Gtk.Button.with_mnemonic(
        _("_Add to Calendar")
    );
    private Gtk.Button remove_button = new Gtk.Button.with_mnemonic(
        _("_Remove from Calendar")
    );
    private Gtk.DropDown calendar_chooser = new Gtk.DropDown(null, null);
    private Adw.Spinner spinner = new Adw.Spinner();
    private Gtk.Label status = new Gtk.Label(null);


    public ConversationInvitationCard(Calendar.Invitation invitation,
                                      Geary.Account account,
                                      Geary.Email email,
                                      Application.Configuration config,
                                      GLib.Cancellable cancellable) {
        base_ref();
        this.invitation = invitation;
        this.account = account;
        this.email = email;
        this.config = config;
        this.cancellable = cancellable;

        this.addresses = account.information.sender_mailboxes;
        this.attendee = invitation.find_attendee(this.addresses);
        if (this.attendee != null) {
            this.response = this.attendee.response;
        }

        this.join = new Gtk.LinkButton.with_label(
            invitation.conference_url ?? "", _("Join online meeting")
        );

        build_ui();
        update_details();
        update_actions();
    }

    ~ConversationInvitationCard() {
        base_unref();
    }

    /**
     * Loads the user's calendars, the event's status and conflicts.
     */
    public async void load() {
        set_busy(true);
        try {
            try {
                this.store = yield Calendar.Store.get_default(
                    this.cancellable
                );
            } catch (GLib.IOError.CANCELLED err) {
                throw err;
            } catch (GLib.Error err) {
                // This is expected on desktops that do not come with
                // evolution-data-server, it's not a problem.
                debug("No calendar service: %s", err.message);
                show_no_calendar();
                set_busy(false);
                return;
            }
            this.calendars = yield this.store.list_calendars(this.cancellable);
            foreach (var calendar in this.calendars) {
                if (calendar.is_writable) {
                    this.writable.add(calendar);
                }
            }
            this.calendar = this.store.choose_calendar(
                this.writable, this.addresses
            );
            update_calendar_chooser();
            yield load_event_status();
            yield load_conflicts();
            if (this.calendar != null) {
                this.status.hide();
            } else {
                show_no_calendar();
            }
        } catch (GLib.IOError.CANCELLED err) {
            return;
        } catch (GLib.Error err) {
            warning("Could not load calendars: %s", err.message);
            show_status(_("Your calendars could not be loaded."));
        }
        set_busy(false);
        update_actions();
    }

    private void build_ui() {
        add_css_class("card");
        add_css_class(CARD_CLASS);
        this.hexpand = true;

        var icon = new Gtk.Image.from_icon_name(
            "x-office-calendar-symbolic"
        );
        icon.icon_size = LARGE;
        icon.valign = START;
        icon.accessible_role = PRESENTATION;
        icon.add_css_class("dimmed");

        this.title.add_css_class("title-4");
        foreach (var label in new Gtk.Label[] {
                this.title, this.when, this.location,
                this.people, this.conflicts, this.status
            }) {
            label.xalign = 0.0f;
            label.wrap = true;
            label.wrap_mode = WORD_CHAR;
            label.selectable = true;
            label.can_focus = false;
            label.visible = false;
        }
        this.people.add_css_class("dimmed");
        this.status.add_css_class("dimmed");
        this.join.halign = START;
        // Otherwise the button's padding looks like an indent
        this.join.add_css_class("geary-invitation-link");

        this.responses.add_css_class("linked");
        this.responses.append(this.accept);
        this.responses.append(this.tentative);
        this.responses.append(this.decline);
        this.accept.clicked.connect(() => respond.begin(ACCEPTED));
        this.tentative.clicked.connect(() => respond.begin(TENTATIVE));
        this.decline.clicked.connect(() => respond.begin(DECLINED));
        this.add_button.clicked.connect(() => add_to_calendar.begin());
        this.remove_button.clicked.connect(() => remove_from_calendar.begin());

        this.calendar_chooser.tooltip_text = _("Calendar");
        this.calendar_chooser.notify["selected"].connect(on_calendar_changed);

        this.actions.append(this.going);
        this.actions.append(this.responses);
        this.actions.append(this.add_button);
        this.actions.append(this.remove_button);
        this.actions.append(this.spinner);
        this.actions.append(this.calendar_chooser);
        this.actions.child_spacing = 12;
        this.actions.line_spacing = 6;
        this.actions.margin_top = 6;

        var details = new Gtk.Box(VERTICAL, 3);
        foreach (var widget in new Gtk.Widget[] {
                this.title, this.when, this.location, this.join,
                this.people, this.conflicts, this.actions, this.status
            }) {
            details.append(widget);
        }
        details.hexpand = true;

        var content = new Gtk.Box(HORIZONTAL, 12);
        content.append(icon);
        content.append(details);
        this.child = content;
    }

    private void update_details() {
        string summary = this.invitation.summary ?? _("Untitled event");
        if (this.invitation.method == CANCEL || this.invitation.is_cancelled) {
            /// Translators: Title of a cancelled meeting. The string
            /// substitution is the meeting's title.
            summary = _("Cancelled: %s").printf(summary);
        }
        update_label(this.title, summary);
        update_label(this.when, format_when());
        update_label(this.location, this.invitation.location);
        this.join.visible = (this.invitation.conference_url != null);

        var details = new Gee.ArrayList<string>();
        if (this.invitation.organizer != null) {
            /// Translators: The string substitution is the name or
            /// email address of a meeting's organizer.
            details.add(_("Organizer: %s").printf(
                this.invitation.organizer.to_short_display()
            ));
        }
        int guests = this.invitation.attendees.size;
        if (guests > 0) {
            details.add(
                ngettext("%d guest", "%d guests", guests).printf(guests)
            );
        }
        update_label(this.people, string.joinv(" · ", details.to_array()));
    }

    private void update_actions() {
        bool is_request = (this.invitation.method == REQUEST);
        bool is_organizer = this.invitation.is_organized_by(this.addresses);
        bool can_respond = (
            is_request &&
            !this.invitation.is_cancelled &&
            this.attendee != null &&
            !is_organizer
        );
        bool can_add = (
            (this.invitation.method == PUBLISH ||
             (is_request && this.attendee == null && !is_organizer)) &&
            this.calendar != null &&
            !this.is_in_calendar
        );
        bool can_remove = (
            this.invitation.method == CANCEL &&
            this.calendar != null &&
            this.is_in_calendar
        );

        this.going.visible = can_respond;
        this.responses.visible = can_respond;
        this.add_button.visible = can_add;
        this.remove_button.visible = can_remove;
        this.spinner.visible = this.is_busy;
        this.calendar_chooser.visible = (
            (can_respond || can_add) && this.writable.size > 1
        );
        this.actions.visible = (
            this.going.visible || this.add_button.visible ||
            this.remove_button.visible || this.spinner.visible ||
            this.calendar_chooser.visible
        );
        this.actions.sensitive = !this.is_busy;

        set_selected(this.accept, this.response == ACCEPTED);
        set_selected(this.tentative, this.response == TENTATIVE);
        set_selected(this.decline, this.response == DECLINED);

        if (this.is_busy || this.status.visible) {
            return;
        }
        if (this.invitation.method == REPLY) {
            show_reply_status();
        } else if (is_request && is_organizer) {
            show_status(_("You organized this event."));
        } else if (this.invitation.method == CANCEL && !this.is_in_calendar &&
                   this.store != null) {
            show_status(_("This event is not in your calendar."));
        } else if (this.invitation.method == PUBLISH && this.is_in_calendar) {
            show_status(_("This event is in your calendar."));
        }
    }

    private async void load_event_status() throws GLib.Error {
        this.is_in_calendar = false;
        if (this.calendar == null) {
            return;
        }
        var existing = yield this.store.find_event(
            this.calendar, this.invitation, this.cancellable
        );
        if (existing != null) {
            this.is_in_calendar = true;
            var attendee = existing.find_attendee(this.addresses);
            // An older copy may be in the calendar if this is an
            // update to the invitation, and then it is the email's
            // status that counts.
            if (attendee != null &&
                existing.sequence >= this.invitation.sequence) {
                this.response = attendee.response;
            }
        }
    }

    private async void load_conflicts() throws GLib.Error {
        if (this.invitation.method != REQUEST &&
            this.invitation.method != PUBLISH) {
            return;
        }
        if (this.invitation.end.compare(new GLib.DateTime.now_local()) < 0) {
            return;
        }
        var found = yield this.store.find_conflicts(
            this.calendars, this.invitation, this.addresses, this.cancellable
        );
        if (found.is_empty) {
            update_label(this.conflicts, _("No conflicts in your calendars"));
            this.conflicts.add_css_class("dimmed");
            return;
        }

        var names = new Gee.ArrayList<string>();
        foreach (var conflict in found) {
            if (names.size == MAX_CONFLICTS_SHOWN) {
                break;
            }
            names.add(
                Geary.String.is_empty(conflict.summary)
                ? _("Untitled event")
                : "“%s”".printf(conflict.summary)
            );
        }
        string text = string.joinv(", ", names.to_array());
        int more = found.size - names.size;
        if (more > 0) {
            /// Translators: Added after a list of conflicting events
            /// when not all are listed.
            text += " " + ngettext(
                "and %d other", "and %d others", more
            ).printf(more);
        }
        /// Translators: The string substitution is a list of events
        /// that overlap with a meeting invitation.
        update_label(this.conflicts, _("Overlaps with %s").printf(text));
        this.conflicts.add_css_class("warning");
    }

    private async void respond(Calendar.Invitation.Response response) {
        if (this.is_busy || this.attendee == null) {
            return;
        }
        this.status.hide();
        set_busy(true);

        bool saved = false;
        try {
            // Saving a declined event that is not in the calendar
            // yet would only add it to hide it again.
            if (this.calendar != null &&
                (this.is_in_calendar || response != DECLINED)) {
                yield this.store.save_response(
                    this.calendar,
                    this.invitation,
                    this.attendee,
                    response,
                    this.cancellable
                );
                saved = true;
                this.is_in_calendar = true;
            }

            bool sent = false;
            if (!saved || !this.calendar.sends_replies) {
                yield send_reply(response);
                sent = true;
            }

            this.response = response;
            show_response_status(response, saved, sent);
        } catch (GLib.IOError.CANCELLED err) {
            return;
        } catch (GLib.Error err) {
            warning("Could not respond to invitation: %s", err.message);
            show_status(
                _("Your response could not be saved: %s").printf(err.message)
            );
        }
        set_busy(false);
        update_actions();
    }

    private async void add_to_calendar() {
        if (this.is_busy || this.calendar == null) {
            return;
        }
        this.status.hide();
        set_busy(true);
        try {
            yield this.store.add_event(
                this.calendar, this.invitation, this.cancellable
            );
            this.is_in_calendar = true;
            /// Translators: The string substitution is a calendar's name
            show_status(_("Added to %s.").printf(this.calendar.display_name));
        } catch (GLib.IOError.CANCELLED err) {
            return;
        } catch (GLib.Error err) {
            warning("Could not add event: %s", err.message);
            show_status(
                _("The event could not be added: %s").printf(err.message)
            );
        }
        set_busy(false);
        update_actions();
    }

    private async void remove_from_calendar() {
        if (this.is_busy || this.calendar == null) {
            return;
        }
        this.status.hide();
        set_busy(true);
        try {
            yield this.store.remove_event(
                this.calendar, this.invitation, this.cancellable
            );
            this.is_in_calendar = false;
            /// Translators: The string substitution is a calendar's name
            show_status(
                _("Removed from %s.").printf(this.calendar.display_name)
            );
        } catch (GLib.IOError.CANCELLED err) {
            return;
        } catch (GLib.Error err) {
            warning("Could not remove event: %s", err.message);
            show_status(
                _("The event could not be removed: %s").printf(err.message)
            );
        }
        set_busy(false);
        update_actions();
    }

    /** Sends an iMIP reply to the organizer by email. */
    private async void send_reply(Calendar.Invitation.Response response)
        throws GLib.Error {
        var smtp = this.account.outgoing as Geary.Smtp.ClientService;
        if (smtp == null || this.invitation.organizer == null) {
            throw new Geary.EngineError.UNSUPPORTED(
                _("A reply cannot be sent to the organizer")
            );
        }

        var from = this.account.information.primary_mailbox;
        foreach (var mailbox in this.addresses) {
            if (mailbox.equal_normalized(this.attendee.mailbox.address)) {
                from = mailbox;
                break;
            }
        }

        var now = new GLib.DateTime.now_local();
        string summary = this.invitation.summary ?? _("Untitled event");
        string name = from.to_short_display();
        string subject;
        string body;
        switch (response) {
        case ACCEPTED:
            /// Translators: Subject of a reply to a meeting invitation.
            /// The string substitution is the meeting's title.
            subject = _("Accepted: %s").printf(summary);
            /// Translators: Body of a reply to a meeting invitation.
            /// The string substitutions are the attendee's name and
            /// the meeting's title.
            body = _("%s has accepted the invitation to “%s”.").printf(
                name, summary
            );
            break;
        case TENTATIVE:
            subject = _("Tentatively accepted: %s").printf(summary);
            body = _("%s has tentatively accepted the invitation to “%s”.").printf(
                name, summary
            );
            break;
        default:
            subject = _("Declined: %s").printf(summary);
            body = _("%s has declined the invitation to “%s”.").printf(
                name, summary
            );
            break;
        }

        var reply = new Geary.ComposedEmail(
            now, new Geary.RFC822.MailboxAddresses.single(from)
        ).set_to(
            new Geary.RFC822.MailboxAddresses.single(this.invitation.organizer)
        ).set_subject(subject);
        if (this.email.message_id != null) {
            reply.set_in_reply_to(
                new Geary.RFC822.MessageIDList.single(this.email.message_id)
            );
        }
        reply.body_text = body + "\n";
        reply.body_calendar = this.invitation.build_reply(
            this.attendee, response, now
        ).as_ical_string();
        reply.calendar_method = "REPLY";

        yield smtp.send_email(reply, this.cancellable);
    }

    private void show_response_status(Calendar.Invitation.Response response,
                                      bool saved,
                                      bool sent) {
        string text;
        switch (response) {
        case ACCEPTED:
            text = _("You accepted.");
            break;
        case TENTATIVE:
            text = _("You might attend.");
            break;
        default:
            text = _("You declined.");
            break;
        }
        if (saved) {
            /// Translators: The string substitution is a calendar's name
            text += " " + _("Saved in %s.").printf(this.calendar.display_name);
        }
        if (sent) {
            /// Translators: The string substitution is the name of a
            /// meeting's organizer.
            text += " " + _("A reply was sent to %s.").printf(
                this.invitation.organizer.to_short_display()
            );
        } else {
            text += " " + _("The organizer will be told by your calendar.");
        }
        show_status(text);
    }

    private void show_reply_status() {
        // A reply contains only the attendee who replied
        if (this.invitation.attendees.is_empty) {
            return;
        }
        var attendee = this.invitation.attendees.first();
        string name = attendee.mailbox.to_short_display();
        switch (attendee.response) {
        case ACCEPTED:
            /// Translators: The string substitution is an attendee's name
            show_status(_("%s accepted this invitation.").printf(name));
            break;
        case TENTATIVE:
            show_status(_("%s might attend.").printf(name));
            break;
        case DECLINED:
            show_status(_("%s declined this invitation.").printf(name));
            break;
        default:
            break;
        }
    }

    private string format_when() {
        GLib.DateTime start = this.invitation.start.to_local();
        GLib.DateTime end = this.invitation.end.to_local();
        /// Translators: Date format for meeting invitations, see
        /// strftime(3) for details.
        string date_format = _("%a, %b %-e, %Y");
        string time_format = Util.Date.get_clock_format(
            this.config.clock_format
        ).replace("%l", "%-l");

        string text;
        if (this.invitation.is_all_day) {
            // The end of an all-day event is the day after it
            GLib.DateTime last = end.add_days(-1);
            if (last.compare(start) <= 0 || is_same_day(start, last)) {
                /// Translators: When an all-day meeting takes place.
                /// The string substitution is a date.
                text = _("%s, all day").printf(start.format(date_format));
            } else {
                text = "%s – %s".printf(
                    start.format(date_format), last.format(date_format)
                );
            }
        } else if (is_same_day(start, end)) {
            text = "%s · %s – %s".printf(
                start.format(date_format),
                start.format(time_format),
                end.format(time_format)
            );
        } else {
            text = "%s %s – %s %s".printf(
                start.format(date_format),
                start.format(time_format),
                end.format(date_format),
                end.format(time_format)
            );
        }
        if (this.invitation.is_recurring) {
            /// Translators: Added to when a meeting takes place if
            /// it happens more than once.
            text += " · " + _("Repeats");
        }
        return text;
    }

    private void update_calendar_chooser() {
        this.calendar_chooser.notify["selected"].disconnect(on_calendar_changed);
        var names = new Gtk.StringList(null);
        uint selected = Gtk.INVALID_LIST_POSITION;
        foreach (var calendar in this.writable) {
            string label = calendar.display_name;
            if (calendar.account_name != null &&
                calendar.account_name != label) {
                label = "%s (%s)".printf(label, calendar.account_name);
            }
            if (calendar == this.calendar) {
                selected = names.get_n_items();
            }
            names.append(label);
        }
        this.calendar_chooser.model = names;
        this.calendar_chooser.selected = selected;
        this.calendar_chooser.notify["selected"].connect(on_calendar_changed);
    }

    private void on_calendar_changed() {
        uint selected = this.calendar_chooser.selected;
        if (selected >= this.writable.size) {
            return;
        }
        this.calendar = this.writable[(int) selected];
        this.reload_event_status.begin();
    }

    private async void reload_event_status() {
        this.status.hide();
        set_busy(true);
        try {
            yield load_event_status();
        } catch (GLib.IOError.CANCELLED err) {
            return;
        } catch (GLib.Error err) {
            debug("Could not look up event: %s", err.message);
        }
        set_busy(false);
        update_actions();
    }

    private void set_busy(bool is_busy) {
        this.is_busy = is_busy;
        update_actions();
    }

    private void show_no_calendar() {
        if (this.invitation.method == REPLY ||
            this.invitation.is_organized_by(this.addresses)) {
            return;
        }
        if (this.invitation.method == REQUEST && this.attendee != null) {
            show_status(
                /// Translators: Shown for a meeting invitation when
                /// there is no calendar to save it in.
                _("No calendar is set up. Your response will be sent by email.")
            );
        } else {
            show_status(_("No calendar is set up."));
        }
    }

    private void show_status(string text) {
        update_label(this.status, text);
    }

    private static void update_label(Gtk.Label label, string? text) {
        label.label = text ?? "";
        label.visible = !Geary.String.is_empty(text);
    }

    private static void set_selected(Gtk.Widget button, bool selected) {
        if (selected) {
            button.add_css_class(SELECTED_CLASS);
        } else {
            button.remove_css_class(SELECTED_CLASS);
        }
    }

    private static bool is_same_day(GLib.DateTime a, GLib.DateTime b) {
        return (
            a.get_year() == b.get_year() &&
            a.get_day_of_year() == b.get_day_of_year()
        );
    }

}
