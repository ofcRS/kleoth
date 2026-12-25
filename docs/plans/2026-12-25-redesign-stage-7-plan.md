# Redesign stage 7: Find

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. One builder per task, one
> independent reviewer for the branch. Steps use checkboxes.

**Goal:** ⌘K finds in meetings, dictations and screen recordings. A found word opens the page at that word, marked. ⌘F finds on
the open page. The list's search field becomes the button for ⌘K, and nothing it finds today is lost.

**Architecture:** What is found, its order, what is chosen, which turn a hit is, what is marked and what comes next is pure code in
KleothCore with tests. The app has one serial worker for the index, one layer over the window, one bar in the page's toolbar.

**Tech stack:** Swift 6.4, SwiftUI, AppKit, NaturalLanguage, Swift Testing, bash, bun. No new dependency.

**Spec:** `docs/plans/2026-12-23-redesign.md`: §3, §4.1, §4.4, §4.6, §6.3, §8 stage 7, §9, §10. Mockups:
`.scratch/redesign/mock/d-mix-find.png`, `d-mix-find-dark.png`, `d-mix-find-opened.png`. Line numbers are for `9135f09` (0.14.0).

**Trial:** done, 2026-12-25, on copies of the app outside the repo with invented meetings, release builds. MacBook Air M1, 8 GB,
macOS 26.6.2, screen on and unlocked. The window was the demo's (`DemoPage`, an `NSPanel` below the desktop picture), not the
real SwiftUI `Window`: Task 4 checks that first. Another agent was building
during the screen runs, so their times are upper bounds.

**Not tried:** a locked screen, a real input method (composed text was set by code), VoiceOver, macOS 14 and 15, full screen, Reduce
Motion, the AppKit field inside the toolbar, computed heights for Russian text and at other column widths.

## Global Constraints

- macOS 14.4. No macOS 15 call without a way for 14.
- Small: what the design says and nothing more. No filters, no history of searches, no new index, no new cache format.
- What is typed is private: never logged, never in a crash message, never stored, never sent. Pictures and checks use invented words.
- `kleoth search` and the MCP server answer as before: the new options are off by default, and their tests don't change.
- Consent only in `RecordingController.start()`. Opening a hit never plays.
- The page's rules hold (CLAUDE.md, The meeting page): `MeetingPageScroll` alone moves the page; what changes often is its own object
  that the page doesn't watch; the transcript's blocks stay `Equatable` and in a plain `VStack`.
- Every text is in `Setup/WindowText.swift` or `MeetingText`, with a test. No emojis.
- The repo is public: invented names only. Never read `~/Kleoth`, the Keychain, `.env` or `config.json`. Never touch the installed
  app. No window is ordered to the front.
- A new KleothCore file is invisible to a warm app build until `rm -f app/.build/arm64-apple-macosx/debug/description.json`.
- `CHANGELOG.md` is edited in Task 9 only.

## Decisions

### The panel

**A view of ours on top of the window's frame view.** An `NSHostingView` added to `window.contentView.superview`, above the title
bar. It dims sidebar, list, page, toolbar and the window's three buttons alike, light and dark, at 1,180×780 and 760×520, and
follows the window's size. Added to the content view it is not seen at all (SwiftUI's own layers cover it), and a SwiftUI overlay
ends under the toolbar. macOS 26 wrote no warning.

- The host has `safeAreaRegions = []`, `sizingOptions = []`, takes the first click, and doesn't move the window.
- A click beside the panel closes it, also one on the dimmed toolbar or the window's buttons. That click does nothing else.
- In full screen the toolbar is in another window and stays bright. A known limit.
- Surface: `windowBackgroundColor`, corner 16, a hairline in `separatorColor`, a shadow. Without the hairline its edge is lost in
  dark. No glass: ours stays the pill and the Check that card.
- 720 pt wide or the window less 80; 56 pt from the top; the results scroll when they are higher than the window less 200.

**The field is AppKit's** (`FindField`, an `NSTextField`), for the panel and for the page's bar. SwiftUI's `@FocusState` did not get the
keys in the toolbar. `control(_:textView:doCommandBy:)` takes ↑ ↓ Return Esc and Tab.

- Text that an input method still composes (`hasMarkedText()`) isn't searched, and ↑ ↓ Return belong to the input method.
  Tried with "сло" and a marked "т": nothing was chosen or searched before it was committed.
- **Esc is never passed on.** With composed text it takes that away and the panel stays. Passed on, it reached the window
  and closed the trial's panel window. A real window would leave full screen.

**Who has the keys.** Opening remembers the first responder. Closing gives them back to it if it is still in the window. Else to the
list, else to the page (`MeetingPageModel.takeKeys`).

- A title that is being typed: `title.leave()` for the list's, and the page's saves when it loses the keys. Tried: the typed
  title was saved, no typed letter of the search got into it, and after Esc nobody had the keys, so the rule above is needed.
  A title that can't be saved stays in its field with its reason; after Esc its field has the keys.
- `KeyTaker` (`MeetingsList.swift:220`) takes the keys for a list that is read again. In the trial it took them from the open panel.
  It must not look while the panel is open, and a wish from that time is dropped.

**⌘K** opens, ⌘K again closes. From Settings it brings the main window. Off while a sheet or a question is on the window. A link
(`MainWindow.show`), ⌘1 to ⌘3 and closing the window close the panel. The words stay, selected, until the window closes: the
next ⌘K shows the last results again.

### What is found

| Group | At most | What | When |
|---|---|---|---|
| (nothing typed) Latest | 5 | the newest meetings | at once |
| Meetings | 4 | part of the title or of the date (`2026-01`), then titles with every word in any form | at once; the forms after the index |
| Said in meetings | 4, 2 of one meeting | transcript | index |
| Written in meetings | 2, 1 of one meeting | summary, overview, tasks, what each person said, people | index |
| Dictations | 2 | as the filter there: text, what was heard, app | at once |
| Screen recordings | 1 | as the field there: title, transcript | at once |
| Do | 1 | Record a Meeting, or Stop Recording while a meeting records | always, last |

"At once" = on every letter, from memory. "Index" = 250 ms after the last letter. An empty group isn't shown. Order inside a
group: the index's (more of what is rare, then newest); all others newest first. A meeting can be in several groups.

**Kinds.** `MeetingSearchOptions.kinds: Set<SearchRowKind>` (all by default) says which rows are hits and count for the order.
`needsEveryTerm` (false by default) leaves out a meeting that hasn't every word somewhere, of any kind. So "Ines budget" finds the
meeting where Ines is a guest and the budget was said, as today. A phrase counts only where its words stand together: the
vocabulary line alone isn't enough.

**One pass for all groups.** 1,000 invented one-hour meetings, warm:

| Words | Three searches | One pass | The first after launch |
|---|---|---|---|
| a rare one, in 137 meetings | 142 ms | 49 ms | 145 ms |
| two, in 77 | 151 ms | 52 ms | 56 ms |
| a phrase, in 77 | 133 ms | 44 ms | 45 ms |
| none | 120 ms | 39 ms | 40 ms |
| one that is in all 1,000 | 280 ms | 107 ms | 106 ms |
| three common ones | 468 ms | 210 to 224 ms | 214 ms |

Medians of nine (three searches: of four). About 35 ms of each is looking at the files' dates. Beside another agent's build one pass took
up to 275 ms. So `MeetingSearchIndex.search(_:groups:)` refreshes once and answers all groups.
Three calls would miss 0.3 s for common words. On screen the index's
groups come 250 ms later than that, since typing is waited out.

**Show All finds what the list's field finds today.** One button for the three meeting groups: "Show All 9 Meetings", on the first of
them. It closes the panel, opens Meetings and sets `MainWindow.search`. From there everything is today's code: the rows, the words
under them, selecting several. The number is `MeetingList.matching(…).count` with the folders that have every word, so it is
what the list then shows. Dictations and Screen recordings have their own "Show All 12", which fills the field there.

### What today's field does, and where it goes

| Today | After |
|---|---|
| Part of a title, part of a date, on every letter | Meetings in the panel; the list after Show All |
| Words in any form, `"a phrase"`, `prefix*`, Russian and English | the same query, in the panel and on the page |
| Words spread over title, people, summary and transcript | `needsEveryTerm`: the same meetings |
| The words around the hit under each row | the panel's rows; the list after Show All |
| Selecting several of the found, then Transcribe, Draw Covers, Trash | after Show All |
| Together with Only with Tasks for You | after Show All, as today |
| Inside Not transcribed, where Transcribe All takes only the found | Show All, then Not transcribed in the sidebar: "Found" stays on |
| Inside a repeating meeting | the same way |
| ✕ and Esc clear it | ✕ in the line "Found: launch". Opening and closing the panel leaves it |
| "Searching transcripts…", "No meeting has …" | in the list after Show All; in the panel "Nothing found for …" |
| The fields of Dictations and Screen recordings | unchanged |

One rule of stage 6 changes for this: the search is no longer cleared on the way between Meetings, Not transcribed and a repeating
meeting. The line "Found: launch" with ✕ is in all of them. Links and ⌘1 clear it, as does leaving for Dictations or Screen recordings.
The filter for tasks is cleared as before.

### The first time

**Nobody waits in the pool.** `MeetingSearchIndex` holds a lock while it reads the folders. Twelve typed letters during a first reading
held twelve threads of Swift's pool until it ended (8.6 s), and another job of the app started after 5.8 s. So one serial
`DispatchQueue` has the warming and the searches. Only the newest words wait; older ones are dropped before they start, or told to stop.

**What the user sees.** First reading of 1,000 one-hour meetings: 20 s (200: 4.4 s; 35 s beside another build). It starts when the
window opens, as today. Until then: Meetings, Dictations and Screen recordings answer at once, and in place of Said and Written
stands "Reading your meetings…". It goes on when the panel is closed. Nobody who updates sees it: the cache's format stays.

### Marks

**`SearchMarks`: a query and a text give ranges.** `SearchText.tokenRanges`, `Lemmatizer.indexForms` and `TermPlan.match`, the index's own
parts. On the trial's library its ranges were the index's in 4,316 of 4,316 hits, phrases and `ё` among them. An hour (427 turns,
54,000 characters): 10 ms, the first time 210 ms (macOS loads its dictionaries). It runs off the main thread, one `Lemmatizer` per
object, since that isn't thread-safe.

When no word on the page has the form, the typed text is looked for as it stands (case and `ё` ignored). So ⌘F "kick" marks "Kickoff",
and half a typed word marks something. One rule for the whole page: forms if there are any, else the text.

**Yellow behind the words, by `AttributedString.backgroundColor`.** It changes no height and no line break. Rounded marks as in the
mockup, drawn from `Text.LayoutKey`, cost 2 to 2.5 times as much. Per hour of transcript (800 turns, 32 blocks):

| 400 marks | Square | Rounded |
|---|---|---|
| all at once | 0.50 s | 1.09 s |
| one block a turn of the main loop | 1.49 s | 3.78 s |
| four blocks, 50 ms between | 0.74 s, longest turn 0.18 s | not tried |
| next match | 0.06 to 0.09 s | 0.06 to 0.10 s |

So: first the block with the current match, then the rest four at a time with 50 ms between, nearest first. Taking them away: the
same way. Three hours (2,400 turns): four at a time takes 4.4 s with two turns of the main loop of 1.7 and 1.9 s, the next match 0.13 s. A known limit.

The current match is orange, the others yellow; both with black text in light and dark, contrast at least 7. Colours in `KleothPalette`.

**A long turn.** Scrolling to a turn's first line left a word in a turn of 5,200 characters off the screen. In a turn of more than 400
characters the current match gets a place of its own from `Text.LayoutKey` (macOS 14), and the page scrolls to that. Tried:
the word is a third down the page. Only for the current turn: it costs one more layout, 0.10 s instead of 0.06 s.

### Opening at the word

**Blocks from the top are too slow.** Time from the click until the word is on screen:

| Word at | Today's order | The word's block first |
|---|---|---|
| an hour, middle | 1.9 s | 0.70 s |
| an hour, last minute | 3.5 to 4.5 s | 0.64 s |
| three hours, middle | 6.9 s | 1.1 s |
| three hours, last minute | 21.6 s | 1.0 s |

**The word's block first, with places held for the others.** When a turn is wanted whose block isn't drawn, every undrawn block gets
an empty place as high as its text will be. The wanted block and its neighbours are drawn, the page goes there, then the rest is
drawn from the top. Heights come from `NSString.boundingRect`: 55 ms an hour, 165 ms for three hours, off the main thread, once per width.

- In the trial every height was right to the point and the word didn't move. With each of them made 7 pt wrong on purpose, the page
  was put right before each frame (`BeforeCommit`) and the word stayed; only at the page's very end it moved by 14 pt.
- `MeetingPageScroll` does it: one more marker, `held`, on the wanted turn. It moves the offset by as much as the marker moved.
- Without a wanted turn nothing changes: blocks from the top, no places. The whole transcript takes as long as today
  (about 4 s an hour).
- Scrolling by hand ends the hold. The marker then stays where the reader is: at the first turn on screen.
- The player's following uses it too, instead of `wanted` in `MeetingDetailView.swift:34,169-180`.

**Which turn.** Of the turns with a match: that speaker, then the nearest time. The index keeps two decimals, so a time is the
same within 0.01 s. Two with one time: the speaker's, then the one with more of the words, then the first. No time: that speaker's first with a
match. Speaker renamed meanwhile, so nobody has that name: the time alone. No turn with a match (transcribed again since): the first
match on the page, or the page as usual with "Not found" in the bar.

**The page** opens with the bar "launch · 3 of 7", the current match a third down, the player at that turn's second and **not playing**
(`MeetingPlayer.seek`). A sound that is already playing in another meeting stops, as with any other page. The list shows
the row and has the keys. Its filter is cleared only when it hides the row.

A hit in the summary, a task, the overview or a highlight opens at that mark. One in Meetings or in people opens the page as usual,
without a bar. A dictation opens its row, in sight. A screen recording is selected.

### The page's bar

**In the toolbar, in the slim bar's place** (`MeetingBarItem`), while finding. The item stays the same one, so the toolbar isn't built again.
Its width is `bar.maxWidth`, at most 340: tried from 760 to 1,180 pt, nothing went behind a », also with the cover under it.
A surface of its own (`controlBackgroundColor`, hairline, capsule), since it can lie on a cover.

- Field, "3 of 7", ↑ ↓, ✕. In the field Return is next, ⇧Return previous. ⌘G and ⇧⌘G anywhere in the window. They go around at the ends.
- Order: as on the page. Title, summary, tasks, checks, overview, what each person said, transcript.
- The first current match for ⌘F: the first one below the top of the screen. For a hit: the hit.
- A match in the hidden part of the overview opens it (`Show All`). `isWhole` moves from the view to the page.
- ⌘F with the bar open selects its words. It starts with the words of the page's last search, else of "Found", else empty.
- ⌘F is off without one meeting's page: in Dictations, Screen recordings, with several selected.
- Another meeting ends it. A page that is read again (a summary came, names changed) searches again and keeps the current match, or the
  nearest one.
- Following the player and finding don't fight: next, previous and opening at a word end the following.

### Esc

One press, one thing, in this order:

1. Composed text of an input method.
2. The panel.
3. The field with the keys: a title goes back to what it was, the page's bar closes.
4. The page's bar, when list or page has the keys.
5. Nothing. The selection and "Found" stay.

### During a recording

Everything works. Do says Stop Recording, and Return on it stops the meeting (`RecordingController.stop()`). While one is starting or being
saved, Do isn't there. A screen recording isn't stopped here: its Stop is in the pill and the menu bar.

**Return never starts a recording by accident.** With words typed, a "Do" row is never chosen by itself. With nothing found, or before
the first answer, nothing is chosen and Return does nothing. ↓ or a click chooses it.

### Late answers, and what changes meanwhile

- Each answer has the words it is for. One for other words is dropped. The index's rows for the words before stay until the next answer, so
  the panel doesn't blink. They are never chosen by themselves: Return can't open a hit of older words, unless ↑ ↓ went to it.
  An empty field takes them away at once.
- What was chosen stays chosen by its id. If the user hasn't moved, the first row is.
- The list of meetings changes (a rename, one deleted, a new one): rows of meetings that are gone go at once, titles are the new
  ones, and the same words are searched again. The chosen one gone: the next one.
- A meeting whose folder went without the app knowing: its row goes, the panel stays open, the list is read again.
- The index hears of a deleted meeting as today (`forget`).

### VoiceOver

The field keeps the focus. The chosen row is said through `NSAccessibility.post(.announcementRequested)`: group, words, meeting, day, who, time.
The number of rows is said after an answer: "7 results". The host says it is modal, so the window behind isn't read. Rows are
buttons with the same label. The bar's count is said after next and previous: "3 of 7", then the line with the match.

### macOS 14 and 15

Same code. The panel has no glass anywhere, `Text.LayoutKey` and `safeAreaRegions` are there from 14 and 13.3, `sharedBackgroundVisibility` is already
behind `#available`. The frame view exists there too. None of it was run on 14 or 15.

## States

| Panel | Shows | The line at the bottom |
|---|---|---|
| Nothing typed | Latest, Do | Return opens the meeting |
| Nothing typed, no meetings | Do | – |
| Typed, answer on its way | Meetings, Dictations, Screen recordings; the rows of the last answer | for the chosen row |
| Typed, first reading | the same, and "Reading your meetings…" with a spinner | for the chosen row |
| Found | the groups | for the chosen row |
| Nothing found | "Nothing found for “launch”.", Do | – |
| Only spaces, or signs without a letter or digit | as nothing typed | Return opens the meeting |
| Folder unreadable | the list's text for it; Dictations, Do | for the chosen row |
| Settings unreadable | the last known folder, as the list | for the chosen row |

| Bar | Shows |
|---|---|
| Empty field | no count, ↑ ↓ off |
| Marks | "3 of 7" |
| None | "Not found", ↑ ↓ off |
| Transcript still being read | the count of what is there; the rest is added, the current one stays |

## Texts

`WindowText`, all within the lengths of design §3.2:

| Name | Text |
|---|---|
| `searchEverything` | Search everything |
| `latest`, `said`, `written`, `actions` | Latest · Said in meetings · Written in meetings · Do |
| `recordMeeting`, `stopRecording` | Record a Meeting · Stop Recording |
| `showAllMeetings(9)`, `showAll(12)` | Show All 9 Meetings · Show All 12 |
| `nothingFound("launch")` | Nothing found for “launch”. |
| `readingMeetings` | Reading your meetings… |
| `found("launch")` | Found: launch |
| `returnOpens(kind)` | Return opens the meeting · … opens it at these words · … opens the dictation · … opens the recording · … starts the recording · … stops the recording |
| `panelKeys` | ↑ ↓ to move, Esc to close |

`MeetingText`: `findOnPage` "Find in this meeting", `notFound` "Not found", `match(3, of: 7)` "3 of 7", `nextMatch`, `previousMatch`, `closeFind`, and for a
title that wasn't used: `titleChangedElsewhere(kept)` "It was renamed “Harbour weekly” elsewhere. That name was kept."

Menu Edit: Find Everything… ⌘K, Find in Meeting… ⌘F, Find Next ⌘G, Find Previous ⇧⌘G.

## Where everything goes

| Part | File |
|---|---|
| Kinds, one pass | `Library/Search/MeetingSearch.swift` |
| Ranges | `Library/Search/SearchMarks.swift` (new) |
| Panel: groups, choice, late answers | `Window/FindPanelState.swift` (new) |
| Page: places, order, next, blocks, the hit's turn | `Page/PageFind.swift` (new) |
| Undrawn blocks: order | `Page/TranscriptBlocks.swift` |
| Worker | `app/…/Views/Window/MeetingFinder.swift` (from `Views/HistoryFullTextSearch.swift`) |
| Panel, field | `app/…/Views/Window/FindPanel.swift`, `FindField.swift` (new) |
| Bar, marks, heights | `app/…/Views/Meeting/MeetingFindBar.swift`, `MarkedText.swift` (new) |

## Known limits

- In full screen the toolbar isn't dimmed. Not seen in the trial, which can't go full screen without the user's screen.
- The index finds whole words: "kick" finds "Kickoff" under Meetings and, when nothing else is on the page, with ⌘F.
- A transcript of three hours stops the window for up to 2 s while it is marked, and for longer while it is drawn (today too).
- No partial answers during the first reading.
- A title changed on another Mac while a job runs on the meeting here is replaced by the one typed here.
- Names of speakers and the line of facts aren't marked.
- The panel can't be opened from another app. Links and the menu bar stay as they are.

## Review Focus

1. Nothing today's field finds is lost: the table above, row by row, with a test for each that can have one.
2. Return on an empty answer never starts a recording. A late answer never changes what Return opens.
3. The typed title is saved or kept in every way out of it through ⌘K, and no letter goes to the wrong field.
4. `kleoth search` and MCP give the same bytes as before.
5. The held page: a hit at the end of a long meeting, scrolled at once by hand, the window resized while places are held, the player
   following into an undrawn block.
6. No search words in any log, `help`, defaults or accessibility identifier.
7. Every block that didn't change isn't drawn again when the current match moves.

---

### Task 1: One pass over the index (core)

**Files:** `MeetingSearch.swift`, `Tests/KleothCoreTests/MeetingSearchTests.swift`.

```swift
public struct MeetingSearchOptions {                    // + today's four
    public var kinds = Set(SearchRowKind.allCases)      // rows that are hits and count for the order
    public var needsEveryTerm = false
}
public struct MeetingSearchGroups: Sendable {
    public var groups: [MeetingSearchResponse]          // as asked
    public var withEveryTerm: Set<String>               // folders, whatever the kind
}
extension MeetingSearchIndex {
    public func search(_ text: String, groups: [MeetingSearchOptions], progress: …, shouldStop: …) -> MeetingSearchGroups?   // nil: stopped
}
```

- [ ] **Step 1: Failing tests.** A small library on disk, as the file has. `kinds: [.transcript]` gives only transcript hits, also when
      the title has the word. A meeting with one word in the title and one said: found with `needsEveryTerm` in `.transcript`, its hit is
      the said one. The same for a phrase whose words stand apart: not found. Two groups in one call equal two calls. `matchedTerms`
      counts every kind. Default options: results, scores and order equal to the old ones on the same library (write the expected
      values down before the change). Limit 4 with 2 hits a meeting. Stopped: nil.
- [ ] **Step 2: Run** `swift test --filter MeetingSearchTests` — expected: does not compile, then red.
- [ ] **Step 3: Build.** `search(_:options:)` becomes the call with one group. `score` marks every matched row, then counts frequency and rows only
      for `kinds`. `withEveryTerm` comes from the rows, never from the vocabulary alone.
- [ ] **Step 4: Run** all core and CLI tests. Expected: pass, `MeetingsMCPTests` and `KleothCLITests` unchanged.
- [ ] **Step 5: Commit** `git commit -m "Search: kinds, and several groups in one pass"`

### Task 2: Marks and the page's matches (core)

**Files:** `SearchMarks.swift`, `PageFind.swift`, `TranscriptBlocks.swift`, tests `SearchMarksTests.swift`, `PageFindTests.swift`, `TranscriptBlocksTests.swift`.

```swift
public final class SearchMarks {                        // not thread-safe, like its Lemmatizer
    public init(_ query: String)
    public func words(in text: String) -> [Range<Int>]  // UTF-16, in any form
    public func text(in text: String) -> [Range<Int>]   // as typed; case and ё ignored
}
public struct PageFind: Sendable, Equatable {
    public enum Place: Hashable, Sendable { case title, summary, task(Int), check(Int), overview, said(person: Int, line: Int), turn(Int) }
    public struct Match: Hashable, Sendable { public var place: Place; public var range: Range<Int> }
    public struct Hit: Sendable, Equatable { public var kind: SearchRowKind; public var speaker: String?; public var start: Double?; public var words: String }
    public let matches: [Match]                         // in the page's order
    public private(set) var current: Int?
    public init(_ query: String, on page: [(place: Place, text: String, speaker: String?, start: Double?)], marks: SearchMarks, hit: Hit?, after: Match?)
    public mutating func step(_ by: Int)                // around at the ends
    public func marks(at place: Place) -> [Mark]        // ranges, and which is the current one
    public func blocks(nearest: Int) -> [[Int]]         // four at a time, the current one's first
}
extension TranscriptBlocks { public func order(first turn: Int, drawn: Set<Int>) -> [Int] }
```

- [ ] **Step 1: Failing tests, marks.** слот finds слоты, слота, слотов; "launch" finds launches and Launched as the index does; ёлка finds
      елки; "бюджет запуска" in quotes finds "бюджета запуска" as one range and not the words apart; из-за and CI/CD as one; `deplo*`; a
      capital that is a name; a word with an emoji before it (UTF-16 offsets); two terms on one word give one range. For a list of
      queries and texts: the ranges equal those of `MeetingSearchHit.matches` from a real index over the same texts.
      "kick" has no word range in "Kickoff" and one text range; "елк" in "Ёлка".
- [ ] **Step 2: Failing tests, page.** The order; around both ends; forms anywhere on the page switch the text rule off everywhere; nothing found:
      `current` nil. The hit's turn: rounded time; two turns with one time, by speaker, then by more of the words; no time; a
      renamed speaker; a turn nearer in time without a match isn't taken; no match in the transcript. A page read again with one
      turn more keeps the current match. Blocks: first the current one's, each once, four at a time. `order`: wanted, next, before, then
      from the top; drawn ones left out; first and last block.
- [ ] **Step 3: Build, run, commit** `git commit -m "Find on a page: marks, order, the turn of a hit"`

### Task 3: The panel's rules and texts (core)

**Files:** `FindPanelState.swift`, `DictationListing.swift`, `ScreenRecording/ScreenRecordingListing.swift` (new: the match from
`ScreenRecordingsPage.swift:80`), `MeetingList.swift`, `WindowText.swift`, `MeetingText.swift`, `Storage/MeetingStore.swift:304`, their tests.

```swift
public struct FindPanelState: Sendable, Equatable {
    public enum Group: CaseIterable { case latest, meetings, said, written, dictations, recordings, actions }
    public struct Row: Identifiable { public var id: String; public var group: Group; public var target: Target; … }
    public enum Target { case meeting(String), hit(String, PageFind.Hit), dictation(String), recording(String), record, stop }
    public private(set) var query: String, groups: [(Group, [Row], showAll: Int?)], chosen: Row.ID?
    public mutating func type(_ text: String, facts: Facts) -> Bool      // true: ask the index
    public mutating func answer(_ result: MeetingSearchGroups, for query: String, facts: Facts)
    public mutating func changed(_ facts: Facts)                         // meetings gone, renamed; recording began or ended
    public mutating func move(_ by: Int)
    public var spoken: String?
}
```

- [ ] **Step 1: Failing tests.** Order and limits of the groups; two hits of one meeting at most; a title found by part and by form is there
      once; an answer for older words changes nothing; the choice stays by id when rows come above it; not moved: the first; nothing
      found: nothing chosen, also with Do there; ↓ from there chooses Do; ends don't go around; a meeting gone takes its rows, the
      choice goes to the next; a rename changes the row; Do while recording, starting, saving; "Show All" counts what the list then
      shows (the same fixture through `MeetingList.matching`); spaces only.
- [ ] **Step 2: Failing tests, texts:** every line at most 14 words, no line ends without its stop where it is a sentence, one test for all.
      `renameMeeting(in:to:ifStill:)`: another title in the file: nothing is written and that title comes back, under the store's lock.
- [ ] **Step 3: Build, run, commit** `git commit -m "Find panel: groups, choice, texts"`

### Task 4: The panel (app)

**Files:** `MeetingFinder.swift`, `FindPanel.swift`, `FindField.swift`, `MainWindow.swift`, `MainWindowView.swift`, `MeetingsList.swift:213-227`, `WindowCommands.swift`,
`WindowQuestions.swift`, `RecordingController.swift:1941`.

- [ ] **Step 1: In the real window first.** In the `window` script (a SwiftUI `Window`): the layer covers the toolbar, the field has the keys,
      ↑ ↓ Return Esc work, Esc gives the keys back. If AppKit or SwiftUI take the view out or cover it, stop and report before the rest.
- [ ] **Step 2: Worker.** One serial queue; `warm`, `search`, `forget`; `@Published isReading`. Only the newest words wait. Demo cache as today.
- [ ] **Step 3: Panel.** Field, groups, rows (time, words with the match marked, meeting, day and people), Show All, the bottom line. Rows aren't
      buttons that take the keys. The chosen row is kept in sight.
- [ ] **Step 4: Opening and closing** as in Decisions: keys, titles, `KeyTaker`, sheets, links, a closed window. `MainWindow.Target` gets
      `.hit(meeting, PageFind.Hit, query)` and `.dictation(id)`.
- [ ] **Step 5: Menu.** `CommandGroup(after: .textEditing)`. Check that ⌘K, ⌘F and ⌘G are free in the app, and that they work before the menu
      was opened once.
- [ ] **Step 6: Commit** `git commit -m "Find panel: ⌘K"`

### Task 5: The list (app)

**Files:** `MainWindowView.swift:135-160,188-200`, `MainWindow.swift:94-150`, `WindowPieces.swift:116`, `ScreenRecordingsPage.swift`.

- [ ] **Step 1:** The field becomes a button of the same size, "Search everything" with ⌘K at its right. `WindowSearchField` stays for Screen recordings.
- [ ] **Step 2:** "Found: launch" with ✕ under it, in the three lists of meetings, while `search` isn't empty. ✕ gives the keys to the list.
- [ ] **Step 3:** `enter(_:)` keeps `search` between lists of meetings and clears it on links, ⌘1 and other sections.
- [ ] **Step 4: Commit** `git commit -m "The list's field opens Find, and shows what was found"`

### Task 6: Marks and opening at the word (app)

**Files:** `MeetingFindBar.swift`, `MarkedText.swift`, `MeetingPageBar.swift`, `MeetingTranscriptSection.swift`, `MeetingPageScroll.swift`, `MeetingDetailView.swift`,
`MeetingTextSections.swift`, `MeetingTasksSection.swift`, `MeetingStateCards.swift` (checks), `MeetingPageHeader.swift`, `KleothPalette`.

- [ ] **Step 1: Places.** `TranscriptDrawing` knows which blocks are drawn, not how many. `go(to: turn)` holds places for the undrawn ones and
      changes the order. Heights by the real column width, off the main thread; new ones when the width changes. The marker `held` in
      `MeetingPageScroll`, set right in `BeforeCommit`, before its own observer. `show(_:)` and `showWanted` use it.
- [ ] **Step 2: Marks.** `MeetingFindModel`, an object of its own that the page doesn't watch. `PlayingBlock` hands a block only its own marks; `==`
      compares them. Texts outside the transcript use `MarkedText`, each watching the model.
- [ ] **Step 3: Bar** in `MeetingBarItem`, with `FindField`.
- [ ] **Step 4: Opening a hit**: wait for the transcript, `PageFind` with the hit, `go(to:)`, `seek`, no play. A meeting that is already open does the
      same without a new page.
- [ ] **Step 5: Measure** in the `page` script with a run loop observer: turns of the main loop over 50 ms while marking, next, opening.
      Compare with the tables above; more than half as much again: stop and find out why.
- [ ] **Step 6: Commit** `git commit -m "Find in a meeting: marks, ⌘F, opening at the word"`

### Task 7: Left over from stage 6

- [ ] **Step 1: A waiting title is compared.** `WaitingTitle` gets `was`, the title when the editing began (`MeetingTitleEditor.saved`); `keepTitle(_:was:for:reason:)`.
      `writeWaitingTitle` (`RecordingController.swift:2084`) calls `renameMeeting(in:to:ifStill: was)`. Another title in the file: that one is
      kept, the waiting one is dropped, the status line says `titleChangedElsewhere`. The same title in both: written, nothing said.
      **Kleoth's own job isn't "elsewhere":** a summary may give a meeting its title while the user's waits. So when a job on the
      meeting ends (`unmarkProcessing`, :2374) and at a quit during one, `was` first becomes the title the job left in the file; the
      user's then replaces it, as today. A field opened again takes `was` with the text, so leaving it a second time still compares
      with the first. Return in that field writes without comparing: the user sees the title and wants it.
- [ ] **Step 2: Transcribe on another selection.** `WindowQuestions.transcribe` keeps what the question will be about. A click on other meetings while the
      AI's status loads replaces it; one question comes, about the newest click. A question that is already shown stays.
- [ ] **Step 3: A window as a control for the glass.** `DemoCoverChecks.swift:368-390`. A bare toolbar window (one button, a black or white page)
      gets the same change at the same time. The page's glass doesn't follow in 40 s and the control's doesn't either: the line says "not
      checked", and the script ends with "4 not checked". The control's does: a failure. The contrast check stays as it is, also
      when the glass was not checked. In the trial the control followed in 15 of 16 changes on an unlocked screen, in 0.07 to
      0.73 s; once not within 10 s. On a locked screen it was not tried.
- [ ] **Step 4: Checks.** `window` script: a title kept, the folder's file renamed by `MeetingStore`, the folder back: the file's title stays; without that
      rename the kept one is written. A title typed while a summary gives the meeting another: the typed one stays. Two selections clicked while the status is held: one question, the second selection. Core:
      Task 3's test.
- [ ] **Step 5: Commit** each on its own.

### Task 8: Lasting checks and pictures

- [ ] **Step 1: `window` script** (real window). ⌘K by its key; typing in Russian with composed text; ↑ ↓ Return Esc; the words stay for the next ⌘K;
      a click beside; the panel over Dictations; ⌘K with a sheet: nothing. A title in the list and one on the page: saved, no letter in it,
      the keys afterwards. A list read again leaves the panel its keys. Return with nothing found starts nothing. A slow worker (the script
      holds it): an older answer changes nothing. A meeting deleted, renamed. Show All: count, rows and snippets equal to those of the old
      field for ten queries (part of a title, a date, a form, two words apart, a phrase, a prefix, with the filter, in Not
      transcribed, in a repeating meeting, nothing). ✕. While recording: Stop Recording is there.
- [ ] **Step 2: `page` script.** A hit in minute 58: on screen within 2 s, marked, the player there and silent. The word doesn't move while the rest is
      drawn, also with heights made wrong and with the window made narrower. Scrolled by hand meanwhile: not pulled back. ⌘F: count, around the
      ends, ⌘G, Esc, the overview opened, a long turn, a page read again. No block drawn again that didn't change.
- [ ] **Step 3: Pictures** in `pages`: the panel empty, found, nothing found, reading, while recording; the bar over a cover, over the slim bar, at 760; the
      list with "Found". Light and dark.
- [ ] **Step 4: Time.** `app/branding-src/demo/make-search-library.ts <dir> [count]`: invented one-hour meetings (the trial's generator). A test that runs only with
      `KLEOTH_SEARCH_LIBRARY=<dir>`: warm, each of the queries above under 0.3 s in one pass, median of nine.
- [ ] **Step 5: Commit** `git commit -m "Checks and pictures for Find"`

### Task 9: Documents and full check

- [ ] **Step 1: Changelog**
  - Added: "⌘K finds in meetings, dictations and screen recordings. A found word opens the page at that word."
  - Added: "⌘F finds on a meeting's page, ⌘G goes to the next."
  - Changed: "The list's search field opens ⌘K. Show All there filters the list as the field did."
  - Fixed: "A long meeting opens at a far turn at once."
  - Fixed: "A title that waited for a missing disk no longer replaces a newer one."
  - Fixed: "Transcribe on another selection was ignored while the AI's status loaded."
- [ ] **Step 2: `CLAUDE.md`**

| Place | Change |
|---|---|
| Architecture, KleothCore | `SearchMarks`, `PageFind`, `FindPanelState`, `ScreenRecordingListing` |
| Architecture, KleothApp | `Views/HistoryFullTextSearch` → `Views/Window/MeetingFinder`; `FindPanel`, `FindField`, `MeetingFindBar` |
| Decision "The window" | the search is kept between lists of meetings; it is set by Show All |
| Decision "The meeting page" | the word's block first with places held; marks; the bar in the slim bar's place |
| Decision "Meetings MCP + search", "its search adds full text … 250 ms after typing" | kinds and groups in one pass; one serial worker |
| Decision, new: "Find" | where the layer is, Esc never passed on, Return never records by itself, words never logged |
| Gotchas, new | SwiftUI's focus doesn't reach a field in the toolbar; a layer over the toolbar has to be in the frame view; `KeyTaker` |
| "`page` … (screen on)" in Commands | "not checked" on a locked screen; before a release one run without it |
| Tests' numbers, State | update |

- [ ] **Step 3:** `README.md:69,123,394-399`, `docs/meetings.md`, the design's places from the last table.
- [ ] **Step 4: Tick off** States, Texts and "What today's field does" against the code and a picture.
- [ ] **Step 5: Full check** on an unlocked screen

```bash
D=$(mktemp -d)
swift build && swift test
swift build --package-path app && swift test --package-path app
KLEOTH_NO_INSTALL=1 KLEOTH_SMOKE_FRAMES="$D/smoke" bash app/make-app.sh release
bash app/pill-film-check.sh --quick
bun app/branding-src/demo/make-pages-data.ts "$D/data"
for S in window page cover pages rating settings; do
  KLEOTH_DEMO_SCRIPT=$S KLEOTH_DEMO_FRAMES="$D/$S" caffeinate -d -u -i -s bash app/branding-src/demo/make-app-demos.sh "$D/data"
done
bun app/branding-src/demo/make-search-library.ts "$D/library" 1000
KLEOTH_SEARCH_LIBRARY="$D/library" swift test -c release --filter MeetingSearchSpeedTests
git grep -n 'HistoryFullTextSearch' -- app Sources Tests
```

      Expected: all pass, `page` with nothing "not checked"; the last command prints nothing.
- [ ] **Step 6: Commit** `git commit -m "Docs: Find"`

### Task 10: Review and release

- [ ] Independent review of the branch against this page, Review Focus first. Fixes in KleothCore with a test that failed first.
- [ ] The owner looks at the pictures before the release.
- [ ] Merge when CI is green. Release by `docs/RELEASING.md`, install on both Macs.
- [ ] For the user, five things: ⌘K and type something said last week, Return; ⌘G and Esc there; type in Russian with the usual
      keyboard; Show All, then ✕; ⌘K in full screen.

## The owner's choices

| Choice | Planned | Instead |
|---|---|---|
| The marks' shape | square corners | rounded as in the mockup: marking an hour takes 2 to 2.5 times as long |
| Show All for meetings | one button for all three groups, shows what the old field found | one a group, each with only its own hits; the old field's result would be nowhere |
| "Found" in the sidebar's lists | stays when you go to Not transcribed or a repeating meeting | cleared there, as since 0.14.0; then Transcribe All can't be narrowed |

## What differs from the approved design

The only list of departures. The builder keeps it true.

**The owner would notice**

| Approved | Now | Why |
|---|---|---|
| Show All on each group | one for the three meeting groups, one each for the other two | Today's field finds words spread over title, summary and speech. |
| Two filters at once are not possible | "Found" and the tasks filter work together | They do today; nothing to build. |
| Meetings: part of a title or date | also titles that have the word in another form | Today's field finds them. |
| Rounded marks (mockup) | square corners | See above. |
| Return does what the chosen row says | nothing is chosen when nothing is found | Else Return would start a recording. |
| – | the words stay for the next ⌘K until the window closes | The first hit is often not the one. |
| Do always there | not while a meeting starts or is saved | Neither would work. |
| ⌘F marks words as the index | the typed text when no word has the form | "kick" would find nothing on a page with "Kickoff". |

**Only the builder would**

| Approved | Now | Why |
|---|---|---|
| A search by kinds | one call answers several sets of kinds | Three calls miss 0.3 s. |
| A layer in the same window | in the window's frame view | Elsewhere the toolbar covers it. |
| Marks every match | a few blocks at a time, the current one's first | All at once stops the window for 0.5 s. |
| The page opens at the word | places are held for undrawn blocks | From the top it took up to 21 s in three hours. |
| – | a serial worker for the index | Typing during the first reading held the app's threads. |
