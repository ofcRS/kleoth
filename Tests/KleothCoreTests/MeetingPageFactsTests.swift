import Foundation
import Testing
@testable import KleothCore

@Suite struct MeetingPageFactsTests {
    @Test func theLineHasTheListsLength() {
        #expect(MeetingPageFacts.line(day: "Yesterday", time: "15:00", seconds: 2_530, people: "Odile and you") == "Yesterday, 15:00 · 42 min · Odile and you")
        #expect(MeetingPageFacts.line(day: "Yesterday", time: nil, seconds: 3_840, people: nil) == "Yesterday · 1 h 04 min")
        #expect(MeetingPageFacts.line(day: nil, time: nil, seconds: 0, people: nil).isEmpty)
    }

    private let me: Set<String> = AfterMeetingReminders.userNames(speakerNames: [:], userName: "Wren")

    private func people(_ participants: [String], _ speakers: [String: String] = [:], attendees: [MeetingAttendee]? = nil) -> String? {
        var meta = MeetingMetadata(title: "Harbour call", date: "2026-12-22", participants: participants)
        if let attendees { meta.context = MeetingContext(calendarAttendees: attendees) }
        return MeetingPageFacts.people(meta, speakerNames: speakers, userNames: me)
    }

    @Test func peopleAndYou() {
        #expect(people(["Odile", "Bram"], ["speaker_0": "Wren", "speaker_1": "Them"]) == "Odile, Bram and you")
        #expect(people(["Odile", "Bram"]) == "Odile and Bram")
        #expect(people(["Odile", "wren"]) == "Odile and you")
        #expect(people(["Odile"], ["speaker_0": "You"]) == "Odile and you")
        #expect(MeetingPageFacts.people(nil, speakerNames: ["speaker_0": "You", "speaker_1": "Ines"], userNames: me) == "Ines and you")
    }

    @Test func nobodyToName() {
        #expect(people([], ["speaker_0": "You", "speaker_1": "Them"]) == nil)
        #expect(people([], ["speaker_0": "Wren", "speaker_2": "speaker_2", "speaker_3": "Speaker 4", "speaker_4": " "]) == nil)
        #expect(MeetingPageFacts.people(nil, speakerNames: [:], userNames: me) == nil)
    }

    @Test func peopleAfterFourAreCounted() {
        let names = ["Odile", "Bram", "Tamsin", "Ines", "Tomas", "Greta", "Pell"]
        #expect(people(names) == "Odile, Bram, Tamsin, Ines and 3 others")
        #expect(people(Array(names.prefix(4))) == "Odile, Bram, Tamsin and Ines")
        #expect(people(Array(names.prefix(5))) == "Odile, Bram, Tamsin, Ines and 1 other")
        // You are one of the others then.
        #expect(people(Array(names.prefix(4)), ["speaker_0": "You"]) == "Odile, Bram, Tamsin, Ines and you")
        #expect(people(Array(names.prefix(6)), ["speaker_0": "You"]) == "Odile, Bram, Tamsin, Ines and 3 others")
    }

    @Test func aNameInBothListsOnce() {
        #expect(people(["Ines"], ["speaker_1": "ines "]) == "Ines")
        #expect(people(["ines.berg@example.com"], ["speaker_1": "Tomas"]) == "ines.berg and Tomas")
        #expect(people(["ines@example.com"], ["speaker_1": "Ines"]) == "ines")
    }

    /// The event knows who the user is, also under a name Settings doesn't know.
    @Test func theEventSaysWhichOneIsYou() {
        let user = MeetingAttendee(name: "W. Alder", email: "w.alder@example.com", isUser: true)
        let odile = MeetingAttendee(name: "Odile", email: "odile@example.com")
        #expect(people(["W. Alder", "Odile"], attendees: [user, odile]) == "Odile and you")
        #expect(people(["w.alder@example.com", "Odile"], attendees: [user, odile]) == "Odile and you")
        // A guest with the user's name and another address.
        let guest = MeetingAttendee(name: "Wren", email: "wren@lighthouse.example")
        #expect(people(["Wren"], ["speaker_0": "Wren"], attendees: [user, guest]) == "Wren and you")
        let namesake = MeetingAttendee(name: "Wren", email: "me@example.com", isUser: true)
        #expect(people(["Wren", "Odile"], ["speaker_0": "Wren"], attendees: [namesake, guest, odile]) == "Wren, Odile and you")
        #expect(people(["wren@lighthouse.example"], ["speaker_0": "Wren"], attendees: [namesake, guest]) == "wren and you")
    }

    @Test func owner() {
        for name in ["wren", "You", "me", " Wren "] { #expect(MeetingPageFacts.owner(name, userNames: me) == .you, "\(name)") }
        for name in ["unassigned", "", " "] { #expect(MeetingPageFacts.owner(name, userNames: me) == .nobody, "\(name)") }
        #expect(MeetingPageFacts.owner("Tomas ", userNames: me) == .named("Tomas"))
        #expect(MeetingPageFacts.owner("speaker_2", userNames: me) == .named("Speaker 3"))
        #expect(MeetingPageFacts.owner("ines@example.com", userNames: me) == .named("ines"))
    }

    @Test func due() {
        for text in [nil, "", " ", "null", "NULL"] { #expect(MeetingPageFacts.due(text) == nil) }
        #expect(MeetingPageFacts.due(" before shipping ") == "before shipping")
        #expect(MeetingPageFacts.due("2026-12-24") == "2026-12-24")
    }

    /// The page shows a plain ISO date short, on its own day wherever the Mac is; anything else as written.
    @Test func shownDue() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-31T23:30:00Z"))
        func shown(_ due: String?, _ zone: String = "UTC", _ locale: String = "en_GB") -> String? {
            MeetingPageFacts.shownDue(due, now: now, locale: Locale(identifier: locale), timeZone: TimeZone(identifier: zone)!)
        }
        for zone in ["UTC", "Pacific/Honolulu"] {
            #expect(shown("2026-12-28", zone) == "28 Dec")
            #expect(shown(" 2026-01-01 ", zone) == "1 Jan")
            #expect(shown("2027-01-04", zone) == "4 Jan 2027")
        }
        // There it is 2027 already.
        #expect(shown("2026-12-28", "Pacific/Kiritimati") == "28 Dec 2026")
        #expect(shown("2027-01-04", "Pacific/Kiritimati") == "4 Jan")
        #expect(shown("2026-12-28", "UTC", "en_US") == "Dec 28")
        #expect(shown("2026-12-28", "UTC", "ru_RU")?.hasPrefix("28 дек") == true)
        for text in ["Friday", "до пятницы", "2026-02-30", "2026-13-01", "2026-12-28T10:00", "by 2026-12-28", "28.12.2026", "2026-1-4"] {
            #expect(shown(text) == text)
        }
        for text in [nil, "", " ", "null"] { #expect(shown(text) == nil) }
    }

    /// What leaves the page keeps the date the summary wrote.
    @Test func copiedTasksKeepTheDate() {
        let item = ActionItem(owner: "Tomas", task: "Check the crane", due: "2026-12-28")
        #expect(MeetingCopyText.tasks([item], userNames: [], isDone: { _ in false }).contains("2026-12-28"))
    }

    @Test func overview() {
        let two = MeetingPageFacts.overview("The lamp is late.\nIt comes Friday.\n \n\nInes calls.\n\nTomas checks.\n")
        #expect(two?.first == "The lamp is late.\nIt comes Friday." && two?.rest == "Ines calls.\n\nTomas checks.")
        let one = MeetingPageFacts.overview("\n\nThe lamp is late.\n")
        #expect(one?.first == "The lamp is late." && one?.rest == nil)
        #expect(MeetingPageFacts.overview("One.\r\n\r\nTwo.")?.rest == "Two.")
        #expect(MeetingPageFacts.overview(nil) == nil && MeetingPageFacts.overview(" \n ") == nil)
    }

    @Test func language() {
        for code in ["ru", "rus", "ru-RU"] { #expect(MeetingPageFacts.language(code) == "Russian") }
        for code in ["en", "eng"] { #expect(MeetingPageFacts.language(code) == "English") }
        for code in [nil, "", "xx-invented"] { #expect(MeetingPageFacts.language(code) == nil) }
    }

    @Test func tasksWithText() {
        let items = [ActionItem(owner: "Wren", task: "Send the draft"), ActionItem(owner: "Ines", task: " \n"), ActionItem(owner: "", task: "Order the lamp glass")]
        let tasks = MeetingPageFacts.tasks(items)
        #expect(tasks.map(\.task) == ["Send the draft", "Order the lamp glass"])
        #expect(MeetingPageFacts.open(tasks, ticks: .done([AfterMeetingReminders.itemKey(items[0])])) == 1)
        #expect(MeetingPageFacts.open(tasks, ticks: .done([])) == 2)
        #expect(MeetingPageFacts.open(tasks, ticks: .unreadable) == nil)
    }

    @Test func whatEachPersonSaid() {
        let said = MeetingPageFacts.said([
            SpeakerHighlight(speaker: "Ines", highlights: [" The glass comes on Friday. ", "", "  "]),
            SpeakerHighlight(speaker: "Tomas", highlights: [" "]), SpeakerHighlight(speaker: "Bram", highlights: []),
        ])
        #expect(said.map(\.speaker) == ["Ines"] && said.map(\.highlights) == [["The glass comes on Friday."]])
    }
}
