# Redesign stage 6: The window

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. One builder per task, one
> independent reviewer for the branch. Steps use checkboxes.

**Goal:** One window called "Kleoth": sidebar, list, page. Dictations get a page of their own over the whole width.

**Architecture:** Which columns show, what a list holds, what stays selected and what a row says is pure code in KleothCore with
tests. In the app one object, `MainWindow`, holds what is open and answers every link. The views only draw it.

**Tech stack:** Swift 6.4, SwiftUI, AppKit, Swift Testing, bash, bun. No new dependency.

**Spec:** `docs/plans/2026-12-23-redesign.md`: §4.1, §4.6, §4.7, §5.1 "For you", §5.3, §5.4, §6.1, §8 stage 6, §9, §10. Mockups:
`.scratch/redesign/mock/d-mix-cover-rest.png`, `d-mix-dictations.png`, `d-mix-dictations-small.png`. Line numbers are for
`5be9006` (0.13.0).

**Trial:** done, 2026-12-24: the real app at `9e44ad5` with a new window around stage 5's page, outside the repo, invented
meetings. MacBook Air M1, macOS 26.6. "Old look" is the same trial linked for 14.4 and run on macOS 26. It is not macOS 14 or
15. Its window is made by the demo code; how the sidebar behaves under 1,000 pt was measured in a real SwiftUI `Window`.

## Global Constraints

- macOS 14.4. No macOS 15 call without a way for 14.
- The app is complete after this stage. ⌘K, Show All, ⌘F are stage 7: the list keeps today's search field, and what it finds.
  The popover and the call page are stage 8: the popover changes only its words.
- The meeting page and its cover stay as shipped. `MeetingPageScroll`, `CoverPlace` and the transcript are not changed.
- Nothing new leaves the Mac. Nothing new is written into a meeting's folder.
- Consent only in `RecordingController.start()`. Trash without asking for meetings, dictations ask.
- Every text is in `Setup/WindowText.swift` or beside its like in `MeetingText`, with a test. No emojis.
- The repo is public: invented names only. Never read `~/Kleoth`, the Keychain, `.env` or `config.json`. Never touch the
  installed app. No window is ordered to the front.
- A new KleothCore file is invisible to a warm app build until `rm -f app/.build/arm64-apple-macosx/debug/description.json`.
- `CHANGELOG.md` is edited in Task 8 only.

## Decisions

**The design's layout works.** A two-column `NavigationSplitView`: sidebar, and beside it an `HStack` with list, divider and
page. Cover, slim bar and clear title bar behave as in stage 5. Every state drawn on opening is at rest. Copy and "…" end 4 pt
from the right edge, nothing goes behind a »:

| Window | Sidebar | List | Page | Slim bar, at most |
|---|---|---|---|---|
| 760 | – | 304 | 455 | 265 |
| 860 | – | 304 | 555 | 365 |
| 990 | – | 304 | 685 | 495 |
| 1,000 | 222 | 304 | 465 | 275 |
| 1,180 | 222 | 304 | 645 | 455 |
| 1,440 | 222 | 304 | 905 | 560 |
| 1,800 | 222 | 304 | 1,265 | 560 |

Jumps in one step (1,180 and 1,440 to 760, 780, 860, 990 and back) end the same. The old look has the same places.

**Stage 5's `page` script** in this layout: 231 checks passed, 4 failed. Two came from a click at a fixed height of 420 pt: at 565 pt
of page the picture is 318 high, so the click played the transcript, and the next check found the page following. Two were Copy and
"…" 158 and 178 pt from the corner after a jump from 1,100 to 760 and 780, cured by the frame named below. The whole script has to
pass at the end of this stage.

**Three columns are worse,** the design's way out. The toolbar's first item stands over the list there: the slim bar is at x
234, not over the page, and a click at the page's left edge does nothing. At 860 and 760 pt the columns are cut on the left, by
36 and 86 pt. Not used.

**The slim bar needs a list header in the toolbar.** Both start at the content's left edge, which is now the list. So the first
`.navigation` item is the list's header (title, count, button), as wide as the list, and the slim bar comes after it. It has to
be there anyway: in the top 52 pt only toolbar items get clicks. A fixed width runs over the divider once the sidebar is hidden,
so the header measures its own start: width = list's end − header's start − 14. With the sidebar hidden and a list of 304 pt
that is about 140 pt: the count goes first, then the title is cut.

**SwiftUI doesn't hide the sidebar by itself.** Under 975 pt (230 + 304 + 1 + 440) it cuts the content on both sides. A binding
does it: under 1,000 pt hidden, from 1,000 on shown, unless the user hid it. The change at 1,000 is at rest and without a jump.

**The sidebar's button in a narrow window** can't work as designed: there is no room, and the page would be cut. Setting the
binding makes SwiftUI widen the window by 230 pt, the system's button cuts the content instead. So: opening the sidebar under
1,000 pt widens the window to 1,000 (tried from 860 and 760: exact, nothing cut). Where it can't grow (full screen, tiled, a
small screen) the sidebar shows and the page is cut at its right, until the sidebar is hidden or the window gets wide. That
needs `.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()` on the content. The same frame also cured a jump
from 1,100 to 760 that left Copy and "…" 158 pt from the corner.

**A split view must not be built again while its sidebar moves** (found while building). SwiftUI then keeps the content at its old
width for good: a page of 645 pt in a window of 1,440. So the view that holds the split view watches one Bool, whether the sidebar
shows, and the views inside watch the rest. The window grows a turn of the main loop later.

**A sidebar hidden by the user in a wide window** (1,440): list 0–304, header 152 to 290, page and slim bar in their places.

**The first opening after the update.** A window saved at 960×640 would open without the sidebar, and Dictations would look gone. So
the first opening makes a window under 1,180 pt that wide, as far as the screen allows and never off it. Then
`dev.kleoth.window.wasWidened` is set, and it never happens again.

**List width** min(wanted, window − 230 − 441), at least 260: a list of 420 pt needs 1,091. The divider is ours: 1 pt drawn, 9
pt to grab, saved as `dev.kleoth.window.listWidth`. A step costs 0.3 s with an hour of transcript open, 22 ms with a short one,
since the page wraps anew. The same as a window's edge today, so it follows the pointer.

**The list must be its own `Equatable` view, and so its rows.** With the list rebuilt at every step of the divider a step cost
185 ms with 600 rows, now 22.

| 602 meetings | New window | Today |
|---|---|---|
| Window opens (31 meetings: 1.25 s) | 1.8 s | 1.74 s |
| 300 pt further, mean / worst | 25 / 50 ms | 30 / 56 ms |
| One title changes | 108–280 ms | 130–220 ms |
| Newest one removed | 380–697 ms | 455 ms |
| The list moves on a reload | 0.0 pt | 0.0 pt |
| Facts of all rows read, off the main thread | 0.3 s, the first time 0.9–1.2 s | – |

**Coming back to Meetings** builds the list anew (0.4 s with 602) and loses its place; `scrollTo` the selected row in `onAppear`
brings it back (row 537 was in sight again, without it row 0). Search, filter, selection and section live in `MainWindow`, above
the switch.

**The keyboard goes to the list** when the window opens. Left alone, the search field takes it, and ⌫ and Return do nothing.
SwiftUI's own focus wasn't enough: a new list gets its `NSTableView` a few turns later and can get another one. So our marker keeps
looking for two seconds and gives it the keys itself. Typing in the search field ends that, and with no row to show it doesn't
begin: a list that comes later would take the user's letters, and ⌫.

**The title field in a row is AppKit's** (found while building). A `List` makes a changing row more than once, and SwiftUI gives
the keys to a field nobody sees: typing went nowhere.

**Search field: our own, in the list's top.** `.searchable` is meant for a column of the split view, and the list
isn't one here (not tried). What it finds stays: title or date at once, every word in any form after 250 ms
(`HistoryFullTextSearch`), the found words in the row.

**Dictations in one `List` with rows that open in place** work with 1,080 rows: closing one takes 53–85 ms. Four findings:

- A tap gesture on a row stops the List from selecting, and a selection says too little: a closed row stays selected, so a third
  click changes nothing, and a reload or a delete selects a row too. So a row opens and closes by the click itself, the action of
  the list's `NSTableView`, which AppKit sends for a click on any row and never for a key. With ⌘ or ⇧ held nothing opens.
- The system's highlight is a blue block over the whole width, over the day too. The mockup has a grey box around the row. So
  `selectionHighlightStyle = .none` on the list's `NSTableView`, found through our own marker, and the row draws the box. If the
  table isn't found, the blue one shows.
- The day stands beside its first row, as in the mockup: it is part of that row, no section header.
- Today's list reads 500 on the main thread. All are read off it, and the count in the sidebar is the real one.

**A sentence that is missing in the design: Transcribe All sends.** The sound stays on the Mac, but after each transcript a
summary is written: the text goes to the user's AI, and the automations and covers that are on run for each of these meetings.
So the button asks first, with the lines every such button has (`MeetingText.newSummary`), and says when covers are billed.

**What it covers.** Search and filter are cleared on entering Not transcribed or a repeating group. N is the number of rows shown that are not being worked
on: a search typed there narrows both. The meetings are taken at the click on the button and are the ones asked about; one that got
a transcript meanwhile is left alone. Transcribe for several selected ones is the same: only those without a transcript, the same
question. At 0 not transcribed the window goes to Meetings.

**They are marked together.** Every mark reads the folder and draws the list. Measured with 602 meetings, 50 of them to transcribe:

| | The folder read for each | Read once |
|---|---|---|
| All marked "Waiting" | 10.9 s, the app stands still | 0.4 s |
| Each time one is done | 0.7 s in all, in two or three pauses | the same: as today for one meeting |

One reading of the list stops the app for 0.4 s when nothing changed and 0.61 s when one title did (the review's numbers, 602 meetings,
debug build).

**macOS 14 and 15 are not here.** In the old look every place is right, and the clicks on bar, filter and dictations work. The
parts it needs are old: `NavigationSplitView` with a binding (13), a wide `.navigation` item (0.13.0 ships one), `onKeyPress`
(14). If the header misbehaves there, it moves from the toolbar into the list, over the search field. The slim bar then stands
over the list, as measured with three columns, and is still a toolbar button. That is one `if`, not built before someone sees it
needed.

## Where everything goes

Every row of the design's §6.1, first table.

| Today | After this stage | Done in |
|---|---|---|
| Picker Meetings / Dictations / Recordings | sidebar, ⌘1 to ⌘3 | 6 |
| Search field above the meetings, selecting what it found | the same field in the list; ⌘K and Show All in stage 7 | 6, 7 |
| Search field above the dictations | filter field at the top right; text, what was heard, app | 6 |
| Search field above the screen recordings | the same, in its list | 6 |
| Rename, several selected, ⌫, right-click menu | the same | 6 |
| Remove Transcription asks | the same | 2 |
| Reveal, Copy, paths; rename speakers; Fully transcribe, on device; Summarize; versions; restore a version | on the page | 4 |
| Chips: tier, language, length, model | info button; tier and size leave the row too | 4, 6 |
| Cover chip, corner button, rating row | on the page | 4, 5 |
| Player, progress and error cards, After this meeting | on the page | 4 |
| After-meeting mark on a row | the row's state line, same tooltip | 6 |
| Dictation page: icon, app, time, length | time left, app right, length in the open row's line; the icon goes | 6 |
| Its chips Cleaned up, Raw, As heard, Merged, Added after, Replaced, Selection changed, Copied only | one line in the open row | 6 |
| Its models and engine, in tooltips | tooltip of that line | 6 |
| "Polished", "Raw transcript", "Replaced text" | the text; "Heard: …"; Show Replaced Text with Copy Replaced Text | 6 |
| Its Copy menu | Copy, Copy What Was Heard, Copy Replaced Text: in the open row and on right-click | 6 |
| Not transcribed: reason, Try again in cloud, on device, "The text is copied to the clipboard…", Show Audio in Finder | in the row, also closed; Finder on right-click | 6 |
| Several dictations: count and Delete | rows stay as they are; ⌫ or right-click | 6 |
| Screen recordings: list, viewer, toolbar | the same, beside the sidebar | 6 |
| "Meeting saved" on the pill, `kleoth://meeting/<id>`, other links and Shortcuts, the shortcut | the same, see Links | 6 |
| Popover: consent, errors, status line, download, last screen recording, stop note, Up next, recent, version, notices, quit | the same until stage 8; "History" is "Open Kleoth" | 6, 8 |
| Pill texts | "saved in Kleoth" since stage 2; "Dictation history…" is "Dictations…" | 2, 6 |

## Links

One call for all: `MainWindow.shared.show(_:)`. It sets section and selection at once, also with no window open, and counts
`requests`; the menu bar's label opens the window on that, also for a request that came before the label was there (a link that starts
Kleoth). Nothing waits for `onChange` in a view that isn't there yet, so
`HistoryRouting`, the three request counters, `selectedMeetingID` and `selectedRecordingID` go.

| From | Today | New |
|---|---|---|
| Popover: a recent meeting | `openHistory(select:)`, `MenuView.swift:694` | `.meeting(id)` |
| Popover: "Show all N meetings…" and the footer | the same with nil | `.meetings`: section, selection kept |
| Popover: last screen recording | `openRecordings(select:)`, `:681` | `.screenRecording(id)` |
| Pill: "Meeting saved" | `openInHistory(directory:)`, `RecordingController.swift:2877` | reload, then `.meeting(id)` |
| `kleoth://meeting/<id>` | `AppWiring.openMeeting` → `openInHistory` | the same call; its checks of the folder stay |
| Pill menu: Dictations… | `requestDictationHistory`, `DictationController.swift:326` | `.dictations` |
| ⌘1 ⌘2 ⌘3, also from Settings | – | `.meetings`, `.dictations`, `.screenRecordings` |

A link to a meeting clears search and filter, or its row could be hidden. A title being typed is saved first. A repeated link to
the open meeting brings the window forward. Its row stands clear of the day's name: SwiftUI alone left it half behind it when it came from
above, and a user could get that with the list scrolled down. A meeting that isn't listed changes nothing but the section. Closing the window
resets all: it opens on Meetings and the newest, as today.

## Selection

| Event | Selected after it |
|---|---|
| Window opens | the newest, or what the link named |
| The list reloads | the same |
| The selected meeting is gone | the newest shown |
| Some of several are gone | the others |
| Cleared by hand | nothing, "Select a meeting."; a new meeting changes nothing |
| First meeting of an empty list | it |
| Another section, or the filter | the same if it is in it, else its newest. Nothing in it, or the facts not read yet: the same, and once more when they are read |
| Typing in the search field | the same, also when its row is hidden (as today) |
| Its transcript is done, in Not transcribed | the same: the page stays, the row leaves |
| Folder can't be read | kept, for when it can |

## States

| State | Shown |
|---|---|
| No meetings | "No meetings yet." Record a Meeting. On the page side nothing |
| Search finds nothing | "No meeting has “x” in its title, summary or transcript." |
| Filter finds nothing | "No meetings with tasks for you." Show All |
| Cleared by hand | "Select a meeting." |
| Several | "3 meetings", length and size; Transcribe On-device, Draw Covers, Move to Trash |
| Folder can't be read | "Kleoth can't read the folder *path*." Open Settings; no counts, no groups. A missing folder is made at launch as today, so this is one that can't be made |
| Settings can't be read | today's notice with Allow Access above the rows; the last known folder |
| A failed start | today's line, above the rows of every section |
| A meeting records | red strip above the rows: "Recording", clock, Stop. Its title and the click come with the call page, stage 8 |
| Not transcribed | above the rows: Transcribe All 48 On-device, for the rows shown. Those being worked on aren't counted; off with the reason while settings can't be read |
| A repeating group falls under three | Meetings |
| Five other groups are newer than the open one | it stays, as the sixth |
| No dictations | "No dictations yet. Hold fn and shift to start.", or "Dictation is off." Open Settings |
| A dictation failed | "Not transcribed. *reason*", Try Again in the Cloud, Try Again On-device, and what they do |
| Its sound is gone | "The saved sound is gone." Delete |

An empty page sets no height (`ContentUnavailableCompat` in a frame with a `minHeight`).

## Texts

`WindowText`, unless named.

| Where | Text |
|---|---|
| Window, popover's footer | Kleoth; Open Kleoth |
| Sidebar | Library, Meetings, Dictations, Screen recordings; Unfinished, Not transcribed; Repeating |
| Filter button | Only with Tasks for You; its help: Open tasks for you, last 30 days |
| Row | 13:30 · 42 min · Wren, Ines +2. Under a minute "35 s", from an hour "1 h 04 min" (`LengthText.short`) |
| Row, VoiceOver | *title*, *state*, *day*, *time*, *length*, *people*, 2 tasks for you, Webhook failed, found in the transcript: *words*. The first sentence is the hint |
| Days | Today, Yesterday, Friday 18 December in the Mac's own order; another year is said |
| Transcribe All | Transcribe All 48 On-device. Asks: "Transcribe 48 meetings on this Mac?", "One after another. For each:", the lines of `newSummary`, "Each cover is billed to your OpenRouter account." Transcribe, Cancel |
| Strip | Recording, Stop |
| Open dictation | 19 seconds · cleaned up · Russian · Safari |
| … as heard | left as heard: a chat app / under 24 words / *the stored reason* |
| … into a field | merged with the selection / added after the selection / replaced the selection / the selection had changed |
| … not pasted | copied, not pasted |
| Its buttons | Copy, Copy What Was Heard, Show Replaced Text, Copy Replaced Text |
| Failed dictation | The cloud gets the sound (ElevenLabs). The text is copied to the clipboard when it's ready. |
| Try Again On-device, its help | The sound stays on this Mac. The first time downloads about 600 MB. |
| Dictation, VoiceOver | *time*, *text*, *app*, *line*; value Open or Closed; action Open or Close |
| Pill's menu | Dictations… |
| After this meeting, Dismiss | Hides the mark in the list. Nothing runs again by itself. |

## Known limits

- Transcribe All can't be stopped, as any queued job today. Quitting stops it; what isn't transcribed stays listed.
- A meeting recorded meanwhile waits behind all of them, and so does the update of Kleoth.
- With 600 meetings the app stops for 0.4–0.6 s at every reading of the list, two or three times whenever a transcription ends (debug
  build). As before this stage.
- A tiled or full-screen window under 1,000 pt with the sidebar opened cuts the page at its right.
- Dragging the divider or the window's edge over an hour of transcript moves in steps of 0.3 s.
- Repeating is empty without calendar access (§5.4).
- "Performed a reentrant operation in its NSTableView delegate" is logged once when a list's rows change. Traced: SwiftUI's
  `OutlineListCoordinator.diffRows` calls `endUpdates`, and AppKit measures the row heights a second time inside its own measuring. No
  code of ours is in it, the window before logged it too, and the rows are right afterwards.
- The script checks neither ⌫ on meetings (it would fill the real Trash), nor ⌃⌘S as a key, nor a tiled or full-screen window.
- `page` depends on the state of the Mac: with the screen locked it failed on "the buttons' glass follows", this branch before the
  review too, and with other jobs loading the Mac on places and jumps. Last run: 232 of 236 with the screen locked. The four are about
  the toolbar glass following the page, which macOS doesn't update then (a bare window does the same). No full pass on an unlocked
  screen since bbbf1b2.
- A title kept while the disk with the meetings is missing is written without comparing: a rename made meanwhile on another Mac or by
  the CLI is lost (`RecordingController.swift:2084`). It is only in memory: quitting before the disk is back loses it. To fix in
  stage 7.
- While the AI's status loads, Transcribe on another selection does nothing. To fix in stage 7.

**Found on the way, not from this stage:** since 0.12.0 the demo's window took the keyboard as soon as a script clicked in it, and what the
user typed in another app came to its fields. It no longer can, and a run ends when a key comes from macOS. An alert could still bring the
demo to the front, since AppKit asks for that before every alert: it now stays behind.

## Review Focus

1. A link, each of the seven, with the window closed, open on another section, open with a search.
2. What is typed is never lost: a title when a job starts, when another row, section, link or the window's close comes.
3. The selection is changed only as the table says. SwiftUI may write an empty selection when a row disappears.
4. Nothing is sent without being said: Transcribe All, Transcribe for several.
5. No folder is read on the main thread that isn't today. Links in folders are not followed.
6. The page at rest, the slim bar and Copy at every width, with the sidebar shown, hidden, opened in a narrow window.

---

### Task 1: Rules of the window (core)

**Files:** new `Sources/KleothCore/Window/WindowSection.swift`, `WindowColumns.swift`, `MeetingSelection.swift`; new
`Tests/KleothCoreTests/WindowColumnsTests.swift`, `MeetingSelectionTests.swift`.

```swift
public enum WindowSection: Sendable, Hashable {
    case meetings, dictations, screenRecordings, notTranscribed
    case repeating(String)          // calendar_series_key
    public var listsMeetings: Bool
}

public struct WindowColumns: Sendable, Equatable {
    public static let sidebar: CGFloat = 230        // 222 and macOS 26's margin
    public static let list: ClosedRange<CGFloat> = 260...420, firstList: CGFloat = 304
    public static let page: CGFloat = 440, all: CGFloat = 1_000
    public static let minimum = CGSize(width: 760, height: 520), first = CGSize(width: 1_180, height: 780)
    public private(set) var showsSidebar: Bool
    public private(set) var isHiddenByUser: Bool    // saved
    public init(window: CGFloat, isHiddenByUser: Bool)
    public mutating func resized(to width: CGFloat)
    /// The width the window should get; nil: it stays.
    public mutating func set(sidebar isShown: Bool) -> CGFloat?
    public func list(wanted: CGFloat) -> CGFloat
    /// Wider to the right, moved left where the screen ends.
    public static func frame(_ frame: CGRect, width: CGFloat, screen: CGRect) -> CGRect
    /// The first opening after the update; nil: it stays.
    public static func firstFrame(_ frame: CGRect, screen: CGRect, wasWidened: Bool) -> CGRect?
}

public struct MeetingSelection: Sendable, Equatable {
    public private(set) var ids: Set<String>
    public init()
    /// A click or a key. Empty while none of the selected is in `shown` is the List's own doing, and ignored.
    public mutating func pick(_ ids: Set<String>, shown: [String])
    public mutating func open(_ id: String)         // a link
    public mutating func reload(all: [String], shown: [String])
    public mutating func enter(shown: [String])     // a section or the filter; empty: stays
}
```

- [ ] **Step 1: Failing tests**

```swift
@Test(arguments: [(760, false), (999, false), (1_000, true), (1_440, true)] as [(CGFloat, Bool)])
func sidebarNeedsRoom(width: CGFloat, shows: Bool) {
    #expect(WindowColumns(window: width, isHiddenByUser: false).showsSidebar == shows)
    #expect(!WindowColumns(window: width, isHiddenByUser: true).showsSidebar)
}

@Test func openedInANarrowWindow() {
    var columns = WindowColumns(window: 860, isHiddenByUser: false)
    #expect(columns.set(sidebar: true) == 1_000 && columns.showsSidebar)
    // It could not grow: stays open until it is hidden.
    columns.resized(to: 860)
    #expect(columns.showsSidebar)
    #expect(columns.set(sidebar: false) == nil && !columns.showsSidebar && !columns.isHiddenByUser)
    // It grew: from now on the width decides again.
    #expect(columns.set(sidebar: true) == 1_000)
    columns.resized(to: 1_000); columns.resized(to: 980)
    #expect(!columns.showsSidebar)
}

@Test(arguments: [(1_180, 304, 304), (1_000, 420, 329), (1_091, 420, 420), (760, 420, 319), (1_180, 100, 260)] as [(CGFloat, CGFloat, CGFloat)])
func listLeavesThePageItsRoom(window: CGFloat, wanted: CGFloat, width: CGFloat) {
    #expect(WindowColumns(window: window, isHiddenByUser: false).list(wanted: wanted) == width)
}

@Test func widerStaysOnTheScreen() {
    let screen = CGRect(x: 0, y: 0, width: 1_440, height: 900)
    #expect(WindowColumns.frame(CGRect(x: 600, y: 50, width: 800, height: 600), width: 1_000, screen: screen)
        == CGRect(x: 440, y: 50, width: 1_000, height: 600))
}

@Test func selectionAfterAReload() {
    var selection = MeetingSelection()
    selection.reload(all: ["c", "b", "a"], shown: ["c", "b", "a"])
    #expect(selection.ids == ["c"])
    selection.pick(["a", "b"], shown: ["c", "b", "a"])
    selection.reload(all: ["d", "c", "a"], shown: ["d", "c", "a"])
    #expect(selection.ids == ["a"])
    selection.reload(all: ["d", "c"], shown: ["d", "c"])
    #expect(selection.ids == ["d"])
    selection.pick([], shown: ["d", "c"])
    selection.reload(all: ["e", "d"], shown: ["e", "d"])
    #expect(selection.ids.isEmpty)
}

@Test func aHiddenRowStaysOpen() {
    var selection = MeetingSelection()
    selection.open("a")
    selection.pick([], shown: ["c"])                   // the List, when the row went
    #expect(selection.ids == ["a"])
    selection.reload(all: ["c", "a"], shown: ["c"])    // transcribed, so it left the section
    #expect(selection.ids == ["a"])
    selection.enter(shown: ["c", "b"])
    #expect(selection.ids == ["c"])
}
```

- [ ] **Step 2:** Every other row of Selection and of the width table as a test. Run, see them fail.
- [ ] **Step 3:** Write the three files. Run. **Commit** `git commit -m "Rules of the window: columns and selection"`

---

### Task 2: The list (core)

**Files:** new `Sources/KleothCore/Window/MeetingList.swift`, `MeetingListFacts.swift`, `MeetingRowText.swift`,
`Sources/KleothCore/Setup/WindowText.swift`; `Page/MeetingPageFacts.swift:9-34` (names apart from the sentence),
`Rendering/ClockTime.swift:24` (`LengthText.short`); new tests for each.

```swift
public struct ListedMeeting: Sendable, Equatable, Identifiable {
    public var id: String, folder: String, title: String
    public var started: Date?
    public var day: String              // meta.json's date, when there is no start
    public var isTranscribed: Bool, isWorking: Bool
    public var facts: MeetingListFact?  // nil: not read yet
}

public enum MeetingList {
    public struct Day: Sendable, Equatable, Identifiable { public var id: String, title: String, meetings: [ListedMeeting] }
    public struct Repeating: Sendable, Equatable, Identifiable { public var id: String, title: String, count: Int }
    public static func shown(_ all: [ListedMeeting], in section: WindowSection, onlyForYou: Bool, now: Date) -> [ListedMeeting]
    /// Today's rule: title or day holds the text, or the full-text search found the folder.
    public static func matching(_ meetings: [ListedMeeting], _ text: String, found: Set<String>) -> [ListedMeeting]
    public static func days(_ meetings: [ListedMeeting], now: Date, calendar: Calendar, locale: Locale) -> [Day]
    public static func repeating(_ all: [ListedMeeting]) -> [Repeating]      // at least 3, the 5 latest, newest title
    public static func toTranscribe(_ meetings: [ListedMeeting]) -> [String]
}

public struct MeetingListFact: Sendable, Equatable {
    public var people: [String]         // without the user
    public var firstSentence: String?   // of the summary's tldr
    public var openTasksForYou: Int
    public var seriesKey: String?
}

public actor MeetingListFacts {
    public init()
    /// By folder path. What has the same size and date as before is not read again; folders not named are forgotten.
    public func read(_ folders: [URL], userName: String) -> [String: MeetingListFact]
}

public enum MeetingRowText {
    public static func line(time: String?, seconds: Double?, people: [String]) -> String
    public static func spoken(title: String, state: String?, day: String, time: String?, seconds: Double?, people: [String], tasks: Int) -> String
}

extension MeetingPageFacts {
    public static func names(_ metadata: MeetingMetadata?, speakerNames: [String: String], userNames: Set<String>) -> (names: [String], you: Bool)
}
```

- Tasks for you: those whose `MeetingPageFacts.owner` is `.you`, without the ticked ones. Ticks that can't be read count as open.
  `AfterMeetingReminders.items` isn't used: it takes nobody's tasks too.
- 30 days are calendar days back from now, by the start, else by the day. A meeting without either isn't in the filter.
- Files go through `MeetingFiles`: `meta.json`, `speakers.json`, `summary.json`, `tasks.json`. One that can't be read leaves its
  part empty.
- The sentence ends where Foundation's `.bySentences` says, line breaks become spaces.

- [ ] **Step 1: Failing tests**

```swift
@Test func repeatingGroups() {
    // Seven series of three, one of two, some without: the five with the latest meeting, newest first, by that meeting's title.
    let groups = MeetingList.repeating(library)
    #expect(groups.map(\.id) == ["s7", "s6", "s5", "s4", "s3"])
    #expect(groups[0].title == "Harbour weekly, new time" && groups[0].count == 3)
}

@Test func onlyForYou() {
    let shown = MeetingList.shown([
        meeting("a", daysAgo: 0, tasks: 1), meeting("b", daysAgo: 29, tasks: 2), meeting("c", daysAgo: 31, tasks: 1),
        meeting("d", daysAgo: 1, tasks: 0), meeting("e", daysAgo: 1, facts: nil),
    ], in: .meetings, onlyForYou: true, now: now)
    #expect(shown.map(\.id) == ["a", "b"])
}

@Test(arguments: [
    ([], "13:30 · 42 min"), (["Wren"], "13:30 · 42 min · Wren"), (["Wren", "Ines"], "13:30 · 42 min · Wren, Ines"),
    (["Wren", "Ines", "Pell", "Ida"], "13:30 · 42 min · Wren, Ines +2"),
] as [([String], String)])
func rowLine(people: [String], text: String) {
    #expect(MeetingRowText.line(time: "13:30", seconds: 2_530, people: people) == text)
}

@Test(arguments: [(35, "35 s"), (95, "2 min"), (2_530, "42 min"), (3_599, "1 h 00 min"), (3_840, "1 h 04 min")] as [(Double, String)])
func shortLength(seconds: Double, text: String) { #expect(LengthText.short(seconds) == text) }
```

- [ ] **Step 2:** Facts, on folders made in the test: people from the event before the speakers' names, the user left out, a
      ticked task, a task of nobody, a changed file read again and an unchanged one not (a counter inside the actor), a link
      instead of a file not followed, a damaged `tasks.json`, no summary. Days: two meetings on one day with another between
      them in the list, today, yesterday, another year, no start. Not transcribed: a failed one is in, one with a transcript and
      no summary isn't.
- [ ] **Step 3:** `WindowText` with a test of every text: length, no "History", "Kleoth" as the window's name.
- [ ] **Step 4:** Write it. Run. **Commit** `git commit -m "The meeting list: groups, facts, filter, rows"`

---

### Task 3: Dictations (core)

**Files:** new `Sources/KleothCore/Dictation/DictationListing.swift`, `Tests/KleothCoreTests/DictationListingTests.swift`;
`Dictation/PolishGate.swift` (its reasons get a short form beside the stored one).

```swift
public enum DictationListing {
    public struct Day: Sendable, Equatable, Identifiable {
        public var id: String, title: String, date: String?      // "Today", "Tue 22 December"
        public var entries: [DictationLogEntry]
    }
    public static func days(_ entries: [DictationLogEntry], now: Date, calendar: Calendar, locale: Locale) -> [Day]
    public static func matching(_ entries: [DictationLogEntry], _ text: String) -> [DictationLogEntry]
    public static func text(_ entry: DictationLogEntry) -> String
    /// Nil when it is what was pasted.
    public static func heard(_ entry: DictationLogEntry) -> String?
    public static func line(_ entry: DictationLogEntry) -> String
    public static func help(_ entry: DictationLogEntry) -> String?          // engine and models
    public static func failure(_ entry: DictationLogEntry, hasSound: Bool) -> String?
    public static func spoken(_ entry: DictationLogEntry) -> String
}
```

- [ ] **Step 1: Failing tests** for `line`, one per row:

| Entry | Line |
|---|---|
| 19 s, a clean-up model, Russian, Safari | 19 seconds · cleaned up · Russian · Safari |
| 1 s, no model, 6 words, Notes | 1 second · left as heard: under 24 words · English · Notes |
| 125 s, no model, a chat app without a stored name | 2 minutes 5 seconds · left as heard: a chat app · English |
| clean-up failed, with a reason | … · left as heard: *reason* · … |
| `merged`, `appended`, `replaced`, `selection_changed` | … · merged with the selection · … and so on; `selection_changed` doesn't say "left as heard" too |
| `clipboard` | … · copied, not pasted |
| `cursor`, `reference`, an unknown value | nothing about the field |
| merged, and no model | left as heard, without a reason: the row doesn't say which |

- [ ] **Step 2:** `heard` is nil for equal texts; `matching` finds text, what was heard and app, without regard to case; days as
      in Task 2; failure with and without sound.
- [ ] **Step 3:** Write it. Run. **Commit** `git commit -m "Dictations: days, filter and one line"`

---

### Task 4: The window

**Files:** new in `app/Sources/KleothApp/Views/Window/`: `MainWindow.swift` (state and links), `MainWindowView.swift` (split
view, sizes, sheets and questions of `HistoryView.swift:189-211`), `WindowSidebar.swift`, `WindowHeader.swift`,
`ColumnDivider.swift`, `MeetingsList.swift`, `MeetingRow.swift`, `SeveralMeetings.swift`, `RecordingStrip.swift`. Changed:
`KleothApp.swift:50-78,159-215`, `RecordingController.swift:113-120,1942,2025-2110,2877-2905`, `AppWiring.swift:239`,
`MenuView.swift:681-702`, `Meetings/MeetingPillBridge.swift:103`, `Views/Meeting/MeetingTasksSection.swift`,
`Views/MeetingDetailView.swift:259`, `Views/RecordingsListView.swift`, `ScreenRecordingController.swift:43-48`,
`DictationController.swift:57,326`. Gone: `HistoryView.swift`.

```swift
@MainActor final class MainWindow: ObservableObject {
    static let shared = MainWindow()
    enum Target { case meetings, meeting(RecentMeeting.ID), dictations, screenRecordings, screenRecording(ScreenRecordingItem.ID) }
    @Published private(set) var requests = 0        // the menu bar's label opens the window
    @Published private(set) var section = WindowSection.meetings
    @Published private(set) var selection = MeetingSelection()
    @Published var search = "", onlyForYou = false
    @Published private(set) var facts: [String: MeetingListFact] = [:]
    let title = MeetingTitleEditor()                // the row being renamed
    func show(_ target: Target)
    func enter(_ section: WindowSection)
    func closed()
}
```

- [ ] **Step 1: The split view** as in Decisions. `.navigationTitle("Kleoth")`; the page's own title goes
      (`MeetingDetailView.swift:259`), and the title is hidden in every section, since the header says where you are. The title
      bar is clear only with a meeting page, as `MeetingPageWindow` does it. Window id `kleoth-history` stays, so a saved frame
      is kept. `defaultSize` 1180×780, content at least 760 × 468 (520 with the title bar). The sidebar's state is decided
      before the first picture. SwiftUI saves its own sidebar width under today's name: the column is fixed at 222, check with a
      saved 300.
- [ ] **Step 2: Header** in the toolbar, `sharedBackgroundVisibility(.hidden)` on 26. In every section, so the window looks the
      same. In Dictations it is as wide as its text.
- [ ] **Step 3: Sidebar.** Counts: dictations and screen recordings are read off the main thread when the window opens and when
      they change, never with the window closed.
- [ ] **Step 4: List and rows.** Both `Equatable`. The state line shows `MeetingCondition.rowText`, the after-meeting mark and,
      while searching, the found words. Cover 56 pt as today. ⌫, double-click, Return, right-click and the question for five or
      more covers move over unchanged. The sentence is left out when the title takes two lines (`ViewThatFits`). Facts: the 40
      newest first, then all; again when the list, a tick, the user's name or `contentRevision` changes.
- [ ] **Step 5: Renaming.** The list uses the page's `MeetingTitleEditor`. A job that starts writes what was typed first. Return
      saves; a refused title stays in the field with the reason under it. Another row, section, link, the window's close: a
      title that can't be written is kept (`waitingTitles`, published) and the row shows it. One refused by a job is written
      when the job ends; one refused by the disk shows its reason in the row and is tried again when Kleoth is activated and at
      the quit. Esc drops it. Today `commitRename` empties the field and then the refused title is lost (`HistoryView.swift:501`).
- [ ] **Step 6: `loadRecentMeetings`** says when the folder can't be read (`@Published isFolderReadable`) instead of only
      emptying the list. `reload` isn't called on the selection then.
- [ ] **Step 7: Not transcribed.** Transcribe All and Transcribe for several ask, then call
      `transcribeOnDevice(_:receiver:onlyWithoutTranscript: true)` for each, newest first: the existing serial queue. The
      `SummaryReceiver` is made at the click, so another AI later gets nothing. Its automations: what `afterSummary(in:)` gives
      for any of them, each once. Marking each one reads the folder again on the main thread: measure 50, and mark them as one
      batch if it stalls. The questions (this one, covers, deleting a dictation, Remove Transcription, the names) stand on the
      window's root, each on a view of its own: two on one view, and one never opens; on a page, a link takes them away.
- [ ] **Step 8: Screen recordings:** list and viewer in the same `HStack`, no split view of their own. The viewer's smallest
      width 460 becomes 440.
- [ ] **Step 9: VoiceOver.** A row is one element with `MeetingRowText.spoken` and the sentence as its hint. The strip is a
      group: Recording, the time, Stop; the time isn't announced as it runs.
- [ ] **Step 10:** Builds; the app starts in demo mode. **Commit** `git commit -m "One window: sidebar, list, page"`

---

### Task 5: The dictations page

**Files:** new `Views/Window/DictationsPage.swift`, `DictationRow.swift`; `DictationController.swift:463` (read off the main
thread, no limit). Gone: `DictationsListView.swift`, `DictationDetailView.swift`.

- [ ] **Step 1:** The page. Day 110 pt, time 48, text and app: at most 870 pt together, the text at most 744, in the middle of a
      wider page. Under 700 pt of page the day stands over its first row.
- [ ] **Step 2:** Opening as in Decisions. Only one row is open. The text of an open row can be marked with the mouse. Buttons
      in the row don't close it. VoiceOver: the row's value is Open or Closed, with an action for the other.
- [ ] **Step 3:** Try Again in a closed row, with the line that says where the sound goes; while it runs "Transcribing…" with a
      spinner. "Copied to the clipboard." after it, as today. A refusal (no key) is said in the row.
- [ ] **Step 4:** ⌘C (`onCopyCommand`), ⌫, Space, right-click as in the design. Delete asks; a row being transcribed can't be
      deleted.
- [ ] **Step 5:** Filter, open row and selection live in `MainWindow`. Rows are `Equatable`: opening one must not build the
      others.
- [ ] **Step 6: Commit** `git commit -m "Dictations are one page, rows open in place"`

---

### Task 6: Menus and words

**Files:** new `Views/Window/WindowCommands.swift`; `KleothApp.swift:114`, `MenuView.swift:369,588,590`,
`KleothPillUI/DictationPillController.swift:1198`, `AfterMeeting/AfterMeetingActionsView.swift:96`,
`app/Sources/pillsandbox/main.swift:456,514`, `Views/Settings/…` where it says History.

- [ ] **Step 1:** View menu: Meetings ⌘1, Dictations ⌘2, Screen Recordings ⌘3 through `show(_:)`, then `SidebarCommands()`
      (⌃⌘S). Check that this item goes through the same rule as the button. They exist while a window makes Kleoth a regular
      app, as Check for Updates today.
- [ ] **Step 2:** Words as in Texts. In the code `HistoryFullTextSearch` keeps its name.

```bash
git grep -nE '"[^"]*\b[Hh]istory\b[^"]*"' -- app/Sources Sources   # ids, log lines and keys only
```

- [ ] **Step 3: Commit** `git commit -m "Menus and names of the window"`

---

### Task 7: Lasting checks and pictures

**Files:** `DemoDirector.swift`, `DemoPage.swift`, `DemoPageChecks.swift`, `DemoCoverChecks.swift`, `DemoMeetingPictures.swift`,
new `DemoWindowChecks.swift`, `app/branding-src/demo/make-pages-data.ts`, `make-app-demos.sh`, `app/smoke-test.sh:10`.

- [ ] **Step 1: Data.** Three series of three and one of two, days with several meetings, tasks for you (open, ticked, 40 days
      old), a title of two lines, five people, nothing said, 30 dictations over four days with every kind of line, one without
      sound. The 600 for the timings were scratch data. Invented, as the others.
- [ ] **Step 2: What the scripts assume today**

| Place | Now | New |
|---|---|---|
| `DemoDirector.swift:236` | "Meeting History" | Kleoth |
| `:187`, `:662`, `:667`, `:670` and every `selectedMeetingID =` | counters and ids | `MainWindow.shared.show(_:)` |
| Sizes `:146-154` | meeting 920×600, viewer 1140×620, smoke 1000×680, still 1180×800 | 1180×780, 1320×680 (the viewer's side by side needs 760 of page), 1180×780, 1180×780 |
| Smoke pictures "History · …" | three | Meetings, Dictations, Screen recordings, Not transcribed; expects "Library" and today's "Lighthouse relaunch", "Tasks" |
| `pages`: `MeetingSidebarRow`, `HistorySidebarHeader`, `DictationDetailView` | drawn alone | the new row, header with a failed start, open and failed dictation |
| `DemoPage.lines()` | right of 0.3 of the window | right of the page's left edge |
| `DemoPage.list` | the first `NSTableView` | the one with our marker: the sidebar is a table too |
| `chooseList(_:)` | a segmented control | `enter(_:)`, and once a click in the sidebar |
| `DemoCoverChecks:342-356` | window titled as the meeting; Dictations shows its title | "Kleoth", hidden everywhere; the title bar clear only on a meeting |
| "further down on it", a click at y 420 | in the picture | above the picture's end: at 565 pt of page it is 318 high |
| Widths without the sidebar 620, 520, 460 | – | 860 and 760 |
| Header check x 20…270 | the old sidebar | from the list's edges |

- [ ] **Step 3: Script `window`**

| Check | Expected |
|---|---|
| Widths 1,440 to 760 in steps of 20 and in one step, back | columns as `WindowColumns`; the page at rest; Copy and "…" in the corner; the slim bar over the page |
| In a real SwiftUI `Window` below the desktop picture (the demo's own window has a fixed size): the sidebar's button at 860; ⌃⌘S; hidden by the user at 1,440; closed and opened again; the first opening at 960 | 1,000 wide; the same; stays hidden, header and bar in their places; still hidden; 1,180 once |
| Each of the seven links, window closed, on Dictations, with a search | section, row and page |
| Every row of Selection | as there |
| A title typed, then: a job starts, Return during the job, another row, another section, a link, the window closes, Esc | written; waits and is shown; written … ; not |
| ⌘-click three; ⌫; right-click | three; the newest; the menu's items |
| Filter on, off, nothing found; Not transcribed; a group | what `MeetingList` says; the counts beside the sidebar's |
| Transcribe All, Cancel; with a search; Transcribe with a held transcriber; several selected, one with a transcript | nothing; only the rows shown; each waits, then runs one by one; that one is left alone |
| A task ticked on the page | the filter loses the meeting |
| Dictations: click, again, a third time, another, ↓ ↓ and a click, Space, ⌘C, a filter, one deleted, back from Meetings | as in Task 5; a delete, a filter and a reload open nothing |
| Meetings to Dictations and back, a row far down | the row is in sight |
| Folder taken away, and back | the text; the same meeting open |
| 600 meetings | not in the script: measured by hand with scratch data |

- [x] **Step 4: See each check fail once** by undoing its fix:

| Undone | What failed |
|---|---|
| The split view watches one Bool only | 7 places in the real window: the list at 175 instead of 0 |
| Widened once | wider again at the next start |
| A title that can't be saved waits | 3 checks |
| A dictation opens by the click | 6 checks: the second click, ↓, Space, ⌘C, the filter |
| Transcribe leaves alone what has a transcript | 5 checks |

      The rules in KleothCore (tasks for you, columns, selection) had tests that failed first.

- [ ] **Step 5: Pictures**, light and dark, 1180×780 and 760×520: every row of States, a long title in the header, Russian
      titles, the strip, the open dictation, several selected. Once linked for 14.4.
- [ ] **Step 6: Run** `window`, `page`, `cover`, `pages`, `rating`, `meeting`, `viewer`, `still` under `caffeinate -d -u -i -s`,
      and look at every picture beside the mockups.
- [ ] **Step 7: Commit** `git commit -m "Checks and pictures of the window"`

---

### Task 8: Documents and full check

**Files:** `CHANGELOG.md`, `CLAUDE.md`, `README.md:69,122,123,197,229,394,397,447`, `docs/dictation.md:47-57`,
`docs/meetings.md:13,29`, `docs/after-meeting.md:47,97`, `docs/screen-recording.md:32`, `docs/RELEASING.md:47`,
`marketing/README.md:61`, `docs/plans/2026-12-23-redesign.md` (the places in the last table).

- [ ] **Step 1: Changelog**
  - Changed: "One window called Kleoth: a sidebar, the list, the page. ⌘1 to ⌘3 switch, ⌃⌘S hides the sidebar."
  - Changed: "Dictations are one page. A click opens a row in place."
  - Changed: "The transcript's kind and the size are no longer in the list. They are behind the info button."
  - Added: "The list shows the summary's first sentence and who was there."
  - Added: "A filter for meetings with tasks for you."
  - Added: "Not transcribed, with Transcribe All On-device. It says what is sent for the summaries, and asks first."
  - Added: "Repeating meetings in the sidebar. They need calendar access."
  - Fixed: "A title typed in the list while a transcription started was lost."
- [ ] **Step 2: `CLAUDE.md`**

| Place | Change |
|---|---|
| `Views/` in Architecture | `Views/Window/`, `MainWindow`; `Window/` in KleothCore |
| "History's search adds full text" | the list of the window; until stage 7 |
| Meetings MCP decision, "Settings → AI and Keys", "History's delete" | "the list" |
| Dictation retry: "History 'Try again in cloud / on device'" | Try Again in the row |
| Meeting covers: "rows 56 pt" | unchanged; tier badge and size aren't in the row |
| Call detection, Consent | unchanged |
| Gotcha "`onChange` never fires for the value a view mounts with … `HistoryRouting`" | `MainWindow.shared.show(_:)` |
| Gotchas, new | header item as wide as the list, or the slim bar stands over it; SwiftUI doesn't hide a sidebar for lack of room; a tap gesture on a `List` row stops its selection; list and rows `Equatable` |
| Data on disk | UserDefaults `dev.kleoth.window.listWidth`, `dev.kleoth.window.sidebarHidden` |
| Commands | the `window` script |
| State | one line |

- [ ] **Step 3: Tick off** "Where everything goes", "Links", "Selection" and "States" against the code and a picture.
- [ ] **Step 4: Full check**

```bash
D=$(mktemp -d)
swift build && swift test
swift build --package-path app && swift test --package-path app
KLEOTH_NO_INSTALL=1 KLEOTH_SMOKE_FRAMES="$D/smoke" bash app/make-app.sh release
bash app/pill-film-check.sh --quick
bun app/branding-src/demo/make-pages-data.ts "$D/data"
for S in window page cover pages rating; do
  KLEOTH_DEMO_SCRIPT=$S KLEOTH_DEMO_FRAMES="$D/$S" caffeinate -d -u -i -s bash app/branding-src/demo/make-app-demos.sh "$D/data"
done
git grep -nE 'HistoryRouting|HistoryScope|HistoryRequest|selectedMeetingID|Meeting History' -- app Sources Tests
```

      Expected: all pass; the last command prints nothing.
- [ ] **Step 5: Commit** `git commit -m "Docs: the window"`

---

### Task 9: Review and release

- [ ] Independent review of the branch against this page: Review Focus first, then Links and Selection. Fixes in KleothCore with
      a test that failed first.
- [ ] The owner looks at the pictures before the release.
- [ ] Merge when CI is green. Release by `docs/RELEASING.md` and install it on both Macs.
- [ ] Neither a test nor a picture covers these. Say so in the report: macOS 14 and 15; a real mouse on the divider; full screen
      and tiled windows; a saved frame of the old window on a real Mac; VoiceOver itself; a real calendar's series; Transcribe
      All with a real model over many hours of sound; the ⌘ keys from Settings.
- [ ] Give the user this list, and nothing longer:
      1. Open Kleoth, make the window small and wide, hide and show the sidebar.
      2. ⌘2, click a dictation, ↓, Space.
      3. Rename a meeting in the list.
      4. Click a finished meeting on the pill.
      5. Not transcribed: read what Transcribe All says, then Cancel.

---

## The owner's choices

| Choice | Planned | Instead |
|---|---|---|
| Opening the sidebar in a window under 1,000 pt | the window gets 1,000 pt wide | the button does nothing there; ⌘1 to ⌘3 still switch |
| README pictures and films | made again once, after stage 8 | new ones now and again after stage 8. Until then they show the old window |

## What differs from the approved design

The only list of departures. The builder keeps it true.

**The owner would notice**

| Approved | Now | Why |
|---|---|---|
| The sidebar hides under 1,000 pt | also: opening it there widens the window | There is no room: the page would be cut. |
| The list can be 420 pt wide | from 1,091 pt of window on | The page keeps its 440. |
| "Search everything ⌘K" in the list | today's search field | The panel is stage 7, as agreed. |
| The red strip has the title and opens the call page | "Recording", clock, Stop | Title and call page are stage 8. |
| Transcribe All N On-device | asks first and says what is sent | Its summaries go to the user's AI, and the automations run. |
| A click closes an open dictation | on its time or margin, Space, or a Close button; a click on its text marks text | The text of an open row can be selected. |
| – | the first opening after the update widens the window to 1,180, once | Else the sidebar, and with it Dictations, would be gone at the old 960. |
| Several selected: Transcribe On-device | asks first, leaves alone what has a transcript | It would be done and sent again. |
| "No matches" | says what was searched | One line says more. |
| Window opened: the newest | or what a link named | As today. |
| The header with a hidden sidebar has title, count and button | without the count, a long title is cut | 140 pt are left beside the window's buttons. |

**Only the builder would**

| Approved | Now | Why |
|---|---|---|
| Fall back to three columns | not used | Its toolbar begins over the list, and it is cut under 1,000 pt. |
| Header above the list | a toolbar item as wide as the list | Clicks there go to the toolbar only, and the slim bar needs the space before it. |
| Three history requests checked one by one | one call for all links | Nothing depends on which view is there. |
| Dictations "stays a `List`" with its selection | the highlight is ours | The system's covers day and margins in blue. |
| A row opens on a click | by the table's click action | A tap gesture takes the selection away. |
| SwiftUI's text field in the row | AppKit's | See Decisions. |
| – | a title that a job or a full disk refuses waits in memory, with its reason in the row | It was lost. |
