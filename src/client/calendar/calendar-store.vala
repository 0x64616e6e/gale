/*
 * Copyright 2026 Dragos Boca
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Access to the desktop's calendars, as provided by evolution-data-server.
 *
 * These are the same calendars that GNOME Calendar, Evolution and the
 * GNOME Shell clock show, including those of GNOME Online Accounts,
 * so events added or changed here show up there.
 */
internal class Calendar.Store : Geary.BaseObject {


    /**
     * How long to wait for a calendar's backend to go online.
     *
     * Backends of online accounts can take a long time to report
     * being online, or never do when the network or the account has
     * problems. Once the wait is over the client works from the
     * backend's local copy, and changes are uploaded when it is back
     * online, so there is no point in waiting long. A value of 0
     * would wait forever.
     */
    private const uint32 CONNECT_TIMEOUT_SEC = 2;

    private static Store? instance = null;
    // Created on first use: static field initialisers only run once
    // the class has been initialised, which get_default() precedes.
    private static Geary.Nonblocking.Mutex? instance_lock = null;


    /** A calendar that can hold events. */
    public class Source : Geary.BaseObject {

        /** The calendar's name, e.g. "Work". */
        public string display_name {
            get { return this.source.get_display_name(); }
        }

        /**
         * The identity of the calendar's account, if any.
         *
         * For calendars of GNOME Online Accounts this is usually the
         * account's email address.
         */
        public string? account_identity { get; private set; }

        /** The name of the calendar's account, if any. */
        public string? account_name { get; private set; }

        /** Whether events can be added to and changed in the calendar. */
        public bool is_writable {
            get { return !this.client.is_readonly(); }
        }

        /**
         * Whether the calendar's server sends iTIP messages itself.
         *
         * If true, saving a response to an invitation is enough for
         * the organizer to be told about it, and no email reply must
         * be sent, otherwise the organizer would get it twice.
         */
        public bool sends_replies {
            get { return this.client.check_save_schedules(); }
        }

        internal E.Source source { get; private set; }
        internal ECal.Client client { get; private set; }

        internal Source(E.Source source,
                        E.Source? collection,
                        ECal.Client client) {
            this.source = source;
            this.client = client;
            if (collection != null) {
                this.account_name = collection.get_display_name();
                var extension = (E.SourceCollection)
                    collection.get_extension(E.SOURCE_EXTENSION_COLLECTION);
                this.account_identity = extension.get_identity();
            }
        }

    }


    /** An existing event that overlaps with an invitation. */
    public class Conflict : Geary.BaseObject {

        /** The calendar the event is in. */
        public Source calendar { get; private set; }

        /** The event's title. */
        public string summary { get; private set; }

        internal Conflict(Source calendar, string summary) {
            this.calendar = calendar;
            this.summary = summary;
        }

    }


    /**
     * Returns the shared store, connecting to the calendars if needed.
     */
    public static async Store get_default(GLib.Cancellable? cancellable)
        throws GLib.Error {
        if (instance_lock == null) {
            instance_lock = new Geary.Nonblocking.Mutex();
        }
        int token = yield instance_lock.claim_async(cancellable);
        GLib.Error? error = null;
        if (instance == null) {
            try {
                var registry = yield new E.SourceRegistry(cancellable);
                instance = new Store(registry);
            } catch (GLib.Error err) {
                error = err;
            }
        }
        instance_lock.release(ref token);
        if (error != null) {
            throw error;
        }
        return instance;
    }


    private E.SourceRegistry registry;
    private Gee.Map<string,Source> sources = new Gee.HashMap<string,Source>();


    private Store(E.SourceRegistry registry) {
        this.registry = registry;
        this.registry.source_removed.connect(on_source_removed);
        this.registry.source_changed.connect(on_source_removed);
    }

    /**
     * Lists all enabled event calendars that could be connected to.
     *
     * Calendars that fail to connect, e.g. because their account is
     * offline, are left out.
     */
    public async Gee.List<Source> list_calendars(GLib.Cancellable? cancellable)
        throws GLib.Error {
        // Open all calendars at once, since each may take up to
        // CONNECT_TIMEOUT_SEC, and keep the registry's order.
        GLib.List<E.Source> sources =
            this.registry.list_enabled(E.SOURCE_EXTENSION_CALENDAR);
        int count = (int) sources.length();
        var opened = new Source?[count];
        int pending = count;
        GLib.SourceFunc resume = list_calendars.callback;

        int index = 0;
        foreach (var source in sources) {
            int i = index++;
            this.open.begin(source, cancellable, (obj, res) => {
                    try {
                        opened[i] = this.open.end(res);
                    } catch (GLib.Error err) {
                        debug(
                            "Could not open calendar %s: %s",
                            source.get_display_name(), err.message
                        );
                    }
                    if (--pending == 0) {
                        resume();
                    }
                });
        }
        if (count > 0) {
            yield;
        }
        if (cancellable != null && cancellable.is_cancelled()) {
            throw new GLib.IOError.CANCELLED("Listing calendars cancelled");
        }

        var calendars = new Gee.ArrayList<Source>();
        foreach (var calendar in opened) {
            if (calendar != null) {
                calendars.add(calendar);
            }
        }
        return calendars;
    }

    /**
     * Picks the calendar invitations for an account should go in.
     *
     * The calendar of an online account with one of the given
     * addresses is preferred, since its server knows about the
     * invitation and can send replies. Among an account's calendars,
     * the one named after the address is preferred, since that is
     * what Google calls the primary calendar. If there is no such
     * account, the default calendar is used if it is writable.
     */
    public Source? choose_calendar(
        Gee.Collection<Source> calendars,
        Gee.Collection<Geary.RFC822.MailboxAddress> addresses
    ) {
        Source? account_calendar = null;
        foreach (var calendar in calendars) {
            if (!calendar.is_writable || calendar.account_identity == null) {
                continue;
            }
            foreach (var address in addresses) {
                if (!address.equal_normalized(calendar.account_identity)) {
                    continue;
                }
                if (address.equal_normalized(calendar.display_name)) {
                    return calendar;
                }
                if (account_calendar == null) {
                    account_calendar = calendar;
                }
            }
        }
        if (account_calendar != null) {
            return account_calendar;
        }

        var default_source = this.registry.ref_default_calendar();
        Source? first_writable = null;
        foreach (var calendar in calendars) {
            if (!calendar.is_writable) {
                continue;
            }
            if (calendar.source.equal(default_source)) {
                return calendar;
            }
            if (first_writable == null) {
                first_writable = calendar;
            }
        }
        return first_writable;
    }

    /**
     * Returns an attendee's current response to an event in a calendar.
     *
     * Returns null if the calendar does not have the event.
     */
    public async Invitation? find_event(Source calendar,
                                        Invitation invitation,
                                        GLib.Cancellable? cancellable)
        throws GLib.Error {
        ICal.Component? stored = yield find_stored(
            calendar, invitation, cancellable
        );
        if (stored == null) {
            return null;
        }
        var wrapper = new ICal.Component.vcalendar();
        wrapper.add_component(stored);
        return new Invitation.from_string(wrapper.as_ical_string());
    }

    /**
     * Finds events in any calendar that overlap with an invitation.
     *
     * Events marked as free time, cancelled events, events that one
     * of the given addresses declined, and the invitation's own event
     * are not counted. Nor are all-day events, such as holidays and
     * birthdays, if the invitation is for a time of day.
     */
    public async Gee.List<Conflict> find_conflicts(
        Gee.Collection<Source> calendars,
        Invitation invitation,
        Gee.Collection<Geary.RFC822.MailboxAddress> addresses,
        GLib.Cancellable? cancellable
    ) throws GLib.Error {
        var conflicts = new Gee.ArrayList<Conflict>();
        if (invitation.start.compare(invitation.end) >= 0) {
            return conflicts;
        }

        string query = "(occur-in-time-range? (make-time \"%s\") (make-time \"%s\"))".printf(
            to_query_time(invitation.start),
            to_query_time(invitation.end)
        );
        foreach (var calendar in calendars) {
            GLib.SList<ECal.Component> found;
            try {
                yield calendar.client.get_object_list_as_comps(
                    query, cancellable, out found
                );
            } catch (GLib.IOError.CANCELLED err) {
                throw err;
            } catch (GLib.Error err) {
                debug(
                    "Could not search calendar %s: %s",
                    calendar.display_name, err.message
                );
                continue;
            }

            foreach (unowned ECal.Component component in found) {
                ICal.Component event = component.get_icalcomponent();
                if (event.get_uid() == invitation.uid) {
                    continue;
                }
                if (event.get_first_property(TRANSP_PROPERTY) != null &&
                    event.get_first_property(TRANSP_PROPERTY).get_transp() ==
                    ICal.PropertyTransp.TRANSPARENT) {
                    continue;
                }
                if (event.get_first_property(STATUS_PROPERTY) != null &&
                    event.get_status() == ICal.PropertyStatus.CANCELLED) {
                    continue;
                }
                if (!invitation.is_all_day && event.get_dtstart().is_date()) {
                    continue;
                }
                if (is_declined(event, addresses)) {
                    continue;
                }
                string summary = event.get_summary() ?? "";
                conflicts.add(new Conflict(calendar, summary));
            }
        }
        return conflicts;
    }

    /**
     * Saves an attendee's response to an invitation in a calendar.
     *
     * The event is added to the calendar if it is not there yet, or
     * updated otherwise. If {@link Source.sends_replies} is true, the
     * calendar's server then tells the organizer.
     */
    public async void save_response(Source calendar,
                                    Invitation invitation,
                                    Invitation.Attendee attendee,
                                    Invitation.Response response,
                                    GLib.Cancellable? cancellable)
        throws GLib.Error {
        // Use the calendar's own recurrence ID for the occurrence, if
        // it differs: the backend looks occurrences up by how the ID
        // is written, and would otherwise not find the stored one.
        ICal.Property? stored_recurrence_id = null;
        if (invitation.recurrence_id != null) {
            ICal.Component? stored = yield find_stored(
                calendar, invitation, cancellable
            );
            if (stored != null &&
                stored.get_first_property(RECURRENCEID_PROPERTY) != null &&
                stored.get_recurrenceid().as_ical_string() !=
                invitation.recurrence_id) {
                stored_recurrence_id =
                    stored.get_first_property(RECURRENCEID_PROPERTY);
            }
        }
        yield calendar.client.receive_objects(
            invitation.with_response(attendee, response, stored_recurrence_id),
            ECal.OperationFlags.NONE,
            cancellable
        );
    }

    /** Adds an event that was published, without responding to it. */
    public async void add_event(Source calendar,
                                Invitation invitation,
                                GLib.Cancellable? cancellable)
        throws GLib.Error {
        yield calendar.client.receive_objects(
            new ICal.Component.from_string(invitation.to_ical_string()),
            ECal.OperationFlags.NONE,
            cancellable
        );
    }

    /**
     * Removes a cancelled event, or a cancelled occurrence of it.
     *
     * No message is sent about the removal, since the organizer
     * already knows the event was cancelled.
     */
    public async void remove_event(Source calendar,
                                   Invitation invitation,
                                   GLib.Cancellable? cancellable)
        throws GLib.Error {
        ICal.Component? stored = yield find_stored(
            calendar, invitation, cancellable
        );
        if (stored == null) {
            throw ECal.Client.error_create(OBJECT_NOT_FOUND, null);
        }
        // Remove the occurrence by the calendar's own ID for it
        string? recurrence_id = invitation.recurrence_id;
        if (stored.get_first_property(RECURRENCEID_PROPERTY) != null) {
            recurrence_id = stored.get_recurrenceid().as_ical_string();
        }
        yield calendar.client.remove_object(
            invitation.uid,
            recurrence_id,
            recurrence_id != null
                ? ECal.ObjModType.THIS
                : ECal.ObjModType.ALL,
            ECal.OperationFlags.DISABLE_ITIP_MESSAGE,
            cancellable
        );
    }

    /**
     * Finds the calendar's copy of the event an invitation is about.
     *
     * For an invitation to the whole event, this is the series. For
     * one to an occurrence, this is the calendar's copy of that
     * occurrence, matched by instant since the calendar may write
     * its recurrence ID differently, e.g. Google in UTC and Outlook
     * in the organizer's time zone. If the calendar only has the
     * series, the series is returned, since the occurrence is part
     * of it.
     */
    private async ICal.Component? find_stored(Source calendar,
                                              Invitation invitation,
                                              GLib.Cancellable? cancellable)
        throws GLib.Error {
        GLib.SList<ECal.Component> found;
        try {
            yield calendar.client.get_objects_for_uid(
                invitation.uid, cancellable, out found
            );
        } catch (GLib.Error err) {
            if (is_not_found(err)) {
                return null;
            }
            throw err;
        }

        ICal.Component? series = null;
        foreach (unowned ECal.Component component in found) {
            unowned ICal.Component event = component.get_icalcomponent();
            if (event.get_first_property(RECURRENCEID_PROPERTY) == null) {
                series = event;
                if (invitation.recurrence_id == null) {
                    break;
                }
                continue;
            }
            if (invitation.recurrence_id == null) {
                continue;
            }
            if (event.get_recurrenceid().as_ical_string() ==
                invitation.recurrence_id) {
                return event.clone();
            }
            int64? instant = Invitation.instant_of_recurrence_id(event, null);
            if (instant != null &&
                invitation.recurrence_instant != null &&
                instant == invitation.recurrence_instant) {
                return event.clone();
            }
        }
        return (series != null) ? series.clone() : null;
    }

    private async Source open(E.Source source, GLib.Cancellable? cancellable)
        throws GLib.Error {
        Source? calendar = this.sources.get(source.get_uid());
        if (calendar == null) {
            var client = (ECal.Client) yield ECal.Client.connect(
                source, EVENTS, CONNECT_TIMEOUT_SEC, cancellable
            );
            calendar = new Source(
                source,
                this.registry.find_extension(
                    source, E.SOURCE_EXTENSION_COLLECTION
                ),
                client
            );
            this.sources.set(source.get_uid(), calendar);
        }
        return calendar;
    }

    private void on_source_removed(E.Source source) {
        this.sources.unset(source.get_uid());
    }

    private static bool is_declined(
        ICal.Component event,
        Gee.Collection<Geary.RFC822.MailboxAddress> addresses
    ) {
        for (var property = event.get_first_property(ATTENDEE_PROPERTY);
             property != null;
             property = event.get_next_property(ATTENDEE_PROPERTY)) {
            var partstat = property.get_first_parameter(PARTSTAT_PARAMETER);
            if (partstat == null ||
                partstat.get_partstat() != ICal.ParameterPartstat.DECLINED) {
                continue;
            }
            string value = property.get_attendee() ?? "";
            if (value.ascii_down().has_prefix("mailto:")) {
                value = value.substring("mailto:".length);
            }
            foreach (var address in addresses) {
                if (address.equal_normalized(value)) {
                    return true;
                }
            }
        }
        return false;
    }

    private static bool is_not_found(GLib.Error err) {
        return (
            err.domain == ECal.Client.error_quark() &&
            err.code == ECal.ClientError.OBJECT_NOT_FOUND
        );
    }

    private static string to_query_time(GLib.DateTime time) {
        return time.to_utc().format("%Y%m%dT%H%M%SZ");
    }

}
