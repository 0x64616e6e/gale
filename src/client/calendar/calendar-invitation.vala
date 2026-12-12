/*
 * Copyright 2026 Dragos Boca
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/** Errors raised when parsing a meeting invitation. */
internal errordomain Calendar.InvitationError {

    /** The data is not an iCalendar object with an event in it. */
    INVALID;

}

/**
 * A meeting invitation, reply or cancellation received by email.
 *
 * This wraps the iCalendar (RFC 5545) object of an iTIP (RFC 5546)
 * message sent by email (iMIP, RFC 6047), exposes the event details
 * the conversation viewer shows, and builds the objects needed to
 * respond to it.
 */
internal class Calendar.Invitation : Geary.BaseObject {


    /** Content types that an invitation may be sent as. */
    public const string[] CONTENT_TYPES = {
        "text/calendar",
        "application/ics"
    };

    private const string MAILTO = "mailto:";
    private const string PRODID = "-//GNOME//Geary//EN";

    /** Conference link properties set by common calendar servers. */
    private const string[] CONFERENCE_PROPERTIES = {
        "X-GOOGLE-CONFERENCE",
        "X-MICROSOFT-SKYPETEAMSMEETINGURL"
    };


    /** The iTIP method of the message. */
    public enum Method {
        /** The event is published, no response is expected. */
        PUBLISH,
        /** An invitation, or an update to one. */
        REQUEST,
        /** An attendee's response to an invitation. */
        REPLY,
        /** The event, or an occurrence of it, has been cancelled. */
        CANCEL,
        /** Any other method, e.g. COUNTER or REFRESH. */
        OTHER;

        internal static Method from_ical(ICal.PropertyMethod method) {
            switch (method) {
            case ICal.PropertyMethod.PUBLISH:
                return PUBLISH;
            case ICal.PropertyMethod.REQUEST:
                return REQUEST;
            case ICal.PropertyMethod.REPLY:
                return REPLY;
            case ICal.PropertyMethod.CANCEL:
                return CANCEL;
            default:
                return OTHER;
            }
        }
    }


    /** An attendee's participation status. */
    public enum Response {
        NEEDS_ACTION,
        ACCEPTED,
        TENTATIVE,
        DECLINED,
        OTHER;

        internal static Response from_partstat(ICal.ParameterPartstat status) {
            switch (status) {
            case ICal.ParameterPartstat.NEEDSACTION:
            case ICal.ParameterPartstat.NONE:
                return NEEDS_ACTION;
            case ICal.ParameterPartstat.ACCEPTED:
                return ACCEPTED;
            case ICal.ParameterPartstat.TENTATIVE:
                return TENTATIVE;
            case ICal.ParameterPartstat.DECLINED:
                return DECLINED;
            default:
                return OTHER;
            }
        }

        internal ICal.ParameterPartstat to_partstat() {
            switch (this) {
            case ACCEPTED:
                return ICal.ParameterPartstat.ACCEPTED;
            case TENTATIVE:
                return ICal.ParameterPartstat.TENTATIVE;
            case DECLINED:
                return ICal.ParameterPartstat.DECLINED;
            default:
                return ICal.ParameterPartstat.NEEDSACTION;
            }
        }
    }


    /** An attendee of the event. */
    public class Attendee : Geary.BaseObject {

        /** The attendee's address and name. */
        public Geary.RFC822.MailboxAddress mailbox { get; private set; }

        /** The attendee's participation status. */
        public Response response { get; private set; }

        /** Whether the attendee's participation is optional. */
        public bool is_optional { get; private set; }

        internal Attendee(Geary.RFC822.MailboxAddress mailbox,
                          Response response,
                          bool is_optional) {
            this.mailbox = mailbox;
            this.response = response;
            this.is_optional = is_optional;
        }

    }


    /**
     * Finds an invitation's iCalendar data in an email's attachments.
     *
     * An inline `text/calendar` part is preferred over an attached
     * `.ics` file, since only the former is required to say what the
     * iTIP method is.
     */
    public static Geary.Attachment? find_attachment(
        Gee.Collection<Geary.Attachment> attachments
    ) {
        Geary.Attachment? found = null;
        foreach (var attachment in attachments) {
            if (attachment.file == null) {
                continue;
            }
            var type = attachment.content_type;
            if (type.is_type("text", "calendar")) {
                return attachment;
            }
            if (found == null && type.is_type("application", "ics")) {
                found = attachment;
            }
        }
        return found;
    }


    /** The iTIP method of the message. */
    public Method method { get; private set; }

    /** The event's unique identifier. */
    public string uid { get; private set; }

    /**
     * The occurrence of a recurring event the message is about.
     *
     * This is null if the message is about the whole event.
     */
    public string? recurrence_id { get; private set; default = null; }

    /**
     * The instant of {@link recurrence_id} in seconds since the epoch.
     *
     * The same occurrence can be identified in different ways, e.g.
     * in an organizer's time zone or in UTC, which calendars then
     * treat as different occurrences. Comparing instants finds the
     * same occurrence however it is written. This is null if there
     * is no recurrence ID, or if its time zone is not known.
     */
    public int64? recurrence_instant { get; private set; default = null; }

    /** The revision of the event. */
    public int sequence { get; private set; }

    /** The event's title, if any. */
    public string? summary { get; private set; default = null; }

    /** Where the event takes place, if known. */
    public string? location { get; private set; default = null; }

    /** A link to join an online meeting, if any. */
    public string? conference_url { get; private set; default = null; }

    /** When the event starts. */
    public GLib.DateTime start { get; private set; }

    /**
     * When the event ends.
     *
     * For all-day events this is the start of the day after the
     * event's last day.
     */
    public GLib.DateTime end { get; private set; }

    /** Whether the event lasts whole days, rather than a time span. */
    public bool is_all_day { get; private set; }

    /** Whether the event repeats. */
    public bool is_recurring { get; private set; }

    /** Whether the event is marked as cancelled. */
    public bool is_cancelled { get; private set; }

    /** The event's organizer, if known. */
    public Geary.RFC822.MailboxAddress? organizer {
        get; private set; default = null;
    }

    /** The event's attendees. */
    public Gee.List<Attendee> attendees {
        get; private set; default = new Gee.ArrayList<Attendee>();
    }

    // The complete VCALENDAR object
    private ICal.Component calendar;
    // The main VEVENT of the calendar
    private ICal.Component event;


    /** Parses an invitation from iCalendar data. */
    public Invitation.from_string(string data)
        throws InvitationError {
        ICal.Component? calendar = new ICal.Component.from_string(data);
        if (calendar == null ||
            calendar.isa() != ICal.ComponentKind.VCALENDAR_COMPONENT) {
            throw new InvitationError.INVALID("Not an iCalendar object");
        }
        this.calendar = calendar;

        // Prefer the event for the whole series over any exceptions
        // to it that may also be included.
        ICal.Component? event = null;
        for (var child = calendar.get_first_component(VEVENT_COMPONENT);
             child != null;
             child = calendar.get_next_component(VEVENT_COMPONENT)) {
            if (event == null ||
                child.get_first_property(RECURRENCEID_PROPERTY) == null) {
                event = child;
            }
        }
        if (event == null) {
            throw new InvitationError.INVALID("No event found");
        }
        this.event = event;

        this.method = Method.from_ical(calendar.get_method());
        if (calendar.get_first_property(METHOD_PROPERTY) == null) {
            // A bare .ics file without a method is just an event
            this.method = PUBLISH;
        }

        unowned string? uid = event.get_uid();
        if (Geary.String.is_empty(uid)) {
            throw new InvitationError.INVALID("Event has no UID");
        }
        this.uid = uid;

        if (event.get_first_property(RECURRENCEID_PROPERTY) != null) {
            this.recurrence_id = event.get_recurrenceid().as_ical_string();
            this.recurrence_instant = instant_of_recurrence_id(event, calendar);
        }
        this.sequence = event.get_sequence();
        this.summary = non_empty(event.get_summary());
        this.location = non_empty(event.get_location());
        this.is_recurring = (
            event.get_first_property(RRULE_PROPERTY) != null ||
            event.get_first_property(RDATE_PROPERTY) != null
        );
        this.is_cancelled = (
            event.get_first_property(STATUS_PROPERTY) != null &&
            event.get_status() == ICal.PropertyStatus.CANCELLED
        );

        load_times(event);
        load_conference_url(event);
        load_participants(event);
    }

    /**
     * Finds the attendee that is one of the given mailboxes.
     *
     * Returns null if none of the mailboxes was invited.
     */
    public Attendee? find_attendee(
        Gee.Collection<Geary.RFC822.MailboxAddress> mailboxes
    ) {
        foreach (var attendee in this.attendees) {
            if (find_mailbox(mailboxes, attendee.mailbox) != null) {
                return attendee;
            }
        }
        return null;
    }

    /** Whether one of the given mailboxes organizes the event. */
    public bool is_organized_by(
        Gee.Collection<Geary.RFC822.MailboxAddress> mailboxes
    ) {
        return (
            this.organizer != null &&
            find_mailbox(mailboxes, this.organizer) != null
        );
    }

    /**
     * Returns the iCalendar object as a string.
     */
    public string to_ical_string() {
        return this.calendar.as_ical_string();
    }

    /**
     * Returns a copy of the calendar with an attendee's response set.
     *
     * The copy keeps the original method and every event in it, so
     * it can be passed to a calendar to add or update the event, as
     * an iTIP-aware calendar client would.
     *
     * If the calendar already has the occurrence the invitation is
     * about under a differently written recurrence ID, pass that
     * calendar's RECURRENCE-ID property as `stored_recurrence_id`.
     * It then replaces the invitation's, since calendars look
     * occurrences up by how the ID is written, not by its instant.
     */
    public ICal.Component with_response(Attendee attendee,
                                        Response response,
                                        ICal.Property? stored_recurrence_id = null) {
        ICal.Component copy = this.calendar.clone();
        for (var child = copy.get_first_component(VEVENT_COMPONENT);
             child != null;
             child = copy.get_next_component(VEVENT_COMPONENT)) {
            var recurrence_id = child.get_first_property(RECURRENCEID_PROPERTY);
            if (stored_recurrence_id != null &&
                recurrence_id != null &&
                child.get_recurrenceid().as_ical_string() == this.recurrence_id) {
                child.remove_property(recurrence_id);
                child.add_property(stored_recurrence_id.clone());
            }
            var property = find_attendee_property(child, attendee);
            if (property != null) {
                property.set_parameter(
                    new ICal.Parameter.partstat(response.to_partstat())
                );
                property.remove_parameter_by_kind(RSVP_PARAMETER);
            }
        }
        return copy;
    }

    /**
     * Builds an iTIP reply to the invitation.
     *
     * The returned VCALENDAR has method REPLY and contains the event
     * with only the given attendee, whose status is set to the given
     * response, as RFC 5546 section 3.2.3 describes.
     */
    public ICal.Component build_reply(Attendee attendee,
                                      Response response,
                                      GLib.DateTime now) {
        var reply = new ICal.Component.vcalendar();
        reply.add_property(new ICal.Property.prodid(PRODID));
        reply.add_property(new ICal.Property.version("2.0"));
        reply.add_property(new ICal.Property.method(ICal.PropertyMethod.REPLY));

        // Include time zones so that the times copied below still
        // make sense to the recipient.
        for (var zone = this.calendar.get_first_component(VTIMEZONE_COMPONENT);
             zone != null;
             zone = this.calendar.get_next_component(VTIMEZONE_COMPONENT)) {
            reply.add_component(zone.clone());
        }

        var event = new ICal.Component.vevent();
        ICal.PropertyKind[] copied = {
            UID_PROPERTY,
            RECURRENCEID_PROPERTY,
            SEQUENCE_PROPERTY,
            ORGANIZER_PROPERTY,
            SUMMARY_PROPERTY,
            DTSTART_PROPERTY,
            DTEND_PROPERTY,
            DURATION_PROPERTY,
            LOCATION_PROPERTY
        };
        foreach (var kind in copied) {
            var property = this.event.get_first_property(kind);
            if (property != null) {
                event.add_property(property.clone());
            }
        }
        event.add_property(
            new ICal.Property.dtstamp(
                new ICal.Time.from_timet_with_zone(
                    (time_t) now.to_unix(),
                    0,
                    ICal.Timezone.get_utc_timezone()
                )
            )
        );

        var original = find_attendee_property(this.event, attendee);
        ICal.Property property = (original != null)
            ? original.clone()
            : new ICal.Property.attendee(MAILTO + attendee.mailbox.address);
        property.set_parameter(
            new ICal.Parameter.partstat(response.to_partstat())
        );
        property.remove_parameter_by_kind(RSVP_PARAMETER);
        event.add_property(property);

        reply.add_component(event);
        return reply;
    }

    private void load_times(ICal.Component event)
        throws InvitationError {
        ICal.Time start = event.get_dtstart();
        if (start == null || start.is_null_time()) {
            throw new InvitationError.INVALID("Event has no start");
        }
        this.is_all_day = start.is_date();
        this.start = to_date_time(start);

        ICal.Time? end = null;
        if (event.get_first_property(DTEND_PROPERTY) != null) {
            end = event.get_dtend();
        }
        if (end != null && !end.is_null_time()) {
            this.end = to_date_time(end);
        } else if (event.get_first_property(DURATION_PROPERTY) != null) {
            this.end = this.start.add_seconds(
                event.get_duration().as_int()
            );
        } else {
            // RFC 5545: Without an end, a date event lasts a day and
            // a date-time event takes no time.
            this.end = this.is_all_day ? this.start.add_days(1) : this.start;
        }
        if (this.end.compare(this.start) < 0) {
            this.end = this.start;
        }
    }

    private void load_conference_url(ICal.Component event) {
        for (var property = event.get_first_property(X_PROPERTY);
             property != null && this.conference_url == null;
             property = event.get_next_property(X_PROPERTY)) {
            string? name = property.get_x_name();
            if (name != null &&
                name.ascii_up() in CONFERENCE_PROPERTIES) {
                this.conference_url = non_empty(
                    property.get_value_as_string()
                );
            }
        }
        if (this.conference_url == null &&
            this.location != null &&
            (this.location.has_prefix("https://") ||
             this.location.has_prefix("http://"))) {
            this.conference_url = this.location;
        }
    }

    private void load_participants(ICal.Component event) {
        var organizer = event.get_first_property(ORGANIZER_PROPERTY);
        if (organizer != null) {
            this.organizer = to_mailbox(organizer, organizer.get_organizer());
        }

        for (var property = event.get_first_property(ATTENDEE_PROPERTY);
             property != null;
             property = event.get_next_property(ATTENDEE_PROPERTY)) {
            var mailbox = to_mailbox(property, property.get_attendee());
            if (mailbox == null) {
                continue;
            }

            Response response = NEEDS_ACTION;
            var partstat = property.get_first_parameter(PARTSTAT_PARAMETER);
            if (partstat != null) {
                response = Response.from_partstat(partstat.get_partstat());
            }

            bool is_optional = false;
            var role = property.get_first_parameter(ROLE_PARAMETER);
            if (role != null) {
                is_optional = (
                    role.get_role() == ICal.ParameterRole.OPTPARTICIPANT ||
                    role.get_role() == ICal.ParameterRole.NONPARTICIPANT
                );
            }

            this.attendees.add(new Attendee(mailbox, response, is_optional));
        }
    }

    private ICal.Property? find_attendee_property(ICal.Component event,
                                                  Attendee attendee) {
        for (var property = event.get_first_property(ATTENDEE_PROPERTY);
             property != null;
             property = event.get_next_property(ATTENDEE_PROPERTY)) {
            string? address = strip_mailto(property.get_attendee());
            if (address != null &&
                attendee.mailbox.equal_normalized(address)) {
                return property;
            }
        }
        return null;
    }

    private static Geary.RFC822.MailboxAddress?
        find_mailbox(Gee.Collection<Geary.RFC822.MailboxAddress> mailboxes,
                     Geary.RFC822.MailboxAddress target) {
        foreach (var mailbox in mailboxes) {
            if (mailbox.equal_normalized(target.address)) {
                return mailbox;
            }
        }
        return null;
    }

    private static Geary.RFC822.MailboxAddress? to_mailbox(ICal.Property property,
                                                           string? value) {
        string? address = strip_mailto(value);
        if (address == null) {
            return null;
        }
        string? name = null;
        var cn = property.get_first_parameter(CN_PARAMETER);
        if (cn != null) {
            name = non_empty(cn.get_cn());
        }
        return new Geary.RFC822.MailboxAddress(name, address);
    }

    private static string? strip_mailto(string? value) {
        if (value == null) {
            return null;
        }
        string address = value.strip();
        if (address.ascii_down().has_prefix(MAILTO)) {
            address = address.substring(MAILTO.length);
        }
        return (address.contains("@")) ? address : null;
    }

    /**
     * Returns the instant of an event's recurrence ID, if known.
     *
     * The ID's time zone is looked up in the given calendar, if any,
     * and in libical's built-in zones otherwise.
     */
    internal static int64? instant_of_recurrence_id(ICal.Component event,
                                                  ICal.Component? calendar) {
        var property = event.get_first_property(RECURRENCEID_PROPERTY);
        if (property == null) {
            return null;
        }
        ICal.Time time = property.get_recurrenceid();
        if (time == null || time.is_null_time() || time.is_date()) {
            return null;
        }
        if (time.is_utc()) {
            return (int64) time.as_timet_with_zone(
                ICal.Timezone.get_utc_timezone()
            );
        }

        var tzid = property.get_first_parameter(TZID_PARAMETER);
        if (tzid == null || tzid.get_tzid() == null) {
            // Floating time: not an instant
            return null;
        }
        ICal.Timezone? zone = null;
        if (calendar != null) {
            zone = calendar.get_timezone(tzid.get_tzid());
        }
        if (zone == null) {
            zone = ICal.Timezone.get_builtin_timezone(tzid.get_tzid());
        }
        if (zone == null) {
            return null;
        }
        return (int64) time.as_timet_with_zone(zone);
    }

    private static GLib.DateTime to_date_time(ICal.Time time) {
        if (time.is_date()) {
            return new GLib.DateTime.local(
                time.get_year(), time.get_month(), time.get_day(), 0, 0, 0
            );
        }

        unowned ICal.Timezone? zone = time.get_timezone();
        if (time.is_utc()) {
            zone = ICal.Timezone.get_utc_timezone();
        }
        if (zone == null) {
            // Floating time: the same wall clock time everywhere
            return new GLib.DateTime.local(
                time.get_year(), time.get_month(), time.get_day(),
                time.get_hour(), time.get_minute(), time.get_second()
            );
        }
        return new GLib.DateTime.from_unix_local(
            (int64) time.as_timet_with_zone(zone)
        );
    }

    private static string? non_empty(string? value) {
        return Geary.String.is_empty_or_whitespace(value) ? null : value.strip();
    }

}
