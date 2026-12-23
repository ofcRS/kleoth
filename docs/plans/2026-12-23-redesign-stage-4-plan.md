# Redesign stage 4: The meeting page

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. One builder per task, one
> independent reviewer for the branch. Steps use checkboxes.

**Goal:** A meeting opens as one readable page: summary, tasks that can be ticked, transcript that plays from a click, a
player at the bottom, and two buttons for the rest.

**Architecture:** Ticks, Add to Reminders, what a new summary sets off, what a page loads, which turn is playing, which
commands are on and every text are pure code in KleothCore with tests. The app gets one file per part of the page under
`Views/Meeting/`; `MeetingDetailView` only loads and puts them in order. Pictures of every state come from the `pages`
script.

**Tech stack:** Swift 6.4, SwiftUI, AVAudioEngine, EventKit, Swift Testing, bash, bun. No new dependency.

**Spec:** `docs/plans/2026-12-23-redesign.md`: §4.2, §5.1, §8 stage 4, the keys in §4.1, the rating in §4.3, §3.1 to §3.3,
§6.1, §7. Mockup: `.scratch/redesign/mock/d-mix.html`, `d-mix-no-cover.png`. Line numbers are for `8e395ae` (0.10.0).
Branch from `main` after stage 3 (`feature/redesign-3-settings`) is merged.

**† = stage 3 changes this file too.** Its line numbers here are old: look them up again, and read what stage 3 made of it.

## Global Constraints

- macOS 14.4 for the app, 13 for KleothCore and the `kleoth` tool. `ScrollPosition` and other macOS 15 calls are out.
- The app is complete after this stage. Nothing points at ⌘K, a sidebar, a task filter or a call page. The window is still
  "Meeting History". `MeetingDetailView(meeting:)` keeps its name and works in today's window from 440 pt up.
- The picture is stage 5's: the band, its size, `CoverHeroGeometry`, parallax and Quick Look are not touched.
- A caption: at most 14 words. If something leaves the Mac: at most 30, naming what goes and to whom. Every text is in
  `Setup/MeetingText.swift` or `Setup/SettingsText.swift`, with a test. Names of buttons and sections may stay in the view.
- Page title 22 bold, summary 15/22, section title 15 semibold, body 13, small 12. Nothing under 11. Column at most 680 pt,
  side padding 32. Undecorated: lines between sections, no cards except for a state.
- Our own glass: the player only, behind `if #available(macOS 26, *)`. Else `.regularMaterial`.
- Money only in Settings. No task, name, title or answer in a log. Nothing new leaves the Mac except `done` to an AI app
  that already reads the tasks. No emojis.
- The transcript stays a plain `VStack`, never lazy: stage 5 and 7 need exact offsets.
- AVFoundation calls that can raise (`connect`) go through `catchingObjCExceptions`.
- The repo is public: tests, fixtures and pictures use invented names only. Never read `~/Kleoth`, the Keychain, `.env` or
  `config.json`. Never touch the installed app. No UI scripting. No window is ordered to the front.
- A new KleothCore file is invisible to a warm app build until
  `rm -f app/.build/arm64-apple-macosx/debug/description.json`.
- `CHANGELOG.md` is edited in Task 10 only.

## Decisions

**Loading.** The small files (meta, summary, speakers, Check that, ticks) are read at once when the page opens, as today, so
nothing jumps. Only the transcript is read in the background; its title is there at once. Each part is read by itself, so one
broken file no longer hides the other (today one `do` reads both, `MeetingDetailView.swift:704`).

**Reloading.** `contentRevision` counts changes of every meeting and every cover (`RecordingController.swift:3070-3074`). A
transcript equal to the shown one changes nothing on the page. A changed one keeps the number of blocks already drawn, so the
page doesn't shrink under the reader.

**Long meetings.** The transcript is drawn after the rest of the page, 100 turns per turn of the main loop, always. So a
three-hour meeting never blocks the window for its whole length, and what is above never moves. Task 0 measures and may change
the 100, nothing else. The player's clock is an object of its own, watched only by the player bar. The transcript hears only
that another turn is playing, and only the blocks that lose or get the tint are drawn again.

**Following.** A click on a time plays from there and follows. Scrolling by hand (trackpad, wheel, scroller, Page Up and
Down, Home, End, arrows) stops it, the next click on a time starts it again. Play alone follows only when the transcript is on
screen: otherwise Play at the top of the page would throw the reader out of the summary. The turn's first line goes to about
a third of the height. A turn not drawn yet: the blocks up to it are drawn first. With Reduce Motion the page jumps instead of
gliding. The tint stays while paused, and goes at the start.

**What a new summary sets off.** Every way to a new summary sends the transcript, the meeting's title and people's names to the
AI, with personal context on also that (`Summarizer.swift:568`, `RecordingController.swift:977`). It then starts the automatic
cover, if the meeting has neither a picture nor a `cover.json`, and the automations: those that are ready and never ran
here, and those still waiting to run or to try again. Five controls lead there: Write the Summary, Write the Summary Again,
both Transcribe commands and Try Again. All show the same lines, from one function, in view: under the buttons of a card, and
in "…" as grey lines under the three commands, like the ones today's cover menu has (`MeetingCoverBand.swift:34-55`). No
subtitles in menus: macOS 14 and 15 can't be tried here. If no summary can be written now, the line is the reason.

**Find in page** is stage 7 (⌘F with marks). Stage 4 has none, as today; the list's search stays. What it prepares: every
turn has a stable id, and the page's scroll view has a name.

**Ticks.** `tasks.json` holds only the key and the date of a ticked task. The key is `AfterMeetingReminders.itemKey`: 16
hex characters from the task's text, lower case, spaces collapsed. Reads and writes go through one serial queue off the main
thread. A click shows at once. A read that began before the last click is dropped, so a page that is loading never undoes a
tick.

| What happens | The tick |
|---|---|
| Summary written again, same task (case and spaces don't count) | stays |
| One word or a full stop differs | gone: it is a new, open task. A tick on a task that now means something else would be worse. The old entry stays and comes back with the text. |
| Two tasks with the same text | share one tick |
| Owner or speaker renamed, due date changed | stays |
| Another saved version of the transcript | one file for all versions, at the root: the same text has the same tick |
| Remove Transcription | the file stays, like `speakers.json`. It counts again if the same task comes back. |
| Move to Trash | goes with the folder |

| Who | Sees ticks | Why |
|---|---|---|
| The page | yes | |
| `kleoth show`, also `--json` | yes | same user, same Mac |
| MCP `get_meeting`, `list_action_items` | yes, read only | today it tells the AI that nothing is tracked, which becomes untrue |
| Search | no | nobody searches for a tick; the index is not rebuilt by one |
| Note, webhook, agent, prompt, command, Reminders | no | they run once, right after the summary, when nothing is ticked yet; a second send is by hand and sends the summary as written |
| `summary.json`, `summary.md` | no | the AI's text is not rewritten by a click |
| Personal context, covers | no | nothing new goes to the AI |

**Add to Reminders** is a new KleothCore function beside the action's `sync`. It holds the run lock, makes no entry in
`actions.json` where there is none, and adds only the reminder's id where there is one.

- Click and automation look for the meeting's link in all lists, and compare titles without capitals and extra spaces. Today
  it is the chosen list and the exact title (`ReminderStore.swift:147`, `AfterMeetingReminders.swift:159`), so a moved
  reminder is made twice.
- The header's button takes the open tasks that the automation would take (yours and those without an owner, or
  everyone's), without those that `actions.json` says were made, also if you deleted them since.
- The button on a task takes that task, whoever owns it. Not found in any list means deleted, and it is made again.
- An id written by another Mac may mean nothing here, so link and title are compared first, the id second.
- After 120 s nothing more is made. Today the time limit gives up waiting, but the work goes on (`Timeout.swift:75-80`).

**Keys.** The page is focusable without a ring. Space and ⌥← ⌥→ use `onKeyPress` on the page, so a text field or a focused
button gets its keys first. A click on the player or a time gives the page the focus. ⇧⌘C works anywhere in the window.

**Player.** `AudioPlayerModel` moves out of its view and belongs to the page. No sound file, or the sound still being saved:
no player, and the times are plain text.

## Where everything goes

"Same" means that neither the control nor its name changes. Every row is ticked off in Task 10.

### Header

| Today | New place | Change |
|---|---|---|
| Cover band: click for Quick Look, which closes when the picture changes or goes; right-click menu; VoiceOver description | the same, first on the page | not touched (stage 5) |
| Band's corner "…" button | gone | right-click on the picture; the page's "…", Cover |
| "Drawing a new cover…" on the band | line under the facts | also "Drawing a cover…" for a first one |
| Rating row under the band | after the tasks (after the summary when there are none) | same row |
| Rated: small stars and Edit | gone | Rate This Cover… in "…", Cover brings the row back with what was saved |
| Title, selectable | Title | click to rename; Return or leaving the field saves, Esc doesn't. Right-click: Rename…, Copy. While a job runs or without `meta.json` it is plain text to select. A refusal is said under it |
| TL;DR under the title, grey | Summary, without a heading, in the main colour | |
| Chip: date and time | facts line: "Yesterday, 15:00", older ones with weekday and date | `MeetingFormat.dayLabel`, as the list |
| Chip: length, from the sound, else from `meta.json` | facts line | same fallback |
| Chip: size | info button | |
| Chip: model, only with a summary | info button, "Written by Codex, *model*" | also names the AI |
| Badge On-device / Cloud | info button; beside "Transcript" | |
| Badge as a menu of versions, with its help | info button, "Version" | |
| Chip "No summary", Summarize, its help | card "No summary." with Write the Summary | lines in view: what goes to whom, or why it can't run. The AI is looked up again when the card appears, as today |
| "No summary. No AI is set up.", Open Settings | the same card | same |
| Cover chip: Draw Cover ▸ | "…", Cover | |
| Cover chip: "Drawing cover…", "Cover failed" with reason and Try Again | line under the facts, with ✕ | ✕ is new; the reason is in view |
| Cover chip: "No cover", "Skipped: the meeting looked personal" | info button | Draw Cover in "…" |
| not on the page: people | facts line | new |

### Middle

| Today | New place | Change |
|---|---|---|
| Player at the top: play, time, slider, time left | bottom, over the page | plus back 15 seconds; length instead of time left |
| Progress: "Waiting for its turn.", "Saving…", "Uploading to ElevenLabs… *n*%" with a bar, "Transcribing…", "Writing the summary…" | line under the facts, in one place for every meeting | same words |
| Note cards: what failed, why, Try Again, what it sends, reason why it can't, ✕ | cards under the facts | same |
| Note cards about the microphone or a damaged side | above the transcript; without one, under the facts | same words, ✕ |
| "No AI is set up." with Open Settings under a failed summary | the same card | same |
| After this meeting: rows, Run, Run Again, Dismiss, the prompt's answer with Copy, its state line | end of the page | open only when something failed |
| "Not transcribed.", its picture and sentence | card | picture gone (undecorated); the sentence says what goes where |
| Transcribe / Transcribe in cloud, its two helps | card: Transcribe On-device / Fully Transcribe in the Cloud; also in "…" | reason in view instead of a help |
| Restore On-device / Cloud transcript | card | same |
| "Could not load meeting" | "The transcript can't be read." or "The summary can't be read." | the other half of the meeting stays |
| The plain text of `summary.md` when the summary can't be read | under "The summary can't be read." | without the transcript that file also holds |

### Summary and transcript

| Today | New place | Change |
|---|---|---|
| TL;DR card (used without a header) | gone | it is the first text of the page |
| Card "Summary" | Overview | first paragraph, Show All |
| Card "Tasks": owner, task, "Due *x*" | Tasks, second on the page | checkboxes, "*n* open", owner and due on the right |
| A task without text, only an owner | gone | says nothing. 0.5.10 and newer don't save one |
| Card "Per-Speaker Highlights" | What each person said | |
| Card "Transcript": dot, name, time, words | Transcript | click on a time, tint, names in two lines |
| "--" for a turn without a time | no time at all | |
| Selecting text in the summary or a turn | same | one paragraph or turn at a time |
| not on the page: answers of Check that | Checked during the call | new, from `live-help.json` |

### Toolbar

| Today | New place | Change |
|---|---|---|
| Reveal in Finder | "…", Show in Finder | |
| Copy: Copy Summary | Copy, Summary; ⇧⌘C | same Markdown |
| Copy: Copy Transcript Path, Copy Summary Path | Copy, Transcript Path, Summary Path | same |
| "Copied!" for 1.5 seconds | "Copied" | also said by VoiceOver |
| not there: copying tasks, transcript, link | Copy, Tasks, Transcript, Link; Copy Tasks and Copy Transcript beside their sections | new |
| Rename speakers; off without words or while a job runs | "…", Rename Speakers…; right-click a name, Rename Speaker… | the second opens at that name. Also off while the summary can't be read: saving names fails then (`RecordingController.swift:1874`) |
| Fully transcribe | "…", Fully Transcribe in the Cloud | same condition: not when a Cloud version is saved |
| Transcribe on device | "…", Transcribe On-device | same condition: not when an on-device version is saved |
| not there with a summary | "…", Write the Summary Again | new |
| Remove Transcription… and its question | "…" | same |
| Delete and its question | "…", Move to Trash | no question, as in the list; Finder can put it back |
| Every button's help | gone where the name says it | what is sent stands in the menu. Transcribe On-device keeps "The current transcript is kept as a version." |
| Title in the window's title bar | same | stage 5 replaces it |

## States

One `MeetingCondition`, as stage 2 made it. Under the facts, in this order: cover line, job line, cards.

| State | Under the facts | Rest of the page | Player |
|---|---|---|---|
| ready | nothing | everything there is | yes |
| saving | "Saving…" | nothing yet | no |
| waiting | "Waiting for its turn." | what there is | yes |
| transcribing | "Transcribing…", or the upload with its bar | what there is; new words appear when saved | yes |
| summarizing | "Writing the summary…" | transcript; an old summary stays until the new one is there | yes |
| not transcribed | card: "Not transcribed.", two buttons, lines; Restore if a version was put away | nothing | yes |
| not transcribed, the sound not finished after a crash (`.recording.aac`) | the same card: Transcribe finishes it first | nothing | no |
| not transcribed, no sound at all | card: "Not transcribed. No sound was found.", no buttons | nothing | no |
| failed, no transcript | card: what failed, why, Try Again; and the card above without its heading | nothing | yes |
| failed, no summary | card: what failed, why, Try Again, the lines | transcript | yes |
| failed, both there | the same card | all | yes |
| not sent | card, "Summary not sent" | transcript | yes |
| summary out of date | card, Try Again, ✕ | all | yes |
| no summary | card: "No summary.", Write the Summary, the lines | transcript | yes |
| no summary, the AI can't be used now | the same card, button off, the reason (`MeetingRetry.obstacle`) | transcript | yes |
| no summary, no AI | card: "No summary. No AI is set up.", Open Settings | transcript | yes |
| microphone missing, side damaged | above the transcript, ✕ | all | yes |
| summary can't be read | in the summary's place, Show in Finder, the saved text if there is one | transcript, rest; no tasks; no renaming of speakers | yes |
| transcript can't be read | in the transcript's place, the same | summary, tasks | yes |
| nothing was said (a transcript without words) | "No words were heard." in the transcript's place | what there is | yes |
| ticks can't be read | boxes grey, "Ticks can't be read." under the tasks | all | yes |
| three hours long | nothing | "Transcript" at once; it fills in from the top; no turn is left out | yes |
| a very long title | wraps, whole; the facts line wraps too, people after four are counted | | |
| no people, no language, no size | left out of the line or the info button | | |
| no cover | no gap, title 52 pt under the top | | |
| covers Off | no cover line and no Cover menu; a picture that is there is not shown, as today | | |
| demo | ticks change on screen only; Add to Reminders, Try Again and automations are off; no permission is asked | | |

At 440 pt: side padding 20, owner and due under the task, names above the words in "What each person said", no back button in
the player.

## Texts

`MeetingText`, unless another file is named. *AI* is `AIInUse`'s name. "On this Mac" means Apple's model or a local server
with `URL.isThisMac`.

| Function | Text |
|---|---|
| `summaryGoes(to:localServer:personalContext:spellings:)`, nil on this Mac or without an AI | The transcript, title and people's names go to *AI*. / The transcript, title, people's names, your spellings and personal context go to *AI*. |
| `newSummary(…)`, line 1, only where the Cloud is offered | Fully Transcribe in the Cloud also sends the sound and your spellings to ElevenLabs. "Also" only when line 2 names an AI, the spellings only when there are some. No key: `SettingsText.cloudKeyMissing`. Under Try Again: Sends the sound and your spellings to ElevenLabs again. |
| line 2 | `summaryGoes`, or "The summary is written on this Mac.", or the reason why there can be none (`MeetingRetry.obstacle`; under Try Again also a transcript that is empty or can't be read) |
| line 3, only if a summary can be written and something runs | Then runs: Cover by Codex, Webhook, Your agent. When another AI elsewhere writes the scene: Cover by Codex (Claude Code gets the text for its scene) |
| `notTranscribed`, `noSound`, `noSummary` | Not transcribed. / No sound was found. / No summary. |
| `openTasks(_:)` | 4 open / All done |
| `noOwner`, `you` | No owner / You |
| `ticksUnreadable`, `tickNotSaved(_:)` | Ticks can't be read. / The tick wasn't saved: *reason* |
| `remindersAdded(_:alreadyThere:list:)` | Added 2 to "Kleoth". / Added 1 to "Kleoth", 2 were already there. / Already in "Kleoth". |
| `remindersBusy(isReminders:)`, `remindersNotAllowed`, `remindersFailed(_:)` | Reminders is busy. Try again. / Another automation runs for this meeting. Try again soon. / Kleoth has no access to Reminders. (with Open System Settings) / Not added: *reason* |
| `coverDrawing(hasPicture:)` | Drawing a cover… / Drawing a new cover… |
| `coverFailed(_:hasPicture:)` | No cover: *reason* / No new cover: *reason* |
| `summaryUnreadable`, `transcriptUnreadable`, `noWords` | The summary can't be read. / The transcript can't be read. / No words were heard. |
| `writtenBy(provider:model:)` | Written by Codex, *model* |
| `drawnBy(engine:look:)`, `coverSkipped` | Film poster, drawn by Codex / None. The meeting looked personal. |
| `playFrom(_:)` | Play from 4:05 (VoiceOver and help) |
| `addOneToReminders`, help of the button on a task | Adds this task with its owner and due date, and the meeting's title, date and link. The list may sync with iCloud. |
| `SettingsText.reminders(everyone:)`, also the help of the header's button | Adds your tasks and those without an owner, with due date, meeting title, date and link. The list may sync with iCloud. Ticks in Kleoth don't change it. / Adds everyone's tasks, with owner, due date, … |
| `SettingsText.covers(engine:summaryAI:)` | "nearby covers" becomes "other covers" (the nearby meetings' and this one's earlier ones); a grey line under New Cover and Draw Cover, the help of Try Again on the page |
| `SettingsHelp.aiApps` | "tasks" becomes "tasks with their ticks" |

No line needs more than 22 words. "Nothing leaves this Mac" is not said anywhere: an automation could
still send. The names after "Then runs" are those of the rows in After this meeting.

MCP `list_action_items`: "`done` is what the user ticked in Kleoth" instead of "Kleoth does not track whether they were done",
and "null when the ticks can't be read". `get_meeting` says the same in its description.

## Known limits

- A folder synced between two Macs: ticks made on both at the same moment can be lost, or the sync makes a second file. The
  same holds for `status.json`.
- 0.10.0 and older ignore `tasks.json` and leave it alone.
- Write the Summary Again overwrites the old one, as Try Again does on one that is out of date.
- Making the window narrower wraps a long transcript again at every step. 0.5 s a step for
  three hours, 0.2 s for one hour (M1, macOS 26.6, load 2.5).
- Each new block lays the drawn ones out again: three hours take 13 s, in passes of 0.05 to 0.25 s with the window alive between
  them. One hour takes 2.7 s, passes up to 0.14 s. A click on a time far down before that
  plays at once; the page goes there when its block is drawn: after
  2 s with an hour, 5.4 s with three (to the middle), the longest pass until then 0.09 and 0.12 s (optimized build).
- A new transcript puts the one before it into `variants/<its tier>/`, one per tier. One made by the same engine again is kept there
  too, but the page offers only one version per engine, and it is replaced by the next one that is put away.
- A new transcript that can't be put in its place stays in the meeting's folder as `transcript.<engine>.unsaved.json`, and the
  message says so. Kleoth doesn't read that file: Try Again transcribes, and in the cloud pays, again. With no room even for that
  file the transcript is lost.
- A title typed while a job runs is written when the job ends or Kleoth quits. After a crash in between it is lost.
- A reminder made by a click before the automation ever ran here is written nowhere. If you delete it, the header's button makes
  it again, since nothing says that it was there.
- A reminder that macOS is still saving when the 120 s end can appear after the message.
- A turn longer than the window is followed only to its first lines.
- A checked answer's time is the end of the sound it was asked about. The question is before it.

## Review Focus

1. **The summary is written again after half the tasks were ticked.** The same tasks stay ticked, others are open. Pinned by
   `MeetingTaskStoreTests.aTickBelongsToTheTextOfTheTask` (Task 1).
2. **`tasks.json` is damaged by a sync, or a link.** It is never written over, and the boxes are off instead of empty. Pinned
   by `MeetingTaskStoreTests.aFileThatCantBeReadIsLeftAlone` (Task 1).
3. **Add to Reminders, then the automation is turned on.** Its first round still runs and makes nothing twice. Pinned by
   `AddToRemindersTests.theAutomaticRoundStillRunsAndMakesNothingTwice` (Task 2).
4. **One damaged file.** The rest of the meeting is still there. Pinned by
   `MeetingPageContentTests.anUnreadableSummaryKeepsTheTranscript` (Task 3).
5. **The summary of an old meeting is written again.** Before the click the page names everything that will run or send. Pinned by
   `AfterSummaryTests.whatWaitsAndWhatNeverRanBothRun` (Task 2).

Reading while the sound plays has no test: the trial (Task 0) and a person (Task 11).

## Order

| Wave | Tasks | Notes |
|---|---|---|
| 1 | 0, 1, 2, 3, 4 | parallel, each in its own worktree; no file in common |
| 2 | 5, 6, 7 (after 0 to 4) | parallel; no file in common; today's page still works |
| 3 | 8 | puts the page together |
| 4 | 9 | demo meetings and pictures |
| 5 | 10, then 11 | in order |

Branch `feature/redesign-4-meeting-page`. One builder alone: 0 to 11 in order.

---

### Task 0: Trial and measuring

**Files:** none in the repo. One Swift file and an app of its own in a scratch folder, `LSUIElement`, linked with
`app/sdk-stamp.sh flags`, window at alpha 0 under the desktop. It prints and quits by itself.

- [ ] **Step 1: Drawing.** Invented turns, 13 pt, each with time button, dot, name and selectable words, in a `VStack`: 800
      turns (an hour) and 2,400 turns with 30,000 words (three hours). Print the time to first layout whole, and per step of
      50, 100 and 200 turns; the time of one width change; the time when one turn gets the tint. Choose the biggest step
      under 100 ms and write it into Task 6; write the three-hour width change into Known limits.
- [ ] **Step 2: Scrolling.** `ScrollViewReader.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.33))` with the id on the turn's
      first line: where does it land with a 52 pt inset at the top? And for a turn in a block not drawn yet: draw up to it,
      then scroll, in the same turn of the main loop or the next? Which of `NSScrollView.willStartLiveScrollNotification` and
      `didLiveScrollNotification` come for our own scroll (expected: none), and for a wheel event without phases (a plain mouse)?
      If none comes for the wheel: a local `.scrollWheel` monitor for this window, which passes the event on.
- [ ] **Step 3: Keys.** `.focusable()`, `.focusEffectDisabled()`, `@FocusState` set by a click, `.onKeyPress` for Space, ⌥←,
      ⌥→ and Page Down. Send key events with `window.sendEvent` to the trial's own window. With a text field focused Space must
      type. After words in a turn were selected, does Space still play? After `.ignored`, does Page Down still scroll? If one
      fails: a local key monitor for this window that leaves text fields alone. Does `.keyboardShortcut("c", modifiers:
      [.command, .shift])` on an item of a toolbar `Menu` that was never opened fire? If not: a hidden button in the page.
- [ ] **Step 4: Menu.** Three buttons and under them three `Text` lines in a `Menu`: grey, not clickable, whole? Print the
      menu's width with the longest line. Over 520 pt: split the line at a comma into two.
- [ ] **Step 5:** Write the results into Tasks 6 and 8. This shows this Mac's macOS only: 14 and 15 stay in Task 11.

---

### Task 1: Ticks, in core, CLI and MCP

**Files:**
- Create: `Sources/KleothCore/Status/MeetingTaskStore.swift`
- Modify: `Library/MeetingReading.swift:46-71`, `Library/LibraryJSON.swift:34-57`, `MCP/MeetingsMCP.swift:275-374,483-527`,
  `Sources/kleoth/Library.swift:196-238`
- Test: `Tests/KleothCoreTests/MeetingTaskStoreTests.swift`, `MCPServerTests.swift`, `MeetingLibraryTests.swift`,
  `Tests/KleothCLITests/LibraryCLITests.swift`

**Interfaces:**
- Consumes: `AfterMeetingReminders.itemKey(_:)`, `MeetingFiles.read(_:maxBytes:)`, `AfterMeetingLock(_:wait:)`. The way
  `MeetingStatusStore.change(in:_:)` writes is the pattern: read again under the lock, write only a change, atomically, and
  give the folder its date back.
- Produces:

```swift
public enum MeetingTicks: Sendable, Equatable {
    case done(Set<String>), unreadable
    public func isDone(_ item: ActionItem) -> Bool?          // nil: can't be read
}
public struct MeetingTaskStore: Sendable {
    public static let fileName = "tasks.json", lockName = ".tasks.lock"
    public enum Failure: Error, Equatable { case unreadable }
    public init()
    public func ticks(in dir: URL) -> MeetingTicks           // no file: .done([])
    public func set(_ done: Bool, for item: ActionItem, at: Date, in dir: URL) throws
}
extension MeetingLibrary { public func ticks(for listing: MeetingListing) -> MeetingTicks }
// LibraryActionItem gets `public var done: Bool?`
// LibraryJSON.summary(_ summary: MeetingSummary, done: [Bool?])   // by position
```

- [ ] **Step 1: Failing tests, the file**

```swift
private let draft = ActionItem(owner: "Wren", task: "Send the draft to Ines", due: "Friday")

@Test func aTickIsAKeyAndADateAndNoText() throws {
    let dir = try folder(), at = ISO8601DateFormatter().date(from: "2026-12-23T14:05:00Z")!
    try MeetingTaskStore().set(true, for: draft, at: at, in: dir)
    let text = try String(contentsOf: dir.appendingPathComponent("tasks.json"), encoding: .utf8)
    #expect(!text.contains("Ines") && !text.contains("Wren"))
    let object = try json(text)
    #expect(object["version"] as? Int == 1)
    #expect((object["tasks"] as? [[String: String]]) == [
        ["key": AfterMeetingReminders.itemKey(draft), "done_at": "2026-12-23T14:05:00Z"]])
}
@Test func aTickBelongsToTheTextOfTheTask() throws {
    let dir = try folder(), store = MeetingTaskStore()
    try store.set(true, for: draft, at: .now, in: dir)
    let ticks = store.ticks(in: dir)
    #expect(ticks.isDone(ActionItem(owner: "Tomas", task: "send  the draft to Ines", due: nil)) == true)
    #expect(ticks.isDone(ActionItem(owner: "Wren", task: "Send the draft to Ines.", due: "Friday")) == false)
}
@Test(arguments: ["not json", "[1]", #"{"version":1,"tasks":{}}"#])
func aFileThatCantBeReadIsLeftAlone(_ text: String) throws {
    let dir = try folder(), url = dir.appendingPathComponent("tasks.json")
    try Data(text.utf8).write(to: url)
    #expect(MeetingTaskStore().ticks(in: dir) == .unreadable)
    #expect(MeetingTicks.unreadable.isDone(draft) == nil)
    #expect(throws: MeetingTaskStore.Failure.unreadable) { try MeetingTaskStore().set(true, for: draft, at: .now, in: dir) }
    #expect(try Data(contentsOf: url) == Data(text.utf8))
}
```

- [ ] **Step 2: More failing tests, the file**

| Test | Expected |
|---|---|
| `untickingRemovesTheEntryAndAnEmptyFile` | tick, untick: no `tasks.json`; two ticked, one unticked: the other stays |
| `whatThisVersionDoesntKnowStays` | a top-level key, a key inside an entry and an entry without `key` survive a tick and an untick; the file then stays |
| `tickingTwiceKeepsTheFirstDate` | the bytes don't change |
| `aLinkIsNotFollowed` | `tasks.json` is a link: `.unreadable`, `set` throws, the target is unchanged |
| `aHundredAtOnce` | 100 tasks from `DispatchQueue.concurrentPerform`: all 100 are there |
| `theFolderKeepsItsDate` | modification date as before |
| `versionsShareTheFile` | tick, `MeetingStore.archiveActiveVariant`, `activateVariant`, `removeTranscription(trash: false)`: the file's bytes don't change |

- [ ] **Step 3: Failing tests, readers.** `kleoth show`: `- [x] Wren: Send the draft to Ines (due Friday)` and `- [ ] …`;
      with an unreadable file today's `- Wren: …` and one line "Ticks can't be read (tasks.json)." on stderr. `--json`,
      `get_meeting` and `list_action_items`: `"done"` true, false or null on every task. `aTaskCutForSizeKeepsItsTick`: a
      ticked task of 2,000 characters in a summary too big for one answer is cut and still `"done": true`. The descriptions of
      `list_action_items` and `get_meeting` contain "ticked in Kleoth", and neither "does not track".
- [ ] **Step 4:** `swift test --filter 'MeetingTaskStoreTests|MCPServerTests|MeetingLibraryTests|LibraryCLITests'`. Expected:
      FAIL.
- [ ] **Step 5: Implement.** `SummaryTrim.summary` takes the ticks of the uncut tasks, by position.
- [ ] **Step 6:** Run again: PASS. `swift test`: all pass.
- [ ] **Step 7: Commit** `git commit -m "Task ticks in tasks.json, the CLI and MCP"`

---

### Task 2: Add to Reminders and what a summary sets off, in core

**Files:**
- Modify: `Sources/KleothCore/AfterMeeting/AfterMeetingReminders.swift`, `AfterMeetingRecord.swift`,
  `AfterMeetingRetry.swift:83`, `AfterMeetingEngine.swift`† (`:246-280`, the stop flag), `Covers/CoverStore.swift:80`,
  `app/Sources/KleothApp/AfterMeeting/ReminderStore.swift:134`
- Test: create `Tests/KleothCoreTests/AddToRemindersTests.swift`, `AfterSummaryTests.swift`; modify
  `AfterMeetingFixture.swift:68`, `AfterMeetingReviewTests.swift:482` (the fakes)

**Interfaces:**
- Consumes: `AfterMeetingLock.tryLock(_:)`, `resolveList`, `create`, `draft(for:meeting:userNames:)`,
  `items(in:userNames:everyone:)`, `withDeadline(seconds:)`, `AfterMeetingPlan.automatic`, `.due`, `AfterMeetingRetry.isExhausted`.
- Produces:

```swift
public struct MadeReminder: Sendable, Equatable { public var id: String, title: String }
// RemindersBackend: `remindersMade(inList:link:)` becomes `func remindersMade(link: String) async -> [MadeReminder]`, all lists
public enum ReminderAddResult: Sendable, Equatable {
    case added(Int, alreadyThere: Int, list: String)
    case busy, noAccess, failed(String)
}
extension AfterMeetingReminders {
    /// The header's button: `items(in:…)` without the ticked ones and those in `made`. A tick that can't be read counts as open.
    public static func openItems(in summary: MeetingSummary, userNames: Set<String>, everyone: Bool, made: [ReminderLink],
                                 isDone: (ActionItem) -> Bool?) -> [ActionItem]
    /// By a click, whatever the automation's switch says. A deleted one is made again.
    public static func add(_ items: [ActionItem], of meeting: AfterMeetingMeeting, settings: AfterMeetingSettings,
                           userName: String, backend: any RemindersBackend, store: AfterMeetingStore = .init(),
                           deadline: TimeInterval = 120) async -> ReminderAddResult
    // `sync` gets `isStopped: @escaping @Sendable () -> Bool = { false }`, asked before each create
}
extension AfterMeetingStore {
    /// Adds or replaces the reminder of `link.itemKey` in the `reminders` entry's raw JSON. False, and nothing written:
    /// there is no entry, or it is not an object.
    @discardableResult public func addReminder(_ link: ReminderLink, in dir: URL) throws -> Bool
}
public enum AfterSummaryStep: Sendable, Equatable {
    case cover(CoverEngine), action(AfterMeetingAction)
    public var title: String                                 // "Cover by Codex", "Webhook"
}
extension AfterMeetingPlan {
    /// What a summary written now would start. `cover`: the engine, if a cover would be drawn by itself.
    public static func afterSummary(enabled: [AfterMeetingAction], record: AfterMeetingRecord, cover: CoverEngine?) -> [AfterSummaryStep]
}
extension CoverStore { public func acceptsAutomaticCover(in meetingDir: URL) -> Bool }   // no picture, no record
```

- [ ] **Step 1: Failing tests, reminders**

```swift
@Test func withoutAnEntryNothingIsWritten() async throws {
    let (meeting, backend) = try fixture(tasks: ["Order the lamp glass"])
    let result = await AfterMeetingReminders.add(meeting.summary.actionItems, of: meeting, settings: .init(),
                                                 userName: "Wren", backend: backend)
    #expect(result == .added(1, alreadyThere: 0, list: "Kleoth"))
    #expect(!FileManager.default.fileExists(atPath: meeting.directory.appendingPathComponent("actions.json").path))
}
@Test func theAutomaticRoundStillRunsAndMakesNothingTwice() async throws {
    let (meeting, backend) = try fixture(tasks: ["Order the lamp glass", "Call the harbour office"])
    _ = await AfterMeetingReminders.add([meeting.summary.actionItems[0]], of: meeting, settings: .init(),
                                        userName: "Wren", backend: backend)
    backend.move("reminder-1", toList: "Shopping")
    backend.rename("reminder-1", "order the Lamp glass")
    let record = AfterMeetingStore().load(in: meeting.directory)
    #expect(AfterMeetingPlan.automatic(enabled: [.reminders], record: record) == [.reminders])
    try await runAutomaticRound(meeting, backend)
    #expect(backend.created.map(\.draft.title) == ["Order the lamp glass", "Call the harbour office"])
}
```

| Test | Expected |
|---|---|
| `anEntryGetsOnlyTheId` | entry `failed` with an unknown key, `attempts` 6, another action beside it: after `add` only `reminders` differs |
| `anEntryThisVersionCantReadGetsOnlyTheIdToo` | `"state": "paused"`, an object: the same |
| `aBrokenActionsFileIsLeftAlone` | bytes unchanged, result `.added` |
| `aSecondClickAddsNothing` | `.added(0, alreadyThere: 1, list: "Kleoth")`; the same after it was moved to another list, and with other capitals |
| `aNewTitleInRemindersIsStillTheSame` | the title was changed in Reminders, link and recorded id are there: `alreadyThere` 1 |
| `aDeletedOneIsMadeAgain` | recorded id, not in any list: created, the id replaced, one link for that key |
| `anIdFromAnotherMac` | recorded id unknown here, link and title found: `alreadyThere` 1, the id replaced |
| `openItems` | of six tasks (yours, no owner, Tomas's, a ticked one, one made, one made and deleted) the first two; with `everyone` also Tomas's; unreadable ticks: the ticked one too |
| `afterTheDeadlineNothingMoreIsMade` | three tasks, the first create takes 0.3 s, `deadline` 0.1 s: `.failed`, and one second later one is made. The same for a round of the engine with its deadline at 0.1 s |
| `anotherRunIsBusy` | the run lock is held: `.busy`, nothing created |
| `anyOwnersTask` | a task of Tomas passed in is added, notes "Owner: Tomas" |
| `noAccess`, `theListIsGone`, `noAddressGoesOut` | `.noAccess`; `.failed("The Reminders list picked in Settings is gone: pick another.")`; an owner `ines@example.com` is "ines" |

- [ ] **Step 2: Failing tests, what a summary sets off**

| Test | Expected |
|---|---|
| `whatWaitsAndWhatNeverRanBothRun` | enabled notes, webhook, agent, prompt; notes done, webhook pending for now, agent pending in two hours: webhook, agent, prompt. The later one sends the new summary too |
| `whatIsOffOrFailedDoesNot` | a pending one that is off, a failed one, an entry that can't be read: none |
| `aRoundAtItsLastAttemptDoesNot` | pending with six attempts: none, since it is failed without running |
| `theCoverComesFirst` | with `.codex`: `[.cover(.codex), …]`; titles "Cover by Codex", "Cover by OpenRouter", "Cover by your local server" |
| `acceptsAutomaticCover` | true without picture and record, also without a summary; false with a picture, a `cover.json` or a broken one |

- [ ] **Step 3:** `swift test --filter 'AddToRemindersTests|AfterSummaryTests'`. Expected: FAIL.
- [ ] **Step 4: Implement.** Use the same form of the meeting as `AfterMeetingEngine` gives `sync`, or the titles won't
      match. One function decides for both whether a draft is there: title through `normalized`, else the recorded id among those
      with the link. The lock is held for the whole of `add`. A folder whose lock file can't be made is not busy.
      `ReminderStore.remindersMade`: the predicate with `calendars: nil`, completed ones too, as today.
- [ ] **Step 5:** Run again: PASS. `swift test`, `swift build --package-path app`: pass.
- [ ] **Step 6: Commit** `git commit -m "Add to Reminders for single tasks, and what a summary starts"`

---

### Task 3: What the page needs, in core

**Files:**
- Create: `Sources/KleothCore/Page/MeetingPageContent.swift`, `TranscriptTimeline.swift`, `MeetingPageFacts.swift`,
  `MeetingPageCommands.swift`, `MeetingCopyText.swift`
- Modify: `Models/Transcript.swift` (`Utterance` and `Transcript` become `Equatable`)
- Test: `Tests/KleothCoreTests/` `MeetingPageContentTests.swift`, `TranscriptTimelineTests.swift`,
  `MeetingPageFactsTests.swift`, `MeetingPageCommandsTests.swift`, `MeetingCopyTextTests.swift`

**Interfaces:**
- Consumes: `MeetingStore`, `LiveCheckRecordStore`, `LiveCheckAnswer`, `SpeakerDisplay`, `ClockTime`,
  `AfterMeetingReminders.userNames(speakerNames:userName:)`, `isUnassigned(_:)`, `Summarizer.participantName(_:)`,
  `UnfinishedMeeting.isCandidate(fileNames:)`.
- Produces:

```swift
public struct MeetingPageContent: Sendable {
    public enum Part<Value: Sendable>: Sendable {
        case missing, unreadable(savedText: String?), value(Value)
        public var value: Value?
    }
    public var metadata: MeetingMetadata?
    public var summary: Part<MeetingSummary>
    public var speakerNames: [String: String]
    public var checks: [CheckedAnswer]
    public var versions: [String]                            // tiers, the shown one first
    public var hasTranscriptFile: Bool
    public var hasUnfinishedSound: Bool                      // `.recording.aac` lanes: Transcribe finishes them
    public init(from dir: URL)                               // small files only
    public static func transcript(in dir: URL) -> Part<Transcript>      // seconds: off the main thread
}
public struct CheckedAnswer: Sendable, Equatable, Identifiable {
    public var id: Int, seconds: Double, say: String?, detail: String
}
public struct TranscriptTimeline: Sendable, Equatable {
    public init(_ transcript: Transcript)
    public func turn(at seconds: Double) -> Int?
}
public enum MeetingPageFacts {
    public static func people(_ metadata: MeetingMetadata?, speakerNames: [String: String], userNames: Set<String>) -> String?
    public enum Owner: Sendable, Equatable { case you, nobody, named(String) }
    public static func owner(_ owner: String, userNames: Set<String>) -> Owner
    public static func due(_ due: String?) -> String?        // nil for "", "null"
    public static func overview(_ text: String?) -> (first: String, rest: String?)?
    public static func language(_ code: String?) -> String?  // "en", "eng" → "English"
}
public enum MeetingPageCommand: String, CaseIterable, Sendable {
    case renameSpeakers, writeSummary, transcribeOnDevice, transcribeInCloud, showInFinder, removeTranscription, moveToTrash
}
public struct MeetingPageCommands: Sendable, Equatable {
    public struct Item: Sendable, Equatable { public var command: MeetingPageCommand, title: String, isEnabled: Bool }
    public enum Part: Sendable { case missing, unread, unreadable, empty, readable }     // `unread`: not loaded yet
    public init(state: MeetingState, transcript: Part, summary: Part, versions: [String], hasSound: Bool, hasCloudKey: Bool,
                canSummarize: Bool)
    public var items: [Item]
}
public enum MeetingCopyText {
    public static func tasks(_ items: [ActionItem], userNames: Set<String>, isDone: (ActionItem) -> Bool?) -> String
    public static func transcript(_ transcript: Transcript) -> String
}
```

- [ ] **Step 1: Failing tests, content**

```swift
@Test func anUnreadableSummaryKeepsTheTranscript() throws {
    let dir = try meeting(transcript: true, summaryText: "{ broken", markdown: """
        # Harbour call

        *2026-12-22* — Participants: Ines

        ## TL;DR
        The lamp is late.

        ## Transcript
        **Ines** [0:04]: Good morning.
        """)
    let content = MeetingPageContent(from: dir)
    #expect(MeetingPageContent.transcript(in: dir).value?.utterances.isEmpty == false)
    guard case .unreadable(let text) = content.summary else { return #expect(Bool(false)) }
    #expect(text == "## TL;DR\nThe lamp is late.")
}
```

  Also: a broken `transcript.json` keeps the summary and gives `transcript.md`; no files: both `.missing`; a broken
  `meta.json`: `metadata` nil, the rest there; a broken `live-help.json`: `checks` empty; two versions, the active first; only
  `mic.recording.aac` in the folder: `hasUnfinishedSound`.
- [ ] **Step 2: Failing tests, the rest**

| Test | Expected |
|---|---|
| `checksAreAnsweredPresses` | kinds `press` and none with `answered` count; `preparation`, `chunk`, `timed_out`, an empty answer don't; `seconds` = `windowEnd`; "Say:" becomes `say`, the rest `detail`; order by time |
| `turnAt` | starts 0, 10, 10, 30: 0 → 0, 10 → 2, 29.9 → 2, 500 → 3; a turn without a start is skipped; starts that go back (0, 20, 15) at 21 → 2; before the first start → nil; no turns → nil; not a number → nil |
| `people` | participants Odile and Bram, user "Wren" with the `speaker_0` lane → "Odile, Bram and you". A participant who is the event's `is_user` entry, by address or else by name, is "you" and not listed, also under a name that Settings doesn't know; a guest who shares the user's name but not the address stays. Only You and Them → nil; seven → "Odile, Bram, Tamsin, Ines and 3 others"; an address → its part before @; `speaker_2` and "Speaker 3" don't count; a name in both lists once |
| `owner`, `due` | "wren", "You", "me" → `.you`; "unassigned", "" → `.nobody`; " " and "null" → nil; "before shipping" stays |
| `overview` | two paragraphs → first and rest; one → rest nil; blank or nil → nil |
| `language` | "ru", "rus" → "Russian"; "xx-invented" → nil |
| `aWorkingMeetingCanOnlyBeShown` | waiting, saving, transcribing, summarizing: only `showInFinder` is on |
| `everyVersionOnce` | both versions saved: neither transcribe command is in the list; on-device only: only the Cloud one |
| `withoutAKeyOrAnAI` | the Cloud item is there and off; `writeSummary` is there and off |
| `summaryTitles` | "Write the Summary" without one, "Write the Summary Again" with one, also with one that can't be read; off when the transcript can't be read |
| `renamingSpeakers` | off without words, before the transcript is loaded, when it or the summary can't be read |
| `aMeetingWithoutATranscript` | rename, remove and `writeSummary` are not in the list; both transcribe commands are, with sound or unfinished sound; without either they are not |
| `copyTasks` | `- [x] Send the draft to Ines (You, Friday)`, `- [ ] Order the lamp glass (No owner)`; unreadable ticks: `- …` |
| `copyTranscript` | `[0:04] Ines: Good morning.`, one line per turn, `Speaker 3: …` without a time or name |

- [ ] **Step 3:** `swift test --filter 'MeetingPage|TranscriptTimeline|MeetingCopyText'`. Expected: FAIL.
- [ ] **Step 4: Implement.** Everything is read through `MeetingStore`, as the page does today. `turn(at:)`: binary search over the
      starts in order of time, the later turn wins.
- [ ] **Step 5:** Run again: PASS.
- [ ] **Step 6: Commit** `git commit -m "What the meeting page shows, in core"`

---

### Task 4: Texts and shared look

**Files:**
- Create: `Sources/KleothCore/Setup/MeetingText.swift`, `Tests/KleothCoreTests/MeetingTextTests.swift`,
  `app/Sources/KleothApp/Views/Meeting/MeetingSection.swift`
- Modify: `Setup/SettingsText.swift`† (`reminders`), `Setup/SettingsHelp.swift`† (`aiApps`),
  `Status/MeetingCondition.swift:8-22`† (`sends`), `SettingsTextTests.swift`†, `SettingsHelpTests.swift`†,
  `MeetingStateTests.swift:105-125`†, `app/Sources/KleothApp/Views/KleothTheme.swift`†

**Interfaces:**
- Consumes: `AIInUse.isOnThisMac(localServer:)`, `CoverStyle`, `CoverEngine`, `ClockTime`.
- Produces: the functions of the Texts table, each `public static` on `enum MeetingText`; the two that need more than a name:

```swift
public static func summaryGoes(to ai: AIInUse, localServer: URL, personalContext: Bool) -> String?
/// `offered`: a button for the Cloud is there. `again`: Try Again of a failed Cloud transcription.
public enum CloudLine: Sendable, Equatable { case offered(hasKey: Bool), again }
/// `obstacle`: why no summary can be written now.
/// `runs`: the titles of Task 2's `AfterSummaryStep`s.
public static func newSummary(ai: AIInUse, localServer: URL, personalContext: Bool, obstacle: String?, cloud: CloudLine?,
                              runs: [String]) -> [String]
// MeetingRetry.sends(summaryAI:localServer:personalContext:), the last one false by default. `SummaryReceiver` passes none:
// it compares who gets it, not what.
```

  And in the app:

```swift
extension KleothFont { static let pageTitle: Font /* 22 bold */, lead: Font /* 15, line spacing 4 in the view */ }
enum MeetingPageMetrics {
    static let column: CGFloat = 680, sidePadding: CGFloat = 32, narrowSidePadding: CGFloat = 20
    static let narrow: CGFloat = 520, playerHeight: CGFloat = 48, bottomPadding: CGFloat = 78
}
/// Title, small text beside it, links on the right, a line above; the title is a VoiceOver heading.
struct MeetingSection<Trailing: View, Content: View>: View {
    init(_ title: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content)
}
/// "Copy Tasks", and "Copied" for 1.5 s after a click; says it to VoiceOver.
struct CopyLink: View { init(_ title: String, text: @escaping () -> String?) }
```

- [ ] **Step 1: Failing tests.** `newSummary` for every AI (each provider, unnamed, none), the local server here and
      elsewhere, personal context on and off, with and without key, obstacle and runs: a receiver is named exactly when one gets
      something; personal context is named exactly when it is on and the AI is elsewhere; "on this Mac" only when it is
      true; with an obstacle neither a receiver nor "Then runs"; "Then runs" also with an AI on this Mac; no line over 16 words.
      `sends` for Try Again has the same sentence. `remindersAdded` for (2, 0), (1, 2), (0, 1). `reminders(everyone:)` ends with
      "Ticks in Kleoth don't change it." and `aiApps` names ticks, both within their limits.
- [ ] **Step 2:** `swift test --filter 'MeetingTextTests|SettingsTextTests|SettingsHelpTests|MeetingState'`. Expected: FAIL.
- [ ] **Step 3: Implement**, then PASS. `swift build --package-path app`: builds.
- [ ] **Step 4: Commit** `git commit -m "Texts of the meeting page"`

---

### Task 5: Player

**Files:**
- Create: `app/Sources/KleothApp/Views/Meeting/MeetingPlayer.swift` (model, clock, `FileIdentity`), `MeetingPlayerBar.swift`
- Modify: `Views/MeetingAudioPlayer.swift` (only the old view stays, on the new model, until Task 8)

**Interfaces:**
- Consumes: `TranscriptTimeline.turn(at:)`, `ClockTime.text(_:)`, `catchingObjCExceptions(_:)`.
- Produces:

```swift
@MainActor final class PlayerClock: ObservableObject { @Published fileprivate(set) var seconds: Double }
@MainActor final class MeetingPlayer: ObservableObject {
    let clock: PlayerClock
    @Published private(set) var isPlaying: Bool, isLoaded: Bool, duration: Double
    @Published private(set) var turn: Int?                   // set only when it changes; nil at 0 and not playing
    var timeline: TranscriptTimeline?
    func load(_ url: URL?)                                   // nil unloads; the same file again does nothing
    func reloadIfReplaced()
    func toggle(); func play(from seconds: Double); func seek(to seconds: Double); func skip(_ seconds: Double); func stop()
}
struct MeetingPlayerBar: View { init(player: MeetingPlayer, isNarrow: Bool, onPress: @escaping () -> Void) }
```

- [ ] **Step 1: Move the model** as it is: the graph, the mono mix, the device change, the replaced file. New: its own 0.2 s
      timer in the `.common` mode (it must run while a menu is open or the page scrolls), only while playing; `connect` inside `catchingObjCExceptions`, a raise means no player; `skip` stays inside
      0 and the length; `play(from:)` past the end does nothing.
- [ ] **Step 2: The bar.** 48 pt: play, back 15 s (`gobackward.15`, not when narrow), time, slider, length. Times
      monospaced, 12 pt. Capsule: `glassEffect` on 26, `.regularMaterial` with a hairline before. It says "Play"/"Pause",
      "Back 15 seconds", "Playback position" with the time as value ("4 minutes 5 seconds"). Only this view watches the clock.
- [ ] **Step 3:** `swift build --package-path app`: builds; today's page still plays.
- [ ] **Step 4: Commit** `git commit -m "The player's model apart from its view"`

---

### Task 6: Tasks, texts and transcript

**Files:**
- Create: `app/Sources/KleothApp/Views/Meeting/MeetingTasksSection.swift`, `MeetingTranscriptSection.swift`,
  `MeetingTextSections.swift`
- Modify: `AfterMeeting/AfterMeetingController.swift`†

**Interfaces:**
- Consumes: Tasks 1 to 4; `KleothPalette.speakerColor(forSpeakerId:name:)`, `SpeakerDot`,
  `AfterMeetingController.requestRemindersAccess()`, `setup.readyActions`, `record(for:)`, `running`.
- Produces:

```swift
/// Reads and writes on one serial queue. A click shows at once; a read that began before the last click is dropped.
/// In demo mode only `ticks` changes.
@MainActor final class MeetingTicksModel: ObservableObject {
    @Published private(set) var ticks: MeetingTicks, problem: String?
    init(directory: URL)                                     // reads at once
    func reload(); func set(_ done: Bool, for item: ActionItem)
}
struct MeetingTasksSection: View {
    init(meeting: RecentMeeting, summary: MeetingSummary, ticks: MeetingTicksModel, userNames: Set<String>, isNarrow: Bool)
}
struct MeetingTranscriptSection: View {
    init(transcript: Transcript?, drawing: TranscriptDrawing, tier: String?, turn: Int?, canPlay: Bool, canRename: Bool,
         isNarrow: Bool, play: @escaping (Int) -> Void, rename: @escaping (String) -> Void)
    static func turnID(_ index: Int) -> String               // on the turn's first line, for scrolling
}
/// How much of the transcript is drawn; belongs to the page, so a new transcript keeps it.
@MainActor final class TranscriptDrawing: ObservableObject { @Published private(set) var blocks: Int }
struct MeetingSummaryText: View { init(_ text: String) }
struct MeetingOverviewSection: View { init(first: String, rest: String?) }
struct MeetingSaidSection: View { init(highlights: [SpeakerHighlight], transcript: Transcript?, isNarrow: Bool) }
struct MeetingChecksSection: View { init(_ checks: [CheckedAnswer], canPlay: Bool, play: @escaping (Double) -> Void) }
// AfterMeetingController
func addToReminders(_ items: [ActionItem], in directory: URL) async -> ReminderAddResult
func afterSummary(in directory: URL) -> [AfterSummaryStep]   // Task 2's, with the ready actions and the cover's engine
```

- [ ] **Step 1: Tasks.** A `Toggle` in the `.checkbox` style per task that has text; label = the task, value "done" or "not
      done", then owner and due. "You" is bold, others grey, "No owner" grey. Ticked: grey, struck through, in its place.
      On hover and by right-click: Copy, Add to Reminders; the same two as VoiceOver actions. "*n* open" or "All done".
      Copy Tasks. The header's Add to Reminders takes `openItems` and is off when it is empty; while one runs all are off.
      The result is one line under the tasks, also said by VoiceOver, and so is a tick that wasn't saved: it goes back.
- [ ] **Step 2: Controller.** `addToReminders`: demo → `.failed("Off in a demo.")`; access not asked → asks; refused →
      `.noAccess`; then calls Task 2's `add` off the main thread. It never writes a setting. `.busy`: "Reminders is busy." only
      if `running` is Reminders in this meeting. `afterSummary`: the cover's engine only if Covers is on, "automatic" is on
      and `acceptsAutomaticCover`. The page asks it at every render, so a switch changed in Settings shows at once.
- [ ] **Step 3: Transcript.** `VStack` of blocks of 25 turns (Task 0, longest pass for an hour: 25 take 0.1 s, 50 take
      0.14 to 0.3 s, 100 take 0.23 s and more), each block `Equatable` over its turns, the
      playing turn inside it, `canPlay`, `canRename` and width class. One block per turn of the main loop; a changed
      transcript keeps the number drawn. nil: the title only. A turn: time as a link (12 pt, monospaced, aligned right in 52 pt, room for
      "1:02:05"), dot, name, the words below, selectable. Tint: `.quaternary` fill, radius 8. Without a time: no button.
      Right-click on a name: Rename Speaker…. The section's title says On-device or Cloud, on the right Copy Transcript.
      VoiceOver: button "Play from 4:05", then "Ines, 4:05", then the words.
      Task 0: the page itself must not watch the playing turn or the number of blocks. Seven blocks of 100 drawn: a new tint
      takes 290 ms when it does, 60 ms when only the blocks watch the turn. So the playing turn is a small object of its own, as
      the player's clock is: pass that instead of `turn: Int?`. With 25 a block a new tint takes 66 ms for an
      hour, 95 ms for three. The column gets its width from `.frame(maxWidth: 680)`: `.frame(width:)` with a `GeometryReader`'s
      width doubles the time of a width change (355 against 187 ms).
      Between two blocks wait 4 ms (`asyncAfter`): queued back to back with `main.async` the loop never lays out, and all
      32 blocks of an hour came in one pass of 3.5 s.
      Not `NSHostingView` per block: a width change then takes 4 to 6 s for three hours.
- [ ] **Step 4: The others.** Overview: Show All, Show Less. What each person said: name 110 pt, text beside it. Checked during
      the call: time, bold `say`, `detail` under it, all selectable. Each view shows nothing for nothing.
- [ ] **Step 5:** `swift build --package-path app`: builds.
- [ ] **Step 6: Commit** `git commit -m "Tasks, sections and transcript of the meeting page"`

---

### Task 7: Header, states, cover controls

**Files:**
- Create: `app/Sources/KleothApp/Views/Meeting/MeetingPageHeader.swift`, `MeetingStateCards.swift`
- Modify: `Views/MeetingCoverBand.swift`, `Views/CoverRatingRow.swift`, `Covers/CoverController.swift`,
  `AfterMeeting/AfterMeetingActionsView.swift`†, `RecordingController.swift:2028`† (`renameMeeting` returns the reason)

**Interfaces:**
- Consumes: Tasks 2 to 4; `MeetingCondition`, `MeetingRetry.sends/obstacle`, `controller.refreshProviderStatus()`,
  `SummaryReceiver`, `controller.retry`, `transcribeSaved(_:receiver:)`, `fullyTranscribe(_:receiver:)`, `summarize(_:receiver:)`, `switchVariant(_:to:)`,
  `renameMeeting(_:to:)`, `SettingsRouting.shared.go(to: .aiAndKeys, anchor: .provider)`.
- Produces:

```swift
struct MeetingPageHeader: View { init(meeting: RecentMeeting, content: MeetingPageContent, editor: MeetingTitleEditor, userNames: Set<String>) }
struct MeetingStateCards: View {
    enum Place { case underFacts, aboveTranscript }
    init(meeting: RecentMeeting, content: MeetingPageContent, runs: [AfterSummaryStep], place: Place)
}
/// The lines of `MeetingText.newSummary`, grey, for a card and for "…".
struct NewSummaryLines: View { init(cloud: MeetingText.CloudLine?, runs: [AfterSummaryStep]) }
struct MeetingCoverMenu: View { init(meeting: RecentMeeting, hasSummary: Bool, scrollToRating: (() -> Void)?) }
/// "The summary can't be read." or "The transcript can't be read.", Show in Finder, the saved text; or "No words were heard."
struct MeetingPartNotice: View { init(_ text: String, savedText: String? = nil, file: URL? = nil) }
struct MeetingRating: View { init(meeting: RecentMeeting, isWide: Bool) }   // nothing when there is nothing to ask
// CoverController
func dismissFailure(in dir: URL)
func closeRating(in dir: URL)          // Cancel after Rate This Cover… on a rated cover; writes nothing
// RecordingController
@discardableResult public func renameMeeting(_ meeting: RecentMeeting, to newTitle: String) -> String?   // why not
```

- [ ] **Step 1: Header.** Title: click → a text field with the text selected, so ⌘C copies it; Return, leaving it, and the page
      going away (another meeting, the window closed) save through `renameMeeting`; Esc doesn't. A refusal is one line under the
      title and the typed text stays. Right-click: Rename…, Copy. When it can't be renamed: selectable text. A pointer over it
      shows a text cursor. VoiceOver: heading, action "Rename". Facts by
      `MeetingFormat` and `MeetingPageFacts.people`, joined with " · ". Info button (`info.circle`, "About this meeting"): a
      popover with Transcript, Version (a picker, when there are two; off while a job runs), Summary, Language, Size, Cover.
      Rows without a value are left out.
- [ ] **Step 2: States.** `MeetingStateCards` draws every row of the States table that stands under the facts or above the
      transcript, `MeetingPartNotice` the ones in the place of a part. One card style:
      quiet fill, radius 12, no border; an orange or red sign only for a failure. Every button that leads to a summary, Try Again
      too, has `NewSummaryLines` under it and passes the `SummaryReceiver` of the same render. If no summary can be
      written now, Write the Summary and the summary's Try Again are off and the reason is in view; transcribing stays on. The
      Cloud's button is off without a key. Such a card asks `refreshProviderStatus()` when it appears. A job's line
      is said by VoiceOver when it changes, but not each percent.
- [ ] **Step 3: Cover.** The corner button and the drawing sign go; `MeetingCoverChip` stays until Task 8, since today's page
      still uses it. The right-click menu on the picture is
      as today; `MeetingCoverMenu` for "…" is the same without the line that names look and engine and without Show in Finder.
      `reopenRating` works for a rated cover too: the row opens with what was saved; Save closes it. The row's small form with
      Edit goes, and its help says "Rate This Cover… in the … menu brings it back."
- [ ] **Step 4: After this meeting** is a section like the others, folded unless an action failed and is not dismissed.
- [ ] **Step 5:** `swift build --package-path app`: builds. Today's page already lacks the corner button: the branch is not
      released between tasks.
- [ ] **Step 6: Commit** `git commit -m "Header, states and cover controls of the meeting page"`

---

### Task 8: The page

**Files:**
- Create: `app/Sources/KleothApp/Views/Meeting/MeetingPageToolbar.swift`, `MeetingPageScroll.swift`
- Modify: `Views/MeetingDetailView.swift`† (rewritten), `Views/SpeakerRenameView.swift`
- Delete: `Views/MeetingSummaryView.swift`, `Views/MeetingAudioPlayer.swift`; `MeetingCoverChip` in
  `MeetingCoverBand.swift`. `KleothPill`, `KleothFlowLayout` and `KleothTierBadge` stay: other pages use them

**Interfaces:**
- Consumes: everything above; `RecordingController.meetingAudioURL(in:)`, `AfterMeetingLink.url(forMeetingId:)`.
- Produces: `MeetingDetailView(meeting:)` as before; `MeetingPageScroll.name = "meeting-page"`, the `identifier` of the page's
  `NSScrollView`; `SpeakerRenameView(meetingDir:transcript:speakerId:)`, which scrolls to and focuses `speakerId`.
  The sheet is presented by a view that stays when another meeting is chosen, never by the page: macOS 26 crashes when
  the view that opened a sheet goes away while the sheet is still opening (found in stage 3, `SettingsRouting.open(_:)`;
  today `MeetingDetailView.swift:103` has that shape). Check it as stage 3 did: choose another meeting 0 to 700 ms after
  the click, in a hidden window. As built: `MeetingDialogs` in `HistoryView.swift` holds the Rename Speakers sheet and the one
  Remove Transcription question, for the list and the page; `MeetingPlayerBar(player:isNarrow:toggle:onPress:)`;
  `MeetingNote.button` ("New Summary" for a summary out of date, else "Try Again").

```swift
@MainActor final class MeetingPageScroll: ObservableObject {
    static let name = "meeting-page"
    private(set) var isFollowing: Bool                       // on by a click on a time, or Play with the transcript on screen;
                                                             // off by scrolling by hand
    var transcriptIsOnScreen: Bool                           // asked when Play is pressed, never watched
}
```

- [ ] **Step 1: Load.** At the start and on every `contentRevision`: `MeetingPageContent(from:)` at once, `ticks.reload()`, and
      the transcript in a detached task that also compares it with the shown one; equal: nothing changes. A result that another
      load has overtaken is dropped. `player.reloadIfReplaced()` on `contentRevision`, `stop()` when the page goes. Sound: nil
      while saving.
- [ ] **Step 2: Order.** Band, header, state cards, summary, tasks, rating, checks, overview, said, state cards above the
      transcript, transcript, After this meeting; bottom padding 78. The player lies over the page, 14 pt above the edge and
      16 pt from the sides, with the page fading out under it. The fade is a mask on the page: a gradient in the window's colour
      shows, since the desktop picture tints a dark window.
      The page's `ScrollView` stands in a `GeometryReader { _ in … }`: the split view asks for the page's ideal size at every change, and
      without it that lays out the whole transcript again. Measured with the real rows, an hour, in a split view: longest pass while
      drawing 249 ms without, 199 ms with a fixed `idealWidth`/`idealHeight`, 89 ms with the `GeometryReader` (first layout 175 ms);
      a new tint 98, 102 and 57 ms. Its width is not used for the column.
      The page must be made anew for another meeting (`.id(meeting.id)`): ticks, result line and drawing belong to one meeting.
- [ ] **Step 3: Playing.** A time click: following on, `player.play(from:)`, focus on the page. When `player.turn`
      changes and it follows: `scrollTo(MeetingTranscriptSection.turnID(_:))` as Task 0 found, 0.25 s, no
      animation with Reduce Motion; a turn not drawn yet is kept until its block is there. A marker view names the scroll view and hears live scrolling; the scroll keys count too. Scrolling is not
      stopped or changed by any of this.
- [ ] **Step 4: Keys**, as Task 0 found: Space, ⌥←, ⌥→, ⇧⌘C.
      - The view with the focus is an AppKit one behind the page (`MeetingPageFocus`), `.onKeyPress` on the page is for selected words.
        SwiftUI's `focusable()` with a `FocusState` worked only for the first meeting opened in a window. With `.focusable()` on the page itself Space is taken from a text field inside it.
      - Act only if that view has the focus or the first responder is an `NSTextView` that can't be edited (selected words); else `.ignored`.
        Text fields, the list and a focused button then keep their keys. No key monitor.
      - The closure of `.onKeyPress` is one for the page's whole life (`MeetingPageModel.press`). A new one at every change of the page
        lays the whole transcript out again: 270 ms for an hour, 760 ms for three, at every percent of an upload. With one: 80 and
        130 ms.
      - Page Up/Down, arrows, Home and End don't scroll by themselves while the page has the focus. Handle them: `pageDown(nil)`,
        `pageUp(nil)` of the scroll view; for the rest `contentView.scroll(to:)` and `reflectScrolledClipView`, and stop following
        there, since these two post nothing. `verticalPageScroll` gets the player's 78 pt more, or a page further skips the lines behind it. Never `scrollLineDown(nil)`: it never came back.
      - ⇧⌘C on an item of a toolbar menu that was never opened does nothing: a hidden button in the page has it.
      - Scrolling: `anchor: UnitPoint(x: 0.5, y: 0.33)` puts the line at a third of the part below the toolbar. A turn already
        drawn: animated. One not drawn yet: the model keeps it (`wanted`) while the normal steps go on, and sets the target in the
        step that draws the block after its own (`TranscriptBlocks.needed(toShow:)`), `scrollTo` in `.onChange` of the target, without
        animation. Another turn replaces it, scrolling by hand drops it. Drawing everything up to it at once stopped the window for
        0.9 s with an hour, 2.1 s with three.
      - `willStartLiveScrollNotification` comes for a trackpad, a wheel without phases, the scroller and `pageDown(nil)`, never for
        our own `scrollTo`. No `.scrollWheel` monitor.
- [ ] **Step 5: Toolbar.** Copy and "…" (`ellipsis.circle`, "More"). "…" in this order: Rename Speakers…, Write the Summary
      (Again), Transcribe On-device, Fully Transcribe in the Cloud, `NewSummaryLines`; Cover ▸; Show in Finder;
      Remove Transcription…, Move to Trash. Items and on/off from `MeetingPageCommands`. The three clicks carry the `SummaryReceiver` of the lines.
      `refreshProviderStatus()` when the page appears. Move to Trash calls `deleteMeeting` at once. Remove
      Transcription… asks through History's `confirmationDialog`; the page has none.
      Paths and Link need their file or folder; a missing file's item is off.
      Task 0: `Text` lines in the menu are grey, whole and not clickable. The longest "Then runs" makes it 657 pt wide, so lines go
      through `MeetingText.menuLines(_:)`, which splits one over 84 characters after a sentence, at a comma or at a space.
- [ ] **Step 6:** `swift build --package-path app`, `swift test`, `swift test --package-path app`: pass.
- [ ] **Step 7: Commit** `git commit -m "The new meeting page"`

---

### Task 9: Pictures

**Files:**
- Modify: `app/branding-src/demo/make-pages-data.ts`, `app/Sources/KleothApp/DemoDirector.swift`†,
  `app/branding-src/demo/make-app-demos.sh`† (time limit, if needed)

- [ ] **Step 1: Meetings.** Existing days get what they can: day 6 four tasks (two ticked; yours, no owner, Tomas; due "Friday"
      and none), overview of three paragraphs, `live-help.json` with two answers. New ones: ticks that can't be read; a summary that
      can't be read, with and without `summary.md`; a transcript that can't be read; a transcript without words; no people and no
      tasks; no sound; only a `mic.recording.aac`; two saved versions; three hours with 2,400 turns; a cover that is skipped.
- [ ] **Step 2: Pictures**, each light and dark, at 660 pt, whole: every row of the States table; the lines with each kind of AI, an
      obstacle and three things that run; the header with
      the title being edited; the info popover's content; a tick just made; the result lines of Add to Reminders; the page while
      playing with a turn tinted and the player over it; the rating row after the tasks; the drawing and both failed cover lines; the
      three-hour meeting at its start and its end. At 440 pt and 1,100 pt: days 5, 6 and 8, and the player.
- [ ] **Step 3: Director.** For the meeting page find the scroll view by `MeetingPageScroll.name`, and fail when there is none. Settings
      and other pictures use the same `detailScrollView` (`:443`) and keep the tallest one.
      `meetingScript` looks for "What each person said". A picture waits until the last block of the transcript is drawn. The
      `rating` script: "saved" is now no row. The smoke test also expects "Tasks" on the meeting page.
- [ ] **Step 4: Run**

```bash
D=$(mktemp -d)
bun app/branding-src/demo/make-pages-data.ts "$D/data"
for S in pages rating; do
  KLEOTH_DEMO_SCRIPT=$S KLEOTH_DEMO_FRAMES="$D/$S" bash app/branding-src/demo/make-app-demos.sh "$D/data"
done
```

  Expected: both exit 0. Look at every picture beside `d-mix-no-cover.png`: nothing cut off, under 11 pt or hidden behind the
  player; the end of the page is above it; the line is true for the state.
- [ ] **Step 5:** Compare `tasks.json` in `$D/data` before and after: unchanged.
- [ ] **Step 6: Commit** `git commit -m "Pictures of the meeting page"`

---

### Task 10: Documents, ticking off, full check

**Files:** `CHANGELOG.md`†, `CLAUDE.md`†, `README.md:289-297`†, `docs/meetings.md:13,38-41`†, `docs/after-meeting.md:106-125`†,
`docs/plans/2026-12-23-redesign.md`† (the places in the last table), unused texts and comments that name
the old page.

- [ ] **Step 1: Changelog**, one line each:
  - Changed: "A meeting's page: summary, tasks, overview, what each person said, transcript, and the player at the bottom."
  - Added: "Tasks can be ticked. The ticks are kept in tasks.json in the meeting's folder."
  - Added: "Add to Reminders on a task, also with the automation off."
  - Added: "A click on a time plays from there, and the page follows."
  - Added: "Write the Summary Again. It sends the transcript to your AI."
  - Added: "The answers of Check that are on the meeting's page."
  - Added: "`kleoth show` and the MCP tools say which tasks are done. Connected AI apps can see it."
  - Changed: "Move to Trash on the page no longer asks."
  - Changed: "Before a new summary, the page says what goes to your AI and which automations then run."
  - Changed: "The Reminders automation looks in all lists, so a task you moved is not added twice."
  - Fixed: "Nothing more is added to Reminders after the time limit."
  - Fixed: "A summary that can't be read no longer hides the transcript."
- [ ] **Step 2: Documents.** `CLAUDE.md`: `tasks.json` under Data, the page's files, `MeetingPageScroll.name`, the follow rule, the
      drawing in steps, Add to Reminders without an entry, the search in all lists, `NewSummaryLines`, who sees ticks, the cover's controls, "Money only in Usage" unchanged,
      one State line. Correct what this makes wrong: the player in the scroll, the band's corner button and chip, "Kleoth does not
      track". README's MCP table: "with whether they are done".
- [ ] **Step 3: Tick off** every row of "Where everything goes" and "States" against the code and a picture. Then every `Text`,
      `Label`, `Button` and `help` of the four old files (`git show main:…`) against the new ones.
- [ ] **Step 4: Full check**

```bash
D=$(mktemp -d)
swift build && swift test
swift build --package-path app && swift test --package-path app
KLEOTH_NO_INSTALL=1 KLEOTH_SMOKE_FRAMES="$D/smoke" bash app/make-app.sh release
bun app/branding-src/demo/make-pages-data.ts "$D/data"
for S in pages settings rating; do
  KLEOTH_DEMO_SCRIPT=$S KLEOTH_DEMO_FRAMES="$D/$S" bash app/branding-src/demo/make-app-demos.sh "$D/data"
done
swift run kleoth show "$(swift run kleoth list --text 'Harbour office' --dir "$D/data" | cut -d' ' -f1)" --dir "$D/data"
git grep -nE 'Per-Speaker Highlights|MeetingAudioPlayer|MeetingSummaryView|MeetingCoverChip' -- app/Sources
```

  Expected: all pass; `kleoth show` prints two tasks with `[x]`; the last command prints nothing.
- [ ] **Step 5: Time in the sound.** An invented 16 kHz microphone lane and a 48 kHz system lane, combined by `Recorder.combine`,
      and one with the old wrong rate rebuilt by `MeetingAudioRepair`: a tone at 60 s is at 60 s in both (a capture test,
      if none has it yet; not the `recombine` tool, which refuses while Kleoth runs). Then a click plays the words it stands beside.
- [ ] **Step 6: Commit** `git commit -m "Docs: the meeting page"`

---

Left for here by earlier tasks:
- `docs/after-meeting.md:118`: Reminders are looked for in all lists, not in "the list".
- `docs/RELEASING.md`: the smoke test needs the screen on and unlocked (blank pictures otherwise).
- Changelog: a damaged `actions.json` crashed Kleoth; a failed Reminders search could make a reminder twice.

### Task 11: Review and release

- [ ] Independent review of the branch against this page: first Review Focus, then the Texts table against the code that sends,
      then the tables of what went where. Fixes with a test that failed first where the code is in KleothCore.
- [ ] The owner reads the Texts table and looks at the pictures before the release.
- [ ] Merge when CI is green. Release by `docs/RELEASING.md` and install it on both Macs.
- [ ] Neither a test nor a picture covers these. Say so in the report to the owner: real clicks, typing and keys; the menus and
      their lines; hover; the sound itself, headphones that connect while it plays; following while someone scrolls; VoiceOver; Reduce
      Motion; dragging the window narrower with a long meeting; a real reminder and macOS's question; "Always" scroll bars; macOS 14
      and 15.
- [ ] Give the user this list, and nothing longer: 1. Open yesterday's meeting, click a time in the middle, scroll away while it
      plays, click another time. 2. Tick two tasks, open another meeting, come back. 3. Add one task to Reminders, twice. 4. Open
      your longest meeting and make the window narrow. 5. Rename a speaker by a right-click on the name.

---

## What differs from the approved design

The only list of departures. The builder keeps it true.

**The owner would notice**

| Approved | Now | Why |
|---|---|---|
| While playing, the page follows | after a click on a time, or when the transcript is on screen | Play at the top would jump away from the summary. |
| Try Again names who gets the transcript | every button that leads to a new summary says what goes (also title, people's names, personal context) and what then runs (cover, automations) | They go today too, and on an old meeting automations turned on since run for the first time. |
| Card "Not transcribed." with two buttons; "…" with plain items | the same lines under the buttons, and in grey in "…" | The sound or the transcript leaves the Mac. |
| Add to Reminders beside "Tasks" | the open tasks the automation would take, without those already added | Otherwise everyone's tasks land in your list. "Everyone's tasks" in Settings changes both. |
| The list is searched, so nothing is made twice | all lists, without looking at capitals. This also changes the automation | A reminder moved to another list was made again. |
| A reminder is never made twice | one you deleted is made again by the button on its task, not by the one in the header | That click means this task. |
| "Reminders is busy." | only when Reminders is what runs, else "Another automation runs for this meeting." | One lock covers all automations of a meeting. |
| "No cover: *reason*" | also "No new cover: *reason*", with ✕ | The old picture can still be there, and the line would stay until Kleoth quits. |
| Sections without content are left out | "No words were heard." for an empty transcript | The page would say nothing. |
| `summary.md` when the summary can't be read | without the transcript in it; and speakers can't be renamed then | It would be there twice (`MarkdownRenderer.swift:55`). Saving names fails today without a word on the page. |
| Rate This Cover… brings the row back | also after a rating, not only after Not now (`CoverController.swift:242`) | The stars are no longer on the page. |
| Transcript drawn later only if it takes over 300 ms | always a moment after the rest, from top to bottom | Three-hour meetings; the window stays usable. |
| Checked during the call: a bold line and the rest | an answer without its one-line reply shows only its text | Not every answer has one. |
| Settings, AI apps: what they read | also says ticks | Something new is read by them. |
| Speed button "1×" in the picture | not there | The design itself leaves it for later. |
| Picture: no title beside Copy and "…" | the title is in the window's bar, as today | The slim bar comes with the cover in stage 5. |

**Only the builder would**

| Approved | Now | Why |
|---|---|---|
| `tasks.json` with each task's text and owner | a code and a date | Not needed to find the task; meeting content in one more file. |
| Summary and transcript fail separately | read separately | One `do` drops both today (`MeetingDetailView.swift:704`). |
| `actions.json`: add only the reminder's id | one new function that changes the raw JSON | `AfterMeetingStore` writes the whole entry again and drops keys it doesn't know. |
| The player's model moves to the page | its clock stays apart | Five times a second it would redraw the page. |
| `DemoDirector` looks for "Action Items" | "Tasks" since 0.10.0 | Only "Per-Speaker Highlights" changes. |
| MCP shortens long tasks | ticks are looked up before | A shortened text has another code. |
