import Foundation
import Testing
@testable import KleothCore

@Suite struct MeetingListTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    private static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 15))!

    private static func meeting(_ id: String, daysAgo: Int? = 0, title: String = "Harbour call", tasks: Int = 0, series: String? = nil,
                                transcribed: Bool = true, working: Bool = false, day: String = "", isRead: Bool = true) -> ListedMeeting {
        ListedMeeting(
            id: id, folder: "meeting-\(id)", title: title, started: daysAgo.map { calendar.date(byAdding: .day, value: -$0, to: now)! }, day: day,
            isTranscribed: transcribed, isWorking: working,
            facts: isRead ? MeetingListFact(people: [], firstSentence: nil, openTasksForYou: tasks, seriesKey: series) : nil)
    }

    private func days(_ meetings: [ListedMeeting]) -> [MeetingList.Day] {
        MeetingList.days(meetings, now: Self.now, calendar: Self.calendar, locale: Locale(identifier: "en_GB"))
    }

    @Test func dayGroups() {
        let groups = days([
            Self.meeting("a"), Self.meeting("b"), Self.meeting("c", daysAgo: 1), Self.meeting("d", daysAgo: 4), Self.meeting("e", daysAgo: 400),
            Self.meeting("f", daysAgo: nil, day: "2026-12-18"), Self.meeting("g", daysAgo: nil, day: "some time"),
        ])
        #expect(groups.map(\.title) == ["Today", "Yesterday", "Friday 18 December", "Monday, 17 November 2025", "some time"])
        // The one without a start joins its day.
        #expect(groups.map { $0.meetings.map(\.id) } == [["a", "b"], ["c"], ["d", "f"], ["e"], ["g"]])
        #expect(Set(groups.map(\.id)).count == groups.count)
    }

    @Test func sameWeekdayAYearApart() {
        #expect(days([Self.meeting("a", daysAgo: 10), Self.meeting("b", daysAgo: 375)]).count == 2)
    }

    @Test func sections() {
        let all = [
            Self.meeting("a", transcribed: false), Self.meeting("b", series: "s"), Self.meeting("c", transcribed: false, working: true),
            Self.meeting("d", series: "other"),
        ]
        func shown(_ section: WindowSection) -> [String] {
            MeetingList.shown(all, in: section, onlyForYou: false, now: Self.now, calendar: Self.calendar).map(\.id)
        }
        #expect(shown(.meetings) == ["a", "b", "c", "d"])
        #expect(shown(.notTranscribed) == ["a", "c"])
        #expect(shown(.repeating("s")) == ["b"])
        #expect(shown(.dictations).isEmpty && shown(.screenRecordings).isEmpty)
        #expect(MeetingList.toTranscribe(all) == ["a"])
    }

    @Test func onlyForYou() {
        let all = [
            Self.meeting("a", tasks: 1), Self.meeting("b", daysAgo: 30, tasks: 2), Self.meeting("c", daysAgo: 31, tasks: 1),
            Self.meeting("d", daysAgo: 1), Self.meeting("e", daysAgo: 1, tasks: 3, isRead: false),
            Self.meeting("f", daysAgo: nil, tasks: 1, day: "2026-12-20"), Self.meeting("g", daysAgo: nil, tasks: 1, day: "some time"),
        ]
        let shown = MeetingList.shown(all, in: .meetings, onlyForYou: true, now: Self.now, calendar: Self.calendar)
        #expect(shown.map(\.id) == ["a", "b", "f"])
    }

    @Test func search() {
        let all = [Self.meeting("a", title: "Fog Signal"), Self.meeting("b", day: "2026-12-22"), Self.meeting("c")]
        #expect(MeetingList.matching(all, "fog", found: []).map(\.id) == ["a"])
        #expect(MeetingList.matching(all, "2026-12", found: []).map(\.id) == ["b"])
        #expect(MeetingList.matching(all, "fog", found: ["meeting-c"]).map(\.id) == ["a", "c"])
        #expect(MeetingList.matching(all, "", found: []).count == 3)
        #expect(MeetingList.matching(all, "  ", found: []).count == 3)
    }

    @Test func repeatingGroups() {
        var all = [Self.meeting("new", daysAgo: 0, title: "Harbour weekly, new time", series: "s7")]
        for series in 1...7 {
            for week in 0..<(series == 7 ? 2 : 3) {
                all.append(Self.meeting("\(series)-\(week)", daysAgo: 20 - series * 2 + week * 30, title: "Series \(series)", series: "s\(series)"))
            }
        }
        all += [Self.meeting("t1", series: "two"), Self.meeting("t2", series: "two"), Self.meeting("n")]
        all.sort { $0.started! > $1.started! }
        let groups = MeetingList.repeating(all)
        #expect(groups.map(\.id) == ["s7", "s6", "s5", "s4", "s3"])
        #expect(groups[0].title == "Harbour weekly, new time" && groups[0].count == 3)
        #expect(MeetingList.repeating([]).isEmpty)
        #expect(MeetingList.repeating(all, open: "s1").map(\.id) == ["s7", "s6", "s5", "s4", "s3", "s1"], "the open one stays")
        #expect(MeetingList.repeating(all, open: "s5").map(\.id) == ["s7", "s6", "s5", "s4", "s3"])
        #expect(MeetingList.repeating(all, open: "two").map(\.id) == ["s7", "s6", "s5", "s4", "s3"], "under three it doesn't repeat")
    }

    @Test(arguments: [
        ([], "13:30 · 42 min"), (["Wren"], "13:30 · 42 min · Wren"), (["Wren", "Ines"], "13:30 · 42 min · Wren, Ines"),
        (["Wren", "Ines", "Pell", "Ida"], "13:30 · 42 min · Wren, Ines +2"),
    ] as [([String], String)])
    func rowLine(people: [String], text: String) {
        #expect(MeetingRowText.line(time: "13:30", seconds: 2_530, people: people) == text)
    }

    @Test func rowLineWithLittleKnown() {
        #expect(MeetingRowText.line(time: nil, seconds: nil, people: ["Wren"]) == "Wren")
        #expect(MeetingRowText.line(time: nil, seconds: 0, people: []) == "")
        #expect(MeetingRowText.line(time: "13:30", seconds: .nan, people: []) == "13:30")
    }

    @Test(arguments: [(0.4, "1 s"), (35, "35 s"), (59.6, "1 min"), (95, "2 min"), (2_530, "42 min"), (3_580, "1 h 00 min"), (3_840, "1 h 04 min")] as [(Double, String)])
    func shortLength(seconds: Double, text: String) { #expect(LengthText.short(seconds) == text) }

    @Test func spokenRow() {
        #expect(MeetingRowText.spoken(.init(title: "Harbour call", state: "No summary", day: "Today", time: "13:30", seconds: 2_530,
                                            people: ["Wren", "Ines", "Pell"], tasks: 2, failedActions: ["Webhook"], found: "Task: fog signal"))
            == "Harbour call, No summary, Today, 13:30, 42 minutes, Wren, Ines and 1 other, 2 tasks for you, Failed after the meeting: Webhook, Found in Task: fog signal")
        #expect(MeetingRowText.spoken(.init(title: "Harbour call", state: nil, day: "Today", time: nil, seconds: nil, people: ["Wren"], tasks: 1))
            == "Harbour call, Today, Wren, 1 task for you")
    }

    @Test func spokenLength() {
        #expect(LengthText.spoken(35) == "35 seconds" && LengthText.spoken(61) == "1 minute" && LengthText.spoken(3_840) == "1 hour 4 minutes")
        #expect(LengthText.spoken(3_600) == "1 hour" && LengthText.spoken(1) == "1 second")
    }
}
