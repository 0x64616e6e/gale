/*
 * Copyright 2026 Dragos Boca
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Calendar.InvitationTest : TestCase {


    private const string REQUEST_ICS = """BEGIN:VCALENDAR
PRODID:-//Google Inc//Google Calendar 70.9054//EN
VERSION:2.0
CALSCALE:GREGORIAN
METHOD:REQUEST
BEGIN:VTIMEZONE
TZID:Europe/Bucharest
BEGIN:STANDARD
DTSTART:19701025T040000
TZOFFSETFROM:+0300
TZOFFSETTO:+0200
RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU
END:STANDARD
BEGIN:DAYLIGHT
DTSTART:19700329T030000
TZOFFSETFROM:+0200
TZOFFSETTO:+0300
RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU
END:DAYLIGHT
END:VTIMEZONE
BEGIN:VEVENT
DTSTART;TZID=Europe/Bucharest:20261215T100000
DTEND;TZID=Europe/Bucharest:20261215T103000
RRULE:FREQ=WEEKLY;BYDAY=TU
DTSTAMP:20261210T120000Z
ORGANIZER;CN=Alice Organizer:mailto:alice@example.com
UID:abc123@google.com
ATTENDEE;CUTYPE=INDIVIDUAL;ROLE=REQ-PARTICIPANT;PARTSTAT=ACCEPTED;CN=Alice
 Organizer:mailto:alice@example.com
ATTENDEE;CUTYPE=INDIVIDUAL;ROLE=REQ-PARTICIPANT;PARTSTAT=NEEDS-ACTION;RSVP=
 TRUE;CN=Bob;X-NUM-GUESTS=0:mailto:Bob@Example.com
ATTENDEE;CUTYPE=INDIVIDUAL;ROLE=OPT-PARTICIPANT;PARTSTAT=TENTATIVE;CN=Carol:
 mailto:carol@example.com
X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij
LOCATION:Room 4
SEQUENCE:2
STATUS:CONFIRMED
SUMMARY:Weekly sync
TRANSP:OPAQUE
END:VEVENT
END:VCALENDAR
""";

    private const string CANCEL_ICS = """BEGIN:VCALENDAR
VERSION:2.0
METHOD:CANCEL
BEGIN:VEVENT
UID:abc123@google.com
RECURRENCE-ID:20261222T080000Z
DTSTART:20261222T080000Z
DTEND:20261222T083000Z
SEQUENCE:3
STATUS:CANCELLED
SUMMARY:Weekly sync
ORGANIZER:mailto:alice@example.com
ATTENDEE:mailto:bob@example.com
END:VEVENT
END:VCALENDAR
""";

    private const string ALL_DAY_ICS = """BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:offsite@example.com
DTSTART;VALUE=DATE:20270104
DTEND;VALUE=DATE:20270106
SUMMARY:Offsite
END:VEVENT
END:VCALENDAR
""";


    // An Outlook update to one occurrence of a series, with the
    // occurrence in the organizer's time zone
    private const string OCCURRENCE_ICS = """BEGIN:VCALENDAR
METHOD:REQUEST
VERSION:2.0
BEGIN:VTIMEZONE
TZID:W. Europe Standard Time
BEGIN:STANDARD
DTSTART:16010101T030000
TZOFFSETFROM:+0200
TZOFFSETTO:+0100
RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10
END:STANDARD
BEGIN:DAYLIGHT
DTSTART:16010101T020000
TZOFFSETFROM:+0100
TZOFFSETTO:+0200
RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=3
END:DAYLIGHT
END:VTIMEZONE
BEGIN:VEVENT
UID:040000008200E00074C5B7101A82E00800000000
RECURRENCE-ID;TZID=W. Europe Standard Time:20261209T100000
DTSTART;TZID=W. Europe Standard Time:20261209T133000
DTEND;TZID=W. Europe Standard Time:20261209T140000
SEQUENCE:1
SUMMARY:Occurrence
ORGANIZER:mailto:alice@example.com
ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:bob@example.com
END:VEVENT
END:VCALENDAR
""";

    public InvitationTest() {
        base("Calendar.InvitationTest");
        add_test("parse_request", parse_request);
        add_test("parse_cancel", parse_cancel);
        add_test("parse_all_day_without_method", parse_all_day_without_method);
        add_test("parse_invalid", parse_invalid);
        add_test("find_attendee", find_attendee);
        add_test("with_response", with_response);
        add_test("build_reply", build_reply);
        add_test("find_attachment", find_attachment);
        add_test("recurrence_instant", recurrence_instant);
        add_test("with_response_stored_recurrence_id",
                 with_response_stored_recurrence_id);
    }

    public void parse_request() throws GLib.Error {
        var invitation = new Invitation.from_string(REQUEST_ICS);

        assert_true(invitation.method == REQUEST, "method");
        assert_equal(invitation.uid, "abc123@google.com");
        assert_null(invitation.recurrence_id, "recurrence id");
        assert_equal<int?>(invitation.sequence, 2);
        assert_equal(invitation.summary, "Weekly sync");
        assert_equal(invitation.location, "Room 4");
        assert_equal(
            invitation.conference_url, "https://meet.google.com/abc-defg-hij"
        );
        assert_true(invitation.is_recurring, "recurring");
        assert_false(invitation.is_all_day, "all day");
        assert_false(invitation.is_cancelled, "cancelled");

        // 10:00 in Bucharest in December is 08:00 UTC
        assert_equal<int64?>(
            invitation.start.to_unix(),
            new GLib.DateTime.utc(2026, 12, 15, 8, 0, 0).to_unix()
        );
        assert_equal<int64?>(
            invitation.end.to_unix(),
            new GLib.DateTime.utc(2026, 12, 15, 8, 30, 0).to_unix()
        );

        assert_nonnull(invitation.organizer);
        assert_equal(invitation.organizer.address, "alice@example.com");
        assert_equal(invitation.organizer.name, "Alice Organizer");

        assert_collection(invitation.attendees).size(3);
        var carol = invitation.attendees.get(2);
        assert_equal(carol.mailbox.address, "carol@example.com");
        assert_true(carol.response == TENTATIVE, "carol's response");
        assert_true(carol.is_optional, "carol is optional");
    }

    public void parse_cancel() throws GLib.Error {
        var invitation = new Invitation.from_string(CANCEL_ICS);

        assert_true(invitation.method == CANCEL, "method");
        assert_true(invitation.is_cancelled, "cancelled");
        assert_equal(invitation.recurrence_id, "20261222T080000Z");
        assert_null(invitation.organizer.name, "organizer name");
    }

    public void parse_all_day_without_method() throws GLib.Error {
        var invitation = new Invitation.from_string(ALL_DAY_ICS);

        assert_true(invitation.method == PUBLISH, "method");
        assert_true(invitation.is_all_day, "all day");
        assert_equal<int?>(invitation.start.get_day_of_month(), 4);
        assert_equal<int?>(invitation.end.get_day_of_month(), 6);
        assert_collection(invitation.attendees).is_empty();
    }

    public void parse_invalid() throws GLib.Error {
        try {
            new Invitation.from_string("not a calendar");
            assert_not_reached();
        } catch (InvitationError.INVALID err) {
            // All good
        }

        try {
            new Invitation.from_string(
                "BEGIN:VCALENDAR\nVERSION:2.0\nEND:VCALENDAR\n"
            );
            assert_not_reached();
        } catch (InvitationError.INVALID err) {
            // All good
        }
    }

    public void find_attendee() throws GLib.Error {
        var invitation = new Invitation.from_string(REQUEST_ICS);

        var bob = invitation.find_attendee(
            Geary.Collection.single(
                new Geary.RFC822.MailboxAddress(null, "bob@example.com")
            )
        );
        assert_nonnull(bob);
        assert_true(bob.response == NEEDS_ACTION, "bob's response");
        assert_false(bob.is_optional, "bob is optional");

        assert_null(
            invitation.find_attendee(
                Geary.Collection.single(
                    new Geary.RFC822.MailboxAddress(null, "dan@example.com")
                )
            ),
            "dan"
        );

        assert_true(
            invitation.is_organized_by(
                Geary.Collection.single(
                    new Geary.RFC822.MailboxAddress(null, "ALICE@example.com")
                )
            ),
            "alice organizes"
        );
    }

    public void with_response() throws GLib.Error {
        var invitation = new Invitation.from_string(REQUEST_ICS);
        var bob = invitation.find_attendee(
            Geary.Collection.single(
                new Geary.RFC822.MailboxAddress(null, "bob@example.com")
            )
        );

        var updated = new Invitation.from_string(
            invitation.with_response(bob, ACCEPTED).as_ical_string()
        );

        assert_true(updated.method == REQUEST, "method");
        assert_true(updated.attendees.get(1).response == ACCEPTED, "bob");
        assert_true(updated.attendees.get(2).response == TENTATIVE, "carol");
        assert_false(
            updated.to_ical_string().contains("RSVP"), "RSVP removed"
        );
        // The original must not be changed
        assert_true(invitation.attendees.get(1).response == NEEDS_ACTION);
    }

    public void build_reply() throws GLib.Error {
        var invitation = new Invitation.from_string(REQUEST_ICS);
        var bob = invitation.find_attendee(
            Geary.Collection.single(
                new Geary.RFC822.MailboxAddress(null, "bob@example.com")
            )
        );

        var reply_data = invitation.build_reply(
            bob, DECLINED, new GLib.DateTime.now_utc()
        ).as_ical_string();
        var reply = new Invitation.from_string(reply_data);

        assert_true(reply.method == REPLY, "method");
        assert_equal(reply.uid, invitation.uid);
        assert_equal<int?>(reply.sequence, 2);
        assert_equal<int64?>(reply.start.to_unix(), invitation.start.to_unix());
        assert_equal(reply.organizer.address, "alice@example.com");
        assert_collection(reply.attendees).size(1);
        assert_equal(reply.attendees.get(0).mailbox.address, "Bob@Example.com");
        assert_true(reply.attendees.get(0).response == DECLINED, "response");
        assert_true(reply_data.contains("DTSTAMP:"), "DTSTAMP");
        assert_true(reply_data.contains("BEGIN:VTIMEZONE"), "time zone");
        assert_false(reply.is_recurring, "reply is not recurring");
    }

    public void recurrence_instant() throws GLib.Error {
        var invitation = new Invitation.from_string(OCCURRENCE_ICS);
        assert_equal(invitation.recurrence_id, "20261209T100000");

        // 10:00 in Central Europe in December is 09:00 UTC, which is
        // how Google stores the same occurrence.
        int64 expected = new GLib.DateTime.utc(2026, 12, 9, 9, 0, 0).to_unix();
        assert_equal<int64?>(invitation.recurrence_instant, expected);

        var google = new ICal.Component.from_string(
            "BEGIN:VEVENT\r\nUID:x\r\nRECURRENCE-ID:20261209T090000Z\r\nEND:VEVENT\r\n"
        );
        assert_equal<int64?>(
            Invitation.instant_of_recurrence_id(google, null), expected
        );

        assert_null(new Invitation.from_string(REQUEST_ICS).recurrence_instant);
    }

    public void with_response_stored_recurrence_id() throws GLib.Error {
        var invitation = new Invitation.from_string(OCCURRENCE_ICS);
        var bob = invitation.find_attendee(
            Geary.Collection.single(
                new Geary.RFC822.MailboxAddress(null, "bob@example.com")
            )
        );
        var stored = new ICal.Property.recurrenceid(
            new ICal.Time.from_string("20261209T090000Z")
        );

        var updated = new Invitation.from_string(
            invitation.with_response(bob, ACCEPTED, stored).as_ical_string()
        );

        assert_equal(updated.recurrence_id, "20261209T090000Z");
        assert_equal<int64?>(
            updated.recurrence_instant, invitation.recurrence_instant
        );
        assert_true(updated.attendees.get(0).response == ACCEPTED, "bob");
    }

    public void find_attachment() throws GLib.Error {
        assert_null(
            Invitation.find_attachment(new Gee.ArrayList<Geary.Attachment>())
        );
    }

}
