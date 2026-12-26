import Foundation
import Testing
@testable import KleothCore

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()
private let british = Locale(identifier: "en_GB")
/// 24 December 2026, 15:04:00.
private let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 15, minute: 4))!

@Suite struct MenuNoticeTests {
    private let four = Date(timeIntervalSince1970: 1_000), five = Date(timeIntervalSince1970: 4_600)

    private var everything: MenuNotice.Facts {
        var facts = MenuNotice.Facts()
        facts.settingsUnreadable = true
        facts.settingNotSaved = true
        facts.meetingElsewhere = true
        facts.needsAccessibility = true
        facts.pillHiddenUntil = four
        facts.suggestsCalendar = true
        facts.availableUpdate = "0.17.0"
        return facts
    }

    @Test func nothing() { #expect(MenuNotice.first(.init()) == nil) }

    @Test func oneAfterTheOther() {
        var facts = everything, seen: [MenuNotice] = []
        func next() -> MenuNotice? { MenuNotice.first(facts).map { seen.append($0); return $0 } }
        #expect(next() == .settingsUnreadable(canAsk: true)); facts.settingsUnreadable = false
        #expect(next() == .settingNotSaved); facts.settingNotSaved = false
        #expect(next() == .meetingElsewhere); facts.meetingElsewhere = false
        #expect(next() == .accessibility); facts.needsAccessibility = false
        #expect(next() == .pillHidden(until: four)); facts.pillHiddenUntil = nil
        #expect(next() == .calendar); facts.suggestsCalendar = false
        #expect(next() == .update(version: "0.17.0", waits: false)); facts.availableUpdate = nil
        #expect(next() == nil)
        #expect(seen.count == MenuNotice.allCases.count)
    }

    @Test func whatHasACross() {
        #expect(MenuNotice.allCases.map(\.canBeClosed) == [false, false, false, true, true, false, true])
        #expect(MenuNotice.settingsUnreadable(canAsk: false).canBeClosed)
        // Closing one that has no cross does nothing.
        #expect(MenuNotice.first(everything, closed: [.settingsUnreadable(canAsk: true)]) == .settingsUnreadable(canAsk: true))
    }

    @Test func brokenSettingsLetTheNextOneShow() {
        var facts = MenuNotice.Facts()
        facts.settingsUnreadable = true
        facts.canAskForSettings = false
        facts.availableUpdate = "0.17.0"
        #expect(MenuNotice.first(facts) == .settingsUnreadable(canAsk: false))
        #expect(MenuNotice.first(facts, closed: [.settingsUnreadable(canAsk: false)]) == .update(version: "0.17.0", waits: false))
    }

    @Test func theCrossBelongsToWhatItClosed() {
        var facts = MenuNotice.Facts()
        facts.pillHiddenUntil = four
        #expect(MenuNotice.first(facts, closed: [.pillHidden(until: four)]) == nil)
        facts.pillHiddenUntil = five
        #expect(MenuNotice.first(facts, closed: [.pillHidden(until: four)]) == .pillHidden(until: five))
        facts.pillHiddenUntil = nil

        let closed: Set<MenuNotice> = [.update(version: "0.17.0", waits: false)]
        facts.availableUpdate = "0.17.0"
        #expect(MenuNotice.first(facts, closed: closed) == nil)
        facts.availableUpdate = "0.17.1"
        #expect(MenuNotice.first(facts, closed: closed) == .update(version: "0.17.1", waits: false))
        facts.availableUpdate = nil
        facts.waitingUpdate = "0.17.0"
        #expect(MenuNotice.first(facts, closed: closed) == .update(version: "0.17.0", waits: true))
    }

    @Test func whileRecordingOnlyTheUpdateThatWaits() {
        var facts = everything
        facts.isRecording = true
        #expect(MenuNotice.first(facts) == nil)
        facts.waitingUpdate = "0.17.0"
        #expect(MenuNotice.first(facts) == .update(version: "0.17.0", waits: true))
        #expect(MenuNotice.first(facts, closed: [.update(version: "0.17.0", waits: true)]) == nil)
    }
}

@Suite struct MenuLatestTests {
    private func shown(_ count: Int, failed: Set<Int> = []) -> [Int] { MenuLatest.meetings(Array(0..<count)) { failed.contains($0) } }

    @Test func threeMeetings() {
        #expect(shown(0) == [])
        #expect(shown(2) == [0, 1])
        #expect(shown(3) == [0, 1, 2])
        #expect(shown(5) == [0, 1, 2])
    }

    @Test func anOlderFailureTakesTheThirdPlace() {
        #expect(shown(9, failed: [5, 7]) == [0, 1, 5])
        #expect(shown(9, failed: [1, 7]) == [0, 1, 2])
        #expect(shown(3, failed: [2]) == [0, 1, 2])
    }

    @Test func theScreenRecording() {
        let third = now.addingTimeInterval(-7_200), starts: [Date?] = [now, now, third, nil]
        #expect(MenuLatest.showsRecording(third.addingTimeInterval(1), meetings: starts))
        #expect(!MenuLatest.showsRecording(third, meetings: starts))
        #expect(!MenuLatest.showsRecording(third.addingTimeInterval(-1), meetings: starts))
        #expect(MenuLatest.showsRecording(.distantPast, meetings: [now, now]))
    }

    private func dictation(_ text: String, error: String? = nil, isRecording: Bool = false) -> MenuLatest.Dictation {
        let entry = DictationLogEntry(timestamp: "2026-12-24T14:12:00Z", rawText: text, polishedText: text,
                                      audioFileName: error == nil ? nil : "a.m4a", transcriptionError: error)
        return MenuLatest.dictation(entry, isRecording: isRecording, now: now, calendar: calendar, locale: british)
    }

    @Test func theDictation() {
        #expect(dictation("Move the\nreview") == .init(title: "Move the review", line: "Dictated today, 14:12", canCopy: true))
        #expect(dictation("", error: "No answer.") == .init(title: "Dictation not transcribed", line: "Dictated today, 14:12", canCopy: false))
        #expect(!dictation("").canCopy)
    }

    @Test func noWordsWhileSomethingRecords() {
        #expect(dictation("Move the review", isRecording: true) == .init(title: "Dictated today, 14:12", line: nil, canCopy: true))
    }
}

@Suite struct MenuNextTests {
    private func next(_ ends: [TimeInterval], showsAll: Bool = false) -> MenuNext<TimeInterval> {
        MenuNext(ends, showsAll: showsAll, now: now) { now.addingTimeInterval($0) }
    }

    @Test func oneAndTheRest() {
        #expect(next([]).shown == [] && next([]).hidden == 0)
        #expect(next([60]).shown == [60] && next([60]).hidden == 0 && !next([60], showsAll: true).canShowLess)
        #expect(next([60, 120, 180]).shown == [60] && next([60, 120, 180]).hidden == 2)
        let all = next([60, 120, 180], showsAll: true)
        #expect(all.shown == [60, 120, 180] && all.hidden == 0 && all.canShowLess)
    }

    /// At most three are listed, and every one of today is counted.
    @Test func aFullDay() {
        let day: [TimeInterval] = [60, 120, 180, 240, 300, 360], all = next(day, showsAll: true)
        #expect(next(day).hidden == 5 && !next(day).canShowLess)
        #expect(all.shown == [60, 120, 180] && all.hidden == 3 && all.canShowLess)
    }

    @Test func oneThatHasEndedGoes() {
        #expect(next([0, 120]).shown == [120] && next([0, 120]).hidden == 0)
    }

    private func when(_ seconds: TimeInterval) -> String {
        MenuText.when(start: now.addingTimeInterval(seconds), now: now, calendar: calendar, locale: british)
    }

    @Test func whenItIs() {
        #expect(when(26 * 60) == "15:30, in 26 minutes")
        #expect(when(60) == "15:05, in 1 minute")
        #expect(when(61) == "15:05, in 2 minutes")
        #expect(when(5) == "15:04, in 1 minute")
        #expect(when(0) == "Now, since 15:04")
        #expect(when(-600) == "Now, since 14:54")
        #expect(when(59 * 60) == "16:03, in 59 minutes")
        #expect(when(59 * 60 + 1) == "16:03")
        #expect(when(3_600) == "16:04")
    }
}

@Suite struct MenuBarIconTests {
    @Test func aRecordingSaysNothingElse() {
        for isWorking in [false, true] {
            for hasFailed in [false, true] {
                let icon = MenuBarIcon(isRecording: true, isWorking: isWorking, hasFailed: hasFailed)
                #expect(icon == MenuBarIcon(isRecording: true, isWorking: false, hasFailed: false))
                #expect(MenuText.icon(icon) == "Kleoth, recording")
            }
        }
    }

    @Test func words() {
        func words(_ isWorking: Bool, _ hasFailed: Bool) -> String { MenuText.icon(.init(isRecording: false, isWorking: isWorking, hasFailed: hasFailed)) }
        #expect(words(false, false) == "Kleoth")
        #expect(words(true, false) == "Kleoth, working")
        #expect(words(false, true) == "Kleoth, something failed")
        #expect(words(true, true) == "Kleoth, working, something failed")
    }

    private func counts(_ failure: MeetingFailure?, transcript: Bool = true, summary: Bool = true, message: String? = nil, work: MeetingWork? = nil,
                        hides: Bool = false, noMicrophone: Bool = false) -> Bool {
        var status = MeetingStatus()
        status.failure = failure
        status.microphoneMissing = noMicrophone
        return MenuBarIcon.counts(MeetingCondition(.init(work: work, hasTranscript: transcript, hasSummary: summary, status: status, message: message,
                                                         hidesFailure: hides)))
    }

    @Test func theDotCountsNotesNotStates() {
        let cloud = MeetingFailure(step: .transcription, message: "No answer.", engine: .cloud, at: now)
        // The meeting has its first transcript and summary: it is ready.
        #expect(counts(cloud))
        #expect(counts(cloud, transcript: false, summary: false))
        #expect(!counts(cloud, hides: true))
        var dismissed = cloud
        dismissed.dismissedAt = now
        #expect(!counts(dismissed))
        #expect(!counts(cloud, work: .transcribing))
        #expect(counts(MeetingFailure(step: .summary, message: "Not sent.", at: now, notSent: true), summary: false))
        #expect(!counts(nil, transcript: false, summary: false))
        #expect(!counts(nil, noMicrophone: true))
    }
}

@Suite struct EarlierAppTests {
    @Test func waitsForTheAppThatWasInFront() {
        #expect(EarlierApp.isReady(menuIsOpen: false, kleothIsInFront: false, waited: 0))
        #expect(!EarlierApp.isReady(menuIsOpen: true, kleothIsInFront: false, waited: 0.48))
        #expect(!EarlierApp.isReady(menuIsOpen: false, kleothIsInFront: true, waited: 0.48))
        #expect(EarlierApp.isReady(menuIsOpen: true, kleothIsInFront: true, waited: 0.5))
    }
}

@Suite struct AfterStopTests {
    /// Record Meeting comes to where Stop was.
    @Test func theSecondClickOnStopStartsNothing() {
        #expect(AfterStop.startCounts(sinceStop: nil))
        #expect(!AfterStop.startCounts(sinceStop: 0) && !AfterStop.startCounts(sinceStop: 0.99))
        #expect(AfterStop.startCounts(sinceStop: 1) && AfterStop.startCounts(sinceStop: 600))
    }
}

@Suite struct MenuTextTests {
    private func at(_ day: Int, _ hour: Int, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: 12, day: day, hour: hour, minute: 12))!
    }

    @Test func days() {
        func day(_ date: Date) -> String { MenuText.day(date, now: now, calendar: calendar, locale: british) }
        #expect(day(at(24, 14)) == "Today, 14:12")
        #expect(day(at(23, 23)) == "Yesterday, 23:12")
        #expect(day(at(22, 9)) == "22 December, 09:12")
        #expect(day(at(22, 9, year: 2025)) == "22 December 2025, 09:12")
    }

    @Test func dictated() {
        func dictated(_ date: Date) -> String { MenuText.dictated(date, now: now, calendar: calendar, locale: british) }
        #expect(dictated(at(24, 14)) == "Dictated today, 14:12")
        #expect(dictated(at(23, 14)) == "Dictated yesterday, 14:12")
        #expect(dictated(at(22, 14)) == "Dictated 22 December, 14:12")
    }

    @Test func numbers() {
        #expect(MenuText.tasksForYou(1) == "1 task for you")
        #expect(MenuText.tasksForYou(2) == "2 tasks for you")
        #expect(MenuText.more(2) == "2 more today")
        #expect(MenuText.screenRecording(134) == "Screen recording, 2:14")
        #expect(MenuText.screenRecording(nil) == "Screen recording")
        #expect(MenuText.updateWaits("0.17.0", for: "the meeting recording") == "Kleoth 0.17.0 installs after the meeting recording, then reopens.")
        #expect(MenuText.pillHidden(until: now, calendar: calendar, locale: british) == "The pill is hidden until 15:04.")
    }
}
