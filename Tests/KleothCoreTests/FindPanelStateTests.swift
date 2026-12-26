import Foundation
import Testing
@testable import KleothCore

@Suite struct FindPanelStateTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    private static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 15))!

    private static func meeting(_ number: Int, _ title: String, people: [String] = []) -> ListedMeeting {
        ListedMeeting(id: "id\(number)", folder: "meeting-\(number)", title: title, started: calendar.date(byAdding: .day, value: -number, to: now)!,
                      day: "2026-12-\(22 - number)", isTranscribed: true, isWorking: false, facts: MeetingListFact(people: people))
    }
    private static let meetings = [
        meeting(0, "Harbour call", people: ["Ines"]), meeting(1, "Weekly"), meeting(2, "Harbour budget"), meeting(3, "Launch"), meeting(4, "Yard"),
        meeting(5, "Lamps"), meeting(6, "Harbour lights"),
    ]
    private static func dictation(_ number: Int, _ text: String, app: String? = "Notes") -> DictationLogEntry {
        DictationLogEntry(id: "d\(number)", timestamp: "2026-12-\(22 - number)T10:52:00Z", appName: app, rawText: text, polishedText: text)
    }
    private static func recording(_ number: Int, _ title: String, _ words: String = "") -> ScreenRecordingItem {
        ScreenRecordingItem(url: URL(fileURLWithPath: "/r/\(number).mp4"), recordedAt: now, sizeBytes: 1, record: ScreenRecordingRecord(
            title: title, words: words.split(separator: " ").map { RecordingWord(text: String($0), start: 0, end: 1) }))
    }
    private static let facts = FindPanelState.Facts(
        meetings: meetings,
        dictations: [dictation(0, "about the harbour"), dictation(1, "the yard"), dictation(2, "Harbour again"), dictation(3, "a harbour")],
        recordings: [recording(0, "Demo", "how the harbour looks"), recording(1, "Harbour map")])

    private func panel(_ facts: FindPanelState.Facts = facts) -> FindPanelState {
        var panel = FindPanelState(calendar: Self.calendar, locale: Locale(identifier: "en_GB"))
        panel.update(facts, now: Self.now)
        return panel
    }

    private static func hit(_ kind: SearchRowKind, _ words: String, _ word: String, speaker: String? = nil, start: Double? = nil) -> MeetingSearchHit {
        let at = words.distance(from: words.startIndex, to: words.range(of: word)!.lowerBound)
        return MeetingSearchHit(kind: kind, speaker: speaker, start: start, snippet: words, matches: [at..<(at + word.count)])
    }
    private static func answer(titles: [(Int, String)] = [], said: [(Int, [MeetingSearchHit])] = [], written: [(Int, MeetingSearchHit)] = [],
                               everywhere: [Int] = []) -> MeetingSearchGroups {
        func response(_ results: [(Int, [MeetingSearchHit])]) -> MeetingSearchResponse {
            MeetingSearchResponse(terms: [], results: results.map { number, hits in
                MeetingSearchResult(id: "meeting-\(number)", directory: URL(fileURLWithPath: "/m"), title: "", date: "", startedAt: nil, people: [],
                                    score: 1, matchedTerms: [], hits: hits, totalHits: hits.count)
            }, matchingMeetings: results.count, searchedMeetings: 9, refresh: .init(meetings: 9, rebuilt: 0, removed: 0, seconds: 0), seconds: 0)
        }
        return MeetingSearchGroups(groups: [response(titles.map { ($0, [hit(.title, $1, $1)]) }), response(said), response(written.map { ($0, [$1]) })],
                                   withEveryTerm: Set((titles.map(\.0) + said.map(\.0) + written.map(\.0) + everywhere).map { "meeting-\($0)" }))
    }
    private static let harbour = answer(
        titles: [(0, "Harbour call"), (3, "Launch")],
        said: [
            (4, [hit(.transcript, "…of the harbour, today", "harbour", speaker: "speaker_1", start: 763),
                 hit(.transcript, "harbours", "harbours", speaker: "Mara", start: 818)]),
            (1, [hit(.transcript, "a harbour", "harbour", start: 6)]),
        ],
        written: [(5, hit(.overview, "The harbour is new.", "harbour")), (4, hit(.people, "Mara Harbour", "Harbour"))], everywhere: [2, 6])

    /// With what the other lists have for it.
    private func type(_ text: String, _ panel: inout FindPanelState, in facts: FindPanelState.Facts = facts) async {
        _ = panel.type(text, now: Self.now)
        await list(&panel, facts)
    }
    private func list(_ panel: inout FindPanelState, _ facts: FindPanelState.Facts = facts) async {
        guard panel.wantsLists, let found = await FindPanelLists().find(panel.words, in: facts.dictations, facts.recordings) else { return }
        panel.listed(found, for: panel.words, now: Self.now)
    }

    private func groups(_ panel: FindPanelState) -> [FindPanelState.Group] { panel.sections.map(\.id) }
    private func ids(_ panel: FindPanelState, _ group: FindPanelState.Group) -> [String] { panel.sections.first { $0.id == group }?.rows.map(\.id) ?? [] }

    // MARK: Groups

    @Test func nothingTyped() {
        let panel = panel()
        #expect(groups(panel) == [.latest, .actions])
        #expect(ids(panel, .latest) == ["meeting|id0", "meeting|id1", "meeting|id2", "meeting|id3", "meeting|id4"])
        #expect(panel.chosen == "meeting|id0" && !panel.isWaiting && panel.note == nil)
        #expect(panel.rows[0].line?.text == "15:00 · Ines" && panel.rows.prefix(3).map(\.day) == ["Today", "Yesterday", "20 December"])
        // Nothing to open: Return does nothing, also with an action there.
        #expect(self.panel(.init()).chosen == nil && groups(self.panel(.init())) == [.actions])
    }

    @Test func onEveryLetterAndAfterTheIndex() async {
        var panel = panel()
        let asks = panel.type("Harbour", now: Self.now)
        // Thousands of dictations aren't looked through here.
        #expect(asks && panel.wantsLists && groups(panel) == [.meetings, .actions])
        await list(&panel)
        #expect(groups(panel) == [.meetings, .dictations, .recordings, .actions])
        #expect(ids(panel, .meetings) == ["meeting|id0", "meeting|id2", "meeting|id6"])
        #expect(ids(panel, .dictations) == ["dictation|d0", "dictation|d2"] && ids(panel, .recordings) == ["recording|/r/0.mp4"])
        #expect(panel.sections.map(\.showAll) == [nil, .dictations(3), .recordings(2), nil])
        #expect(panel.isWaiting && panel.note == nil)

        panel.answered(Self.harbour, for: "Harbour", now: Self.now)
        #expect(groups(panel) == [.meetings, .said, .written, .dictations, .recordings, .actions])
        // The first is in both answers, once.
        #expect(ids(panel, .meetings) == ["meeting|id0", "meeting|id2", "meeting|id6", "meeting|id3"])
        #expect(ids(panel, .said).count == 3 && ids(panel, .written).count == 2)
        #expect(!panel.isWaiting && Set(panel.rows.map(\.id)).count == panel.rows.count)
    }

    @Test func atMost() async {
        var facts = Self.facts
        facts.meetings = (0..<9).map { Self.meeting($0, "Harbour \($0)") }
        var panel = panel(facts)
        await type("harbour", &panel)
        let two = [1.0, 2].map { Self.hit(.transcript, "a harbour", "harbour", start: $0) }
        panel.answered(Self.answer(titles: [(7, "Harbour 7")], said: (0..<4).map { ($0, two) }), for: "harbour", now: Self.now)
        #expect(ids(panel, .meetings).count == 4 && ids(panel, .said).count == 4)
        #expect(FindPanelState.asks.map(\.limit) == [4, 4, 2] && FindPanelState.asks.map(\.hitsPerMeeting) == [1, 2, 1])
        #expect(FindPanelState.asks.map(\.needsEveryTerm) == [true, true, true])
        #expect(FindPanelState.asks.reduce(Set()) { $0.union($1.kinds) } == Set(SearchRowKind.allCases))
    }

    @Test func rowsSayWhereAndWhen() async {
        var panel = panel()
        await type("harbour", &panel)
        panel.answered(Self.harbour, for: "harbour", now: Self.now)
        let said = panel.sections[1].rows[0]
        #expect(said.time == "12:43" && said.text.text == "Speaker 2: …of the harbour, today" && said.line?.text == "Yard, 18 December")
        #expect(said.text.marks == [19..<26] && said.target == .hit("id4", .init(kind: .transcript, speaker: "speaker_1", start: 763, words: "…of the harbour, today")))
        #expect(panel.sections[1].rows[2].line?.text == "Weekly, yesterday" && panel.sections[1].rows[2].text.text == "a harbour")
        let written = panel.sections[2].rows
        #expect(written[0].text.text == "Lamps" && written[0].line?.text == "Overview: The harbour is new." && written[0].line?.marks == [14..<21])
        // A guest isn't a place on the page.
        #expect(written[1].target == .meeting("id4"))
        let dictation = panel.sections[3].rows[0]
        #expect(dictation.time == "11:52" && dictation.line?.text == "Notes, today" && dictation.text.marks == [10..<17])
        #expect(panel.sections[4].rows[0].line?.text == "how the harbour looks")
        panel.choose(said.id)
        #expect(panel.spoken == "Said in meetings, Speaker 2: …of the harbour, today, Yard, 18 December, 12:43")
    }

    @Test func aLongDictationShowsItsWords() async {
        var facts = Self.facts
        facts.dictations = [Self.dictation(0, String(repeating: "so and so ", count: 40) + "then the harbour " + String(repeating: "and on ", count: 40), app: nil)]
        var panel = panel(facts)
        await type("harbour", &panel, in: facts)
        let row = panel.sections.first { $0.id == .dictations }!.rows[0]
        #expect(row.text.text.hasPrefix("…") && row.text.text.hasSuffix("…") && row.text.text.count <= 142)
        #expect(row.text.marks.map { (row.text.text as NSString).substring(with: NSRange($0)) } == ["harbour"])
        #expect(row.line?.text == "Today")
    }

    @Test func showAllCountsWhatTheListThenShows() async {
        var panel = panel()
        await type("harbour", &panel)
        panel.answered(Self.harbour, for: "harbour", now: Self.now)
        // One button for the three groups of meetings.
        #expect(panel.sections.map(\.showAll) == [.meetings(7), nil, nil, .dictations(3), .recordings(2), nil])
        let list = MeetingList.matching(MeetingList.shown(Self.meetings, in: .meetings, onlyForYou: false), panel.words, found: panel.withEveryWord)
        #expect(list.count == 7)
        // Without a found title it is over what was said.
        await type("zeppelin", &panel)
        panel.answered(Self.answer(said: [(1, [Self.hit(.transcript, "zeppelin", "zeppelin")]), (2, [Self.hit(.transcript, "zeppelin", "zeppelin")])]),
                       for: "zeppelin", now: Self.now)
        #expect(panel.sections.first?.id == .said && panel.sections.first?.showAll == .meetings(2))
    }

    @Test func spacesAndSigns() {
        var panel = panel()
        for text in ["  ", "…!", "\""] {
            let asks = panel.type(text, now: Self.now)
            #expect(!asks && groups(panel) == [.latest, .actions])
        }
        let asks = panel.type(" yard ", now: Self.now)
        #expect(asks && panel.words == "yard")
        // A space more asks nothing again.
        let asksAgain = panel.type("yard  ", now: Self.now)
        #expect(!asksAgain)
    }

    // MARK: Late answers

    @Test func anAnswerForOtherWordsIsDropped() async {
        var panel = panel()
        await type("harb", &panel)
        await type("harbour", &panel)
        panel.answered(Self.harbour, for: "harb", now: Self.now)
        #expect(panel.isWaiting && ids(panel, .said).isEmpty)
        await type("", &panel)
        panel.answered(Self.harbour, for: "harbour", now: Self.now)
        #expect(groups(panel) == [.latest, .actions])
    }

    @Test func olderRowsStayButAreNotChosen() async {
        var panel = panel()
        await type("harbour", &panel)
        panel.answered(Self.harbour, for: "harbour", now: Self.now)
        await type("harbours o", &panel)
        #expect(ids(panel, .said).count == 3 && panel.sections.first { $0.id == .said }!.rows.allSatisfy(\.isOlder))
        // Nothing for the new words yet, so Return does nothing.
        #expect(panel.chosen == nil && panel.sections.allSatisfy { $0.showAll == nil } && panel.withEveryWord.isEmpty)
        panel.move(1)
        #expect(panel.chosenRow?.isOlder == true)
        // An empty field takes them away.
        await type("", &panel)
        #expect(groups(panel) == [.latest, .actions] && panel.chosen == "meeting|id0")
        await type("harbour", &panel)
        #expect(ids(panel, .said).isEmpty)
    }

    /// The dictations and recordings of older words, or of an older list, stay but aren't chosen.
    @Test func aLateListIsDroppedAndAnOlderOneStays() async {
        var panel = panel()
        await type("harb", &panel)
        let late = await FindPanelLists().find("harb", in: Self.facts.dictations, Self.facts.recordings)!
        _ = panel.type("again", now: Self.now)
        #expect(ids(panel, .dictations) == ["dictation|d0", "dictation|d2"] && panel.chosen == nil)
        panel.listed(late, for: "harb", now: Self.now)
        #expect(panel.wantsLists && panel.chosen == nil)
        // The index is first: nothing is said to be missing yet.
        panel.answered(Self.answer(), for: "again", now: Self.now)
        #expect(panel.note == nil && panel.chosen == nil)
        await list(&panel)
        #expect(ids(panel, .dictations) == ["dictation|d2"] && ids(panel, .recordings).isEmpty && panel.chosen == "dictation|d2")
        // One more, and the found one gone.
        var facts = Self.facts
        facts.dictations.remove(at: 2)
        facts.dictations.insert(Self.dictation(9, "again and again"), at: 0)
        panel.update(facts, now: Self.now)
        #expect(panel.wantsLists && ids(panel, .dictations).isEmpty)
        await list(&panel, facts)
        #expect(!panel.wantsLists && ids(panel, .dictations) == ["dictation|d9"])
        _ = panel.type("", now: Self.now)
        #expect(!panel.wantsLists && groups(panel) == [.latest, .actions])
    }

    @Test func aCancelledSearchHasNoAnswer() async {
        let search = Task { () -> FindPanelLists.Found? in
            while !Task.isCancelled { await Task.yield() }
            return await FindPanelLists().find("harbour", in: Self.facts.dictations, Self.facts.recordings)
        }
        search.cancel()
        #expect(await search.value == nil)
    }

    /// The fast search finds what the pages' filters find, also in odd texts.
    @Test func theListsFindWhatTheirPagesFind() async {
        let bits = ["e", "é", "e\u{301}", "É", "ß", "ss", "SS", "ẞ", "İ", "i", "ı", "ﬁ", "fi", "й", "и\u{306}", "Й", "ё", "Е", "🚢", "👨‍👩‍👧", "\u{200d}", " ", "\n", "\r\n", "ς", "Σ", "\u{301}",
                    "K", "k", "Å", "å", "\u{ad}", "…", "“", "µ", "ÿ", "Ÿ", "Я", "я", "ѐ", "a", "A", "7", "×", "÷"]
        var number: UInt64 = 7
        func some(_ count: Int) -> String {
            (0..<count).map { _ in
                number = number &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return bits[Int((number >> 33) % UInt64(bits.count))]
            }.joined()
        }
        let entries = (0..<400).map { DictationLogEntry(id: "\($0)", timestamp: "2026-12-22T10:52:00Z", appName: some(2), rawText: some(9), polishedText: some(5)) }
        let items = (0..<100).map { Self.recording($0, some(4), some(6)) }
        let meetings = (0..<300).map { ListedMeeting(id: "\($0)", folder: "\($0)", title: some(7), started: nil, day: "2026-01-07", isTranscribed: true, isWorking: false, facts: nil) }
        var panel = FindPanelState()
        panel.update(.init(meetings: meetings), now: Self.now)
        let lists = FindPanelLists()
        var hits = 0, titles = 0
        for word in bits + (0..<200).map({ _ in some(2) }) where word.contains(where: { !$0.isWhitespace }) {
            let found = await lists.find(word, in: entries, items)!
            let all = DictationListing.matching(entries, word), recordings = ScreenRecordingListing.matching(items, word)
            #expect(found == .init(dictations: Array(all.prefix(2)), recordings: Array(recordings.prefix(1)), dictationCount: all.count, recordingCount: recordings.count), "\(word.debugDescription)")
            hits += all.count
            guard panel.type(word, now: Self.now) else { continue }
            panel.answered(MeetingSearchGroups(groups: [], withEveryTerm: []), for: panel.words, now: Self.now)
            let titled = MeetingList.matching(meetings, panel.words, found: [])
            #expect(panel.sections.first { $0.id == .meetings }?.rows.map(\.id) ?? [] == titled.prefix(4).map { "meeting|\($0.id)" }, "\(word.debugDescription)")
            #expect(panel.sections.first?.showAll == (titled.count > 1 ? .meetings(titled.count) : nil), "\(word.debugDescription)")
            titles += titled.count
        }
        #expect(hits > 1_000 && titles > 1_000)
    }

    // MARK: The choice

    @Test func theFirstUntilTheUserMoves() async {
        var panel = panel()
        await type("yard", &panel)
        #expect(panel.chosen == "meeting|id4")
        await type("again", &panel)
        #expect(panel.chosen == "dictation|d2")
        // Rows come above it: still the first.
        panel.answered(Self.answer(said: [(1, [Self.hit(.transcript, "again", "again", start: 6)])]), for: "again", now: Self.now)
        #expect(panel.chosenRow?.group == .said)
    }

    @Test func aChosenRowStaysChosen() async {
        var panel = panel()
        await type("harbour", &panel)
        for _ in 0..<3 { panel.move(1) }
        #expect(panel.chosen == "dictation|d0")
        panel.answered(Self.harbour, for: "harbour", now: Self.now)
        #expect(panel.chosen == "dictation|d0")
        // Other words: the first again.
        await type("harbou", &panel)
        #expect(panel.chosen == "meeting|id0")
    }

    @Test func theEndsDoNotGoAround() {
        var panel = panel()
        panel.move(-1)
        #expect(panel.chosen == "meeting|id0")
        for _ in 0..<9 { panel.move(1) }
        #expect(panel.chosen == "record")
    }

    @Test func returnNeverRecordsByItself() async {
        var panel = panel()
        await type("zeppelin", &panel)
        #expect(groups(panel) == [.actions] && panel.chosen == nil && panel.note == nil)
        panel.answered(Self.answer(), for: "zeppelin", now: Self.now)
        #expect(panel.chosen == nil && panel.note == .nothingFound("zeppelin"))
        panel.move(1)
        #expect(panel.chosenRow?.target == .record)
    }

    @Test func anActionThatGoesLeavesNothingChosen() {
        var panel = panel()
        for _ in 0..<9 { panel.move(1) }
        #expect(panel.chosenRow?.target == .record)
        // The shortcut started the meeting.
        var facts = Self.facts
        facts.action = nil
        panel.update(facts, now: Self.now)
        #expect(panel.chosen == nil)
        facts.action = .stop
        panel.update(facts, now: Self.now)
        #expect(panel.chosen == nil && panel.rows.last?.target == .stop)
        // At once, without the moment in between.
        panel.move(-1)
        #expect(panel.chosenRow?.target == .stop)
        facts.action = .record
        panel.update(facts, now: Self.now)
        #expect(panel.chosen == nil)
    }

    // MARK: What changes meanwhile

    @Test func aMeetingThatIsGoneTakesItsRows() async {
        var panel = panel()
        await type("harbour", &panel)
        panel.answered(Self.harbour, for: "harbour", now: Self.now)
        let first = panel.sections[1].rows[1]
        panel.choose(first.id)
        var facts = Self.facts
        facts.meetings.removeAll { $0.id == "id4" }
        panel.update(facts, now: Self.now)
        #expect(ids(panel, .said).count == 1 && ids(panel, .written).count == 1)
        #expect(panel.chosenRow?.target == .hit("id1", .init(kind: .transcript, start: 6, words: "a harbour")))
        // All of them, and what follows is an action: nothing by itself.
        facts = .init()
        panel.update(facts, now: Self.now)
        #expect(groups(panel) == [.actions] && panel.chosen == nil)
    }

    @Test func aRenamedMeetingHasItsNewTitle() async {
        var panel = panel()
        await type("harbour", &panel)
        panel.answered(Self.harbour, for: "harbour", now: Self.now)
        var facts = Self.facts
        facts.meetings[3].title = "Pier"
        facts.meetings[4].title = "Shed"
        panel.update(facts, now: Self.now)
        #expect(panel.sections[0].rows.last?.text == FoundText("Pier") && panel.sections[1].rows[0].line?.text == "Shed, 18 December")
    }

    /// A row is one line: about 70 characters of it are seen.
    @Test func theFoundWordIsNearTheBeginningOfItsRow() {
        func found(_ words: String, _ word: String, after name: String? = "Summary: ") -> (text: String, marked: [String]) {
            let characters = Array(words), at = words.distance(from: words.startIndex, to: words.range(of: word)!.lowerBound)
            let hit = MeetingSearchHit(kind: .tldr, snippet: String(characters), matches: [at..<(at + word.count)])
            let text = FoundText(hit, after: name)
            return (text.text, text.marks.map { (text.text as NSString).substring(with: NSRange($0)) })
        }
        let far = found("Harbour 🚢 relights the lighthouse on Friday at sunset. The new lens arrives on Thursday.", "lens")
        #expect(far.text == "Summary: …on Friday at sunset. The new lens arrives on Thursday." && far.marked == ["lens"])
        // Near enough: whole.
        #expect(found("The new lens arrives.", "lens").text == "Summary: The new lens arrives.")
        #expect(found("The new lens arrives.", "lens", after: String(repeating: "n", count: 44)).text.hasSuffix("nThe new lens arrives."))
        // A title stays whole.
        #expect(found("Where they carry it up the stairs of the old tower, and the lens", "lens", after: nil).text.hasPrefix("Where"))
        // No space to begin after.
        let long = String(repeating: "x", count: 90) + "lens"
        #expect(found(long, "lens").marked == ["lens"] && found(long, "lens").text.count < 60)
        // The index cut its beginning already.
        #expect(found("…relights the lighthouse on Friday at sunset. The new lens arrives.", "lens").text.filter { $0 == "…" }.count == 1)
    }

    @Test func aFolderThatCannotBeRead() async {
        var facts = Self.facts
        facts.meetings = []
        facts.unreadable = "/Volumes/Example"
        var panel = panel(facts)
        #expect(panel.note == .unreadable("/Volumes/Example"))
        // The index isn't asked, and nothing waits for it.
        let asks = panel.type("harbour", now: Self.now)
        await list(&panel)
        #expect(!asks && !panel.isWaiting && groups(panel) == [.dictations, .recordings, .actions])
    }

    // MARK: Texts

    @Test func texts() {
        #expect(WindowText.showAll(.meetings(9)) == "Show All 9 Meetings" && WindowText.showAll(.dictations(12)) == "Show All 12")
        #expect(WindowText.nothingFound("launch") == "Nothing found for “launch”." && WindowText.found("launch") == "Found: launch")
        #expect(MeetingText.match(3, of: 7) == "3 of 7" && WindowText.results(1) == "1 result" && WindowText.results(7) == "7 results")
        #expect(MeetingText.titleNotUsed("Harbour") == "Your title “Harbour” wasn't used. The meeting was renamed elsewhere.")
        let hit = PageFind.Hit(kind: .tldr, words: "")
        let lines = [FindPanelState.Target.meeting(""), .hit("", hit), .dictation(""), .recording(""), .record, .stop].map(WindowText.returnDoes)
            + [WindowText.readingMeetings, WindowText.panelKeys, WindowText.nothingFound("a"), MeetingText.titleNotUsed("a")]
        #expect(Set(lines).count == lines.count && lines.allSatisfy { $0.split(separator: " ").count <= 14 })
        #expect(Set(FindPanelState.Group.allCases.map(WindowText.group)).count == FindPanelState.Group.allCases.count)
        #expect(Set(SearchRowKind.allCases.map { WindowText.place(of: MeetingSearchHit(kind: $0, speaker: "Ines", start: 6, snippet: "", matches: [])) })
            == ["Title", "People", "Summary", "Overview", "Task", "What Ines said", "0:06 · Ines"])
    }
}
