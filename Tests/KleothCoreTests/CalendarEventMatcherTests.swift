import Testing
import Foundation
@testable import KleothCore

@Suite struct CalendarEventMatcherTests {
    let t = Date(timeIntervalSince1970: 1_758_708_000)
    func c(_ title: String, start: TimeInterval, end: TimeInterval, allDay: Bool = false, cancelled: Bool = false,
           declined: Bool = false, others: Int = 0, link: String = "") -> CalendarCandidate {
        CalendarCandidate(title: title, start: t.addingTimeInterval(start), end: t.addingTimeInterval(end), isAllDay: allDay,
                          isCancelled: cancelled, declinedByUser: declined, otherAttendeeCount: others, linkText: link)
    }

    @Test func allDayCancelledAndDeclinedAreOut() {
        let out = [c("Day", start: -36000, end: 50000, allDay: true), c("Gone", start: -60, end: 1800, cancelled: true),
                   c("No", start: -60, end: 1800, declined: true, others: 3)]
        #expect(CalendarEventMatcher.best(out, at: t, serviceId: nil) == nil)
    }

    @Test func attendeesBeatASoloBlockAndAServiceLinkBeatsBoth() {
        let solo = c("Focus", start: -600, end: 3000)
        let sync = c("Weekly sync", start: -120, end: 1800, others: 4)
        let meet = c("Design review", start: 180, end: 1800, others: 2, link: "https://meet.google.com/abc-defg-hij")
        #expect(CalendarEventMatcher.best([solo, sync], at: t, serviceId: nil) == sync)
        #expect(CalendarEventMatcher.best([solo, sync, meet], at: t, serviceId: "google-meet") == meet)
        #expect(CalendarEventMatcher.best([solo, sync, meet], at: t, serviceId: "Google Meet") == meet)
        #expect(CalendarEventMatcher.best([solo, sync, meet], at: t, serviceId: "zoom") == sync)   // no zoom link: attendees tie → the closer start (sync, −120 s) wins
    }

    @Test func closestStartThenShorterWinsTies() {
        let far = c("A", start: -240, end: 3600, others: 1)
        let near = c("B", start: -30, end: 3600, others: 1)
        let nearShort = c("C", start: -30, end: 1800, others: 1)
        #expect(CalendarEventMatcher.best([far, near], at: t, serviceId: nil) == near)
        #expect(CalendarEventMatcher.best([near, nearShort], at: t, serviceId: nil) == nearShort)
    }

    @Test func onlyEventsOverlappingFiveMinutesCount() {
        let past = c("Earlier", start: -7200, end: -600, others: 2)
        let later = c("Later", start: 900, end: 3600, others: 2)
        let soon = c("Soon", start: 240, end: 3600, others: 2)
        #expect(CalendarEventMatcher.best([past, later], at: t, serviceId: nil) == nil)
        #expect(CalendarEventMatcher.best([past, later, soon], at: t, serviceId: nil) == soon)
        #expect(CalendarEventMatcher.best([], at: t, serviceId: nil) == nil)
    }

    /// Task 11 review, minor 3: a blank service is no service — "  " must not
    /// match the double space an empty location leaves in the link text.
    @Test func aBlankServiceIdIsNoService() {
        let solo = c("Focus", start: -60, end: 1800, link: "https://example.com  notes")
        let sync = c("Weekly sync", start: -120, end: 1800, others: 4)
        #expect(CalendarEventMatcher.best([solo, sync], at: t, serviceId: "  ") == sync)
        #expect(CalendarEventMatcher.best([solo, sync], at: t, serviceId: "") == sync)
        #expect(CalendarEventMatcher.best([solo, sync], at: t, serviceId: nil) == sync)
    }
}

/// Personal-context design §1 (2026-12-06): an event already running when the
/// recording starts matches, the event "Up next" started the recording for
/// wins wherever it sits, and a timed event longer than 12 hours is out like
/// an all-day one. Invented events only.
@Suite struct CalendarEventMatcherPinnedTests {
    let t = Date(timeIntervalSince1970: 1_758_708_000)
    func c(_ title: String, start: TimeInterval, end: TimeInterval, others: Int = 0, link: String = "",
           id: String? = nil, cancelled: Bool = false, declined: Bool = false) -> CalendarCandidate {
        CalendarCandidate(title: title, start: t.addingTimeInterval(start), end: t.addingTimeInterval(end), isAllDay: false,
                          isCancelled: cancelled, declinedByUser: declined, otherAttendeeCount: others, linkText: link,
                          eventId: id)
    }

    @Test func anEventJoinedLateStillMatches() {
        // Joined 40 minutes into a two-hour workshop: the only event running.
        let workshop = c("Workshop", start: -2400, end: 4800, others: 6)
        #expect(CalendarEventMatcher.best([workshop], at: t, serviceId: nil) == workshop)
        // The previous call ran over: the next one, 12 minutes in, beats the one that ended 10 minutes ago.
        let previous = c("Earlier call", start: -3600, end: -600, others: 2)
        let current = c("Planning", start: -720, end: 1800, others: 3)
        #expect(CalendarEventMatcher.best([previous, current], at: t, serviceId: nil) == current)
    }

    @Test func aRunningMeetingWithPeopleBeatsASoloBlockStartingNow() {
        let running = c("Design review", start: -1500, end: 1800, others: 2)
        let focus = c("Focus", start: 0, end: 3600)
        #expect(CalendarEventMatcher.best([focus, running], at: t, serviceId: nil) == running)
    }

    @Test func aTimedEventLongerThanTwelveHoursIsOut() {
        let conference = c("Conference week", start: -86_400, end: 86_400 * 3, others: 40)
        let call = c("Vendor call", start: -60, end: 1800)
        #expect(CalendarEventMatcher.best([conference, call], at: t, serviceId: nil) == call)
        #expect(CalendarEventMatcher.best([conference], at: t, serviceId: nil) == nil)
        // Exactly twelve hours still counts.
        let longDay = c("Offsite", start: -3600, end: 39_600, others: 5)
        #expect(CalendarEventMatcher.best([longDay], at: t, serviceId: nil) == longDay)
    }

    @Test func thePinnedEventWinsWhereverItSits() {
        // Recorded from Up next ten minutes early: outside ±5 min, and a solo block is closer.
        let pinned = c("Weekly sync", start: 600, end: 2400, others: 4, id: "evt-weekly")
        let focus = c("Focus", start: -60, end: 1800, link: "https://zoom.us/j/1")
        let key = CalendarEventKey(id: "evt-weekly", start: t.addingTimeInterval(600))
        #expect(CalendarEventMatcher.best([focus, pinned], at: t, serviceId: "zoom", pinned: key) == pinned)
        // Without the pin the usual rule picks the service link.
        #expect(CalendarEventMatcher.best([focus, pinned], at: t, serviceId: "zoom") == focus)
    }

    @Test func aPinMatchesOnlyTheSameOccurrence() {
        // Two occurrences of one weekly event share the id; the start tells them apart.
        let thisWeek = c("Weekly sync", start: -60, end: 1800, others: 4, id: "evt-weekly")
        let other = c("Other", start: -30, end: 1800, others: 1)
        let lastWeek = CalendarEventKey(id: "evt-weekly", start: t.addingTimeInterval(-7 * 86_400))
        #expect(CalendarEventMatcher.best([thisWeek, other], at: t, serviceId: nil, pinned: lastWeek) == other)
    }

    @Test func aCancelledPinnedEventFallsBackToTheUsualChoice() {
        let pinned = c("Weekly sync", start: -60, end: 1800, others: 4, id: "evt-weekly", cancelled: true)
        let other = c("Other", start: -30, end: 1800, others: 1)
        let key = CalendarEventKey(id: "evt-weekly", start: t.addingTimeInterval(-60))
        #expect(CalendarEventMatcher.best([pinned, other], at: t, serviceId: nil, pinned: key) == other)
    }

    /// Review round (design §11, item 4): a misclick on an event hours away, or
    /// one long over, pins nothing; the pin holds only for an event that
    /// overlaps the recording or starts within 15 minutes of its start.
    @Test func aPinHoldsOnlyNearTheRecording() {
        let running = c("Vendor call", start: -300, end: 1800, others: 1)
        let later = c("Evening review", start: 3 * 3600, end: 4 * 3600, others: 3, id: "evt-later")
        #expect(CalendarEventMatcher.best([running, later], at: t, serviceId: nil, pinned: later.key) == running)
        let ended = c("Morning sync", start: -7200, end: -3600, others: 3, id: "evt-ended")
        #expect(CalendarEventMatcher.best([ended, running], at: t, serviceId: nil, pinned: ended.key) == running)
        // Fifteen minutes early holds; sixteen does not.
        let soon = c("Planning", start: 900, end: 2700, others: 2, id: "evt-soon")
        #expect(CalendarEventMatcher.best([running, soon], at: t, serviceId: nil, pinned: soon.key) == soon)
        let notSoon = c("Planning", start: 960, end: 2700, others: 2, id: "evt-soon")
        #expect(CalendarEventMatcher.best([running, notSoon], at: t, serviceId: nil, pinned: notSoon.key) == running)
        // A recording that runs into the event overlaps it: the pin holds.
        #expect(CalendarEventMatcher.best([running, later], at: t, serviceId: nil, pinned: later.key,
                                          recordingEnd: t.addingTimeInterval(3.5 * 3600)) == later)
        // How far the app fetches for a pin: only as far as one could hold.
        #expect(CalendarEventMatcher.fetchEnd(at: t, pinned: soon.key, recordingEnd: nil) == t.addingTimeInterval(960))
        #expect(CalendarEventMatcher.fetchEnd(at: t, pinned: later.key, recordingEnd: nil) == t.addingTimeInterval(300))
        #expect(CalendarEventMatcher.fetchEnd(at: t, pinned: nil, recordingEnd: nil) == t.addingTimeInterval(300))
    }

    /// Item 14: an event on a calendar shared with the user, which they are
    /// not invited to, loses to one of their own wherever it sits.
    @Test func theUsersOwnEventBeatsOneOnASharedCalendar() {
        var colleagues = c("Colleague's 1:1", start: -60, end: 1800, others: 1, link: "https://zoom.us/j/1")
        colleagues.belongsToUser = false
        let own = c("Focus", start: -600, end: 3000)
        #expect(CalendarEventMatcher.best([colleagues, own], at: t, serviceId: "zoom") == own)
        #expect(CalendarEventMatcher.best([colleagues], at: t, serviceId: "zoom") == colleagues)
        // A pin on a shared event still holds (the user chose it), but its facts are stripped (CalendarEventFacts).
    }

    @Test func theKeyIsTheIdAndTheStart() {
        let event = c("Weekly sync", start: 600, end: 2400, id: "evt-weekly")
        #expect(event.key == CalendarEventKey(id: "evt-weekly", start: t.addingTimeInterval(600)))
        #expect(c("No id", start: 0, end: 60).key == nil)
        #expect(c("Blank id", start: 0, end: 60, id: "  ").key == nil)
    }
}

/// "Up next" in the popover (design §1): today's next events, at most three,
/// the ones with other people or a call link first.
@Suite struct UpcomingEventsTests {
    let now = Date(timeIntervalSince1970: 1_758_708_000)
    var endOfDay: Date { now.addingTimeInterval(8 * 3600) }
    func c(_ title: String, start: TimeInterval, end: TimeInterval, others: Int = 0, link: String = "",
           allDay: Bool = false, cancelled: Bool = false, declined: Bool = false) -> CalendarCandidate {
        CalendarCandidate(title: title, start: now.addingTimeInterval(start), end: now.addingTimeInterval(end), isAllDay: allDay,
                          isCancelled: cancelled, declinedByUser: declined, otherAttendeeCount: others, linkText: link)
    }

    @Test func runningAndLaterTodayOnlyMeetingsFirstAtMostThree() {
        let ended = c("Ended", start: -7200, end: -60, others: 3)
        let running = c("Running", start: -600, end: 1200, others: 2)
        let focus = c("Focus", start: 300, end: 3600)
        let call = c("Vendor call", start: 1800, end: 3600, link: "Join: https://meet.google.com/abc-defg-hij")
        let sync = c("Sync", start: 3600, end: 5400, others: 4)
        let review = c("Review", start: 7200, end: 9000, others: 1)
        let tomorrow = c("Tomorrow", start: 9 * 3600, end: 10 * 3600, others: 2)
        let picked = UpcomingEvents.pick([tomorrow, review, sync, call, focus, running, ended], now: now, until: endOfDay)
        #expect(picked.map(\.title) == ["Running", "Vendor call", "Sync"])
    }

    @Test func soloBlocksFillTheListWhenThereAreFewMeetings() {
        let focus = c("Focus", start: 300, end: 3600)
        let lunch = c("Lunch", start: 7200, end: 9000)
        let sync = c("Sync", start: 3600, end: 5400, others: 4)
        #expect(UpcomingEvents.pick([lunch, focus, sync], now: now, until: endOfDay).map(\.title) == ["Sync", "Focus", "Lunch"])
    }

    @Test func allDayCancelledDeclinedAndOverlongAreOut() {
        let events = [
            c("Holiday", start: -36_000, end: 50_000, others: 2, allDay: true),
            c("Gone", start: 600, end: 1800, others: 2, cancelled: true),
            c("No", start: 600, end: 1800, others: 2, declined: true),
            c("Conference", start: -3600, end: 86_400, others: 20),
        ]
        #expect(UpcomingEvents.pick(events, now: now, until: endOfDay).isEmpty)
    }

    /// Item 13: one invite on two accounts (the same id and start) is one row;
    /// the copy on the user's own calendar is the one kept. Item 14: an event
    /// only on a calendar shared with the user is no row.
    @Test func theSameInviteOnTwoAccountsIsOneRow() {
        func event(_ id: String, start: TimeInterval, users: Bool = true) -> CalendarCandidate {
            var candidate = CalendarCandidate(title: "Sync", start: now.addingTimeInterval(start), end: now.addingTimeInterval(start + 1800),
                                              isAllDay: false, isCancelled: false, declinedByUser: false, otherAttendeeCount: 3,
                                              linkText: "", eventId: id)
            candidate.belongsToUser = users
            return candidate
        }
        let shared = event("evt-1", start: 600, users: false)
        let own = event("evt-1", start: 600)
        let picked = UpcomingEvents.pick([shared, own, event("evt-2", start: 1200)], now: now, until: endOfDay)
        #expect(picked.count == 2)
        #expect(picked.first?.belongsToUser == true)
        #expect(UpcomingEvents.pick([event("evt-3", start: 600, users: false)], now: now, until: endOfDay).isEmpty)
    }

    @Test func callLinksAreRecognisedInTheEventText() {
        #expect(MeetingServiceMatcher.hasCallLink("https://zoom.us/j/123456"))
        #expect(MeetingServiceMatcher.hasCallLink("Teams: https://teams.microsoft.com/l/meetup-join/x"))
        #expect(MeetingServiceMatcher.hasCallLink("meet.google.com/abc-defg-hij"))
        #expect(!MeetingServiceMatcher.hasCallLink("Room 4, second floor"))
        #expect(!MeetingServiceMatcher.hasCallLink(""))
    }
}
