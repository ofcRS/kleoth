# Redesign stage 8: the menu bar and a call

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. One builder per task, one
> independent reviewer for the branch. Steps use checkboxes.

**Goal:** The menu bar window says one thing at a time, starts all three jobs, and shows what is next and what was last. A running
call has a page of its own, with the levels of both sides, and becomes the meeting's page after Stop. The menu bar icon says whether Kleoth
records, works or failed.

**Architecture:** What is shown is decided by pure code in KleothCore with tests: the notice, Latest, Next, the icon, the call's lines, the
microphone's silence, Last time, where the window goes after Stop, one calendar read for a meeting. The app draws it and hears
the capture's events. In the capture itself one thing changes: the microphone's meter takes its loudest channel.

**Tech stack:** Swift 6.4, SwiftUI, AppKit, EventKit as today, Swift Testing, bash. No new dependency.

**Spec:** `docs/plans/2026-12-23-redesign.md`: §3, §4.5, §4.8, §5.2, §5.5, §6.1, §6.3, §8 stage 8, §10. Mockups:
`.scratch/redesign/mock/d-mix-menu.png`, `d-mix-call.png`. Code as of `eccac55` (0.15.0).

## Trial

Done 2026-12-26 outside the repo, with invented meetings. MacBook Air M1, 8 GB, macOS 26.6.2, screen on and unlocked. All windows were
below the desktop picture or behind the owner's windows and never had the keys.

| Asked | Result |
|---|---|
| 1. Menu window, 340 pt | Works. A real `MenuBarExtra`: every change is one change of the frame, done in 9 to 43 ms, the top edge stays, the bottom isn't cut. Heights: idle 416, "2 more today" 469, a notice 477, a long one 517, consent 557, failed start 457, download 466, recording 313, all at once 776 of 870 on this screen. Opened again in another state: the right height from the first frame. |
| The same with an animated height | Bad: the content is higher than the window for up to 211 ms. So the height isn't animated. |
| 2. Dictate from the menu | Partly. `dismiss()` closes the window in 8 to 10 ms and the next click opens it. `close()` and `orderOut` don't: SwiftUI believes it is still open. The window is a non-activating panel, so the earlier app should stay in front all the time. That a dictation then lands in its field needs the keyboard: a check by hand. |
| 3. Levels, ten times a second | Behind other windows, ordered out, on another page and closed: 0 ticks in every 15 s sample, in a debug and in a release build. Made to run unseen, release: main thread 6.5 % of one core, about 6.7 ms a tick, of which the clock is 0.6 %. Watched by the whole page 7.6 %, drawn by a plain `NSView` 5.1 %. |
| 4. Calendar read | Works with a made-up slow store (3 s): two askers 2 s apart got one read and the same answer, the start returned in under 1 ms, a stop and a new start in the middle of the read too, the late answer wasn't kept, nothing ran on the main thread (its longest turn was 13 ms). |
| 5. The page after Stop | Works in the real `MainWindowView`, with the order of `stop()`'s events played by hand. In 65 to 71 pictures of each of six runs, and at every turn of the main loop, there was a call page or a meeting's page, never neither. The page changes in one turn of the main loop. Reading another meeting: page, place and selection stay. Leaving while it is saved: stays where the user went. A stop that fails: the meeting's page. In Dictations: stays there. |
| 6. Icons | Work as template pictures, 1x and 2x, light, dark, blue, orange and accent backgrounds. One box of 20×18 pt, so nothing beside it moves. SwiftUI's `.accessibilityLabel` doesn't reach the button; `NSImage.accessibilityDescription` does. |

**Found on the way.** A meeting's id is its folder's path as the list read it. The capture's folder can be the same one under another path
(`/var` and `/private/var`). Compared as text, the page after Stop fell to the newest meeting. Compare standardized paths, open the listed
meeting's id.

**Not tried:** the levels in a window that can be seen (the owner's window covered the whole screen, so what macOS adds for drawing it is
unknown, and so is the moment it comes back into sight); the icon in the owner's own menu bar; a real calendar, a real call, a real
`stop()`; `dismiss()` on macOS 14 and 15; VoiceOver; Reduce Motion; a click on a row while the call page is open.

## Review of this plan

Reviewed 2026-12-26. Every point was checked against the code, and none was wrong.

| Point | Now in the plan |
|---|---|
| Next's Record would show the wrong event | The page shows the event of the click, however far ahead. Stop decides with the matcher. |
| Stop's calendar answer was empty, or waited for ever | The finished answer goes with the stop. Without one: one read, 3 s. |
| A meeting could vanish after Stop | Found by path, then by folder name; else the page says where it is. A stop without a folder ends the page too. |
| Failures only the menu's status line said | They are in the window's notices. |
| Notices | A waiting update shows while recording. ✕ belongs to what it closed. Broken settings can be closed. |
| False "No sound from your microphone." | The meter takes the loudest channel. |
| Order of tasks | The calendar and the call's record come before the menu. |
| Icon | Recording is passed directly; the dot counts notes, not states. |
| Glass check | Without a place compared in each direction it ends as incomplete. |
| Small ones | The microphone's name from the recorder's own pick, off the main thread; more events for `CallPlace`; "Dictation is off." only when that is known; texts; no second click for macOS 14 and 15; Record Screen during a meeting. |

## Global Constraints

- macOS 14.4. No macOS 15 call without a way for 14.
- **A hot microphone is always seen, and nothing here touches it.** `RecordingController.start()` keeps having no `await` before
  `isRecording = true`. What hears `.started` and `.finalizing` assigns a value and starts a task, nothing else. No reading of files or
  the calendar in it. The pill's bar doesn't depend on the page or the menu.
- Consent only in `RecordingController.start()`. Every new button calls `start()`.
- No new permission, and no question for one except by the click that asks today (calendar card, Accessibility notice).
- Nothing is sent anywhere by this stage. No call's title, person, answer or summary in a log.
- Small: what the design says and nothing more.
- Every text is in KleothCore with a test: `MenuText` (new), `MeetingText`, `WindowText`. No emojis.
- The repo is public: invented names only. Never read `~/Kleoth`, the Keychain, `.env` or `config.json`. Never touch the installed app. No
  window is ordered to the front.
- A new KleothCore file is invisible to a warm app build until `rm -f app/.build/arm64-apple-macosx/debug/description.json`.
- `CHANGELOG.md` and `CLAUDE.md` are edited in Task 10 only.

## Decisions

### The menu bar window

**What is in it, from the top**

| Kleoth is | Shows |
|---|---|
| idle | consent if it isn't given, one notice, Record Meeting, a failed start, the download, Dictate and Record Screen, Next, Latest, the last line |
| recording a meeting | title, "Since 15:30 · Zoom", the time, Stop; a waiting update; Record Screen; Latest; the last line |
| recording the screen | "Recording the screen", the time, Stop; Record Meeting; Latest; the last line |
| recording both | both blocks, the meeting first; Latest; the last line |
| saving a meeting | as idle; the meeting stands first in Latest with "Saving…" |
| saving a screen recording | as idle; Record Screen is off and says "Saving…" |

The last line: Open Kleoth, Settings…, Quit. Quit's two texts and its question stay word for word.

**One notice** (`MenuNotice.first`). The first that is true, in this order:

1. settings can't be read
2. a setting wasn't saved
3. a meeting was left in another folder (the first of them)
4. dictation is on without Accessibility
5. the pill is hidden
6. the calendar card
7. an update: one that waits to be installed, else one that is available

Without a way to put it away, a refused Accessibility would hide the update for ever. So 4, 5 and 7 have ✕. It holds until Kleoth
quits, and only for what it closed: Accessibility, the pill hidden until this time, this version of the update and whether it is available or waits. 3 and 6
keep Dismiss and Not Now. 1 goes when it is fixed, except when the settings are broken (nothing to ask for): then it has ✕ too. 2 goes when it is fixed.

While something records there is one notice at most: the update that waits for the end of it ("Kleoth 0.17.0 installs after the meeting recording, then
reopens."). The others wait: Allow Access opens a password question, and that doesn't belong in a call. In demo mode there is none except those a
script puts in.

Settings shows Kleoth's version and Check for Updates also while the settings can't be read. An update may be the way out.

**Record Meeting** is large. Under it, equal in width, Dictate and Record Screen. Dictate is off with "Dictation is off." when it is. While the
settings can't be read it is off without that sentence: nobody knows then, and the notice above says why.

**A failed start** is red under the buttons until the next try, for a meeting (`startFailure`) and for the screen (today
`lastStopDetail`, which also held notes about good recordings: these go to their file, below).

**After Stop** in the menu its starts do nothing for 1 s (`AfterStop`): Record Meeting comes to where Stop was. The screen's Stop waits as long after the meeting's, which always works. Only there; the shortcut, the pill and links
start at once.

**Next** comes from `upcomingEvents` (all of today's, read when the window opens, only with calendar access). One row, Record,
"5 more today", which opens up to three in place and becomes "Show Less"; what isn't listed is still counted beside it ("3 more today"). `CalendarLookup.Upcoming` gets the people's names; an event that isn't the
user's is no row today either. An event that has ended while the window is open goes. Nothing next: the section isn't there.

**Latest** (`MenuLatest`):

- The three newest meetings: title, then "Today, 13:30" and either the state's words (`MeetingCondition`) or "2 tasks for you". The tasks come from the one
  `MeetingListFacts` that the window uses, for these rows only, off the main thread.
- If something failed in an older meeting and hasn't been dismissed, the newest such meeting takes the third place. Else the dot on
  the icon could not be explained from here.
- The last dictation: its first words in one line, "Dictated today, 14:12", Copy. While a meeting or the screen records: only "Dictated today, 14:12" and
  Copy, since the screen may be shared (`MenuLatest.showsWords`, the one place). Without words (it failed): "Dictation not transcribed", no Copy. Only the newest day's file is read. Dictation off and none there: no row.
- The last screen recording, if it is newer than the third meeting (or there are fewer than three). Right-click: Show in Finder, Copy Path.
- A click opens the meeting, the dictation or the recording in the window. "Show all 28 meetings…" goes: Open Kleoth does it.

**What goes from here, and where it is:** version and Check for Updates (Settings → General and the app menu have both already),
the status line (states are on the rows; `statusMessage` itself stays for Shortcuts, consent and the page), five recent meetings (three), the
badge "Cloud" (the meeting's info button).

**What the status line said and nothing else did** goes to the window's notices, with ✕: "Could not delete", "Could not remove transcription", "Could not
rename speakers", "Skipped … still transcribing" and "… is still transcribing: rename its speakers when it finishes". One line, the newest, gone with the next try
that works. The words stay. `kleoth://summarize-latest` that starts nothing brings the window and says why there; Shortcuts still gets the words in its dialog.

**The height isn't animated.** No `withAnimation` around anything that changes it.

### Dictate

1. The button calls `dismiss()`.
2. Every 20 ms, for at most 0.5 s: is our window gone, and is another app in front? (`EarlierApp.isReady`, pure.)
3. Then `startHandsFreeFromPill()`, unchanged: the same checks, the same faults on the pill, the target taken there.

After 0.5 s it starts all the same: with Kleoth in front the words go to the clipboard, as today. A second click in that time does nothing. If something
began to record or dictate meanwhile, the pill's own rules answer.

### The icon

| State | Picture | VoiceOver |
|---|---|---|
| idle | the lyre | Kleoth |
| a meeting or the screen records | `record.circle` | Kleoth, recording |
| a meeting or a screen recording is saved, waits, is transcribed or summarized | the lyre with three dots at its foot | Kleoth, working |
| something failed and wasn't dismissed | idle or working, with a dot at the top right | Kleoth, something failed · Kleoth, working, something failed |

Recording comes before everything and has no dot. The dot counts every failure that wasn't dismissed, however old, in any listed meeting: a note `.failure` or
`.notSent` of its `MeetingCondition` (`MenuBarIcon.counts`, the one place). Not the state: a meeting whose second transcription failed is ready and still has the
note, and ✕ on it takes the dot away. It doesn't count a missing microphone, covers, automations or dictations: they say it at their own place. It is the menu
bar's colour, not red as in the mockup: a template picture has no colour, and a coloured one is wrong in a tinted bar.

The label view keeps its other job: it opens the welcome, main and consent windows. It gets "a meeting records" and "the screen records" passed from the
scene, as now: nothing stands between a hot microphone and its sign. Only working and failed come from a small object that publishes a change, so a
redraw of the label doesn't walk through 600 meetings. `@Published` tells before the value is there, so that object reads one turn later.

### The call

**One record of it** (`LiveCall`): folder, start, title, app, people, recording or saving. A small app object, `LiveCalls`, hears the capture's
events and holds one per folder, since a new meeting can start while the last is saved. The strip, the menu and the page read it. Its
context is taken from `liveMeetingFacts()` at the start, with the calendar's answer, and when the page comes into sight. The microphone's name is that of the
device this recorder was started with (`Recorder.inputDeviceId`), not of today's setting, and is read off the main thread.

**The strip** gets the title over "Recording · 18:25", and a click opens the call page. Stop stays its own button. The strip is
the list's row for the call; the list gets no second one.

**The page** takes the page's place in Meetings:

- Title (22 bold): the event's, else "Meeting at 15:30". Under it "Since 15:30 · Zoom · Odile, Bram, Tamsin". A long title wraps.
- The time, 44 pt, and Stop. After Stop "Saving…" in the time's place, same height, no button, the levels gone.
- You with the microphone's name (`InputDevices.resolvedName`), Them with the app's name, else "This Mac's sound". 90 levels each,
  newest right.
- "Checked during this call", closed: "3 answers". Read again when `LiveCheckController` finishes a press, off the main thread, with
  `CheckedAnswer`. Ready but nothing asked: only "Press ⌥⌘A to check something". Not there when Check that is off.
- "Last time: Tuesday, 22 December", closed. Open: that summary and its open tasks, as text.

Both are closed when the page is first shown for a folder and forgotten with it: `.id(call.folder)`. Opened, closed or left is never written
down.

**Levels** (`CallLevels`). Ten times a second `meetingLevels` is read, shaped as the pill does it (`PillGeometry.normalizedLevel`), and put into an object
that only the two bars watch, not the page. It runs only while the page is in a window that can be seen
(`NSWindow.occlusionState`, looked at when the view gets its window and at each change). Leaving the page, another section, closing the
window: it ends. The page's clock stops with it. A level that hasn't changed for a second is drawn as none: the meter keeps the last
buffer's level, so a dead capture would look like sound.

**"No sound from your microphone."** after 60 s in which each reading was under −80 dBFS or didn't change. A quiet room is louder than
that, a muted or lost microphone isn't. Only what the page has seen counts: covered for a minute, it starts again. It goes with the first
sound. It is text on the page, nothing else happens.

The microphone's meter read only its first channel, while the file mixes all of them. A person on the second channel of two would have been told there is no
sound. So the meter takes the loudest channel (`LevelWord.storeLoudestRMS`, `KleothCapture`), and the pill's bar gets the same. Nothing else in the capture changes.

**Reduce Motion:** the bars have no animation in either case. **VoiceOver:** "You, MacBook Air Microphone, sound" or "no sound" for the last second, no live region.

### The calendar, once

`MeetingCalendar` (core, no EventKit): the first asker for a folder starts the read, everyone else gets the same task. The answer isn't one event but all that
were near (`CalendarEvents`), so who asks later, with the app known, chooses again from the same answer. One read for a call.

- 2 s after `.started`, `LiveCalls` asks, if calendar access is given. Check that's setup asks at once, as today; then the later ask gets that answer.
- Check that's preparation (20 s) and the page ask too and get the same answer. Today there are two reads with Check that prepared, one with Check that alone, none
  without it.
- **The page shows the event of the click.** Next's Record pins its event, and the page takes its title, people and Last time from it, however far ahead it is. The
  matcher takes a pin only up to 15 minutes ahead, so "15:30, in 26 minutes" would have shown the block that runs now. The read reaches to that event. Check that
  is told what the matcher chooses, as today.
- **Stop** (`MeetingCalendar.atStop`): the finished answer goes into `EndingRecording`, and the matcher chooses from it with the end known. An answer still on its way
  isn't waited for. Then one read, for 3 s at most (`withDeadline`; `withTimeout` can't end a read that hangs), then the meeting is saved without it. The same read when nothing in the finished answer fits: the
  event can have been made during the call.
  "Saving…" stands meanwhile. Transcribe looks for a missing title again as today, now also for 3 s at most.
- Quit takes the finished answer in the same way. Its read ends after 3 s, within the 5 s a quit waits.
- Without access, or in demo mode: no task, no `EKEventStore`, no question.

### After Stop

`CallPlace` (core) holds the folder the page is about and decides at each event. The app only does what it says and never calls `MainWindow.show`: that brings the
window to the front, over the call.

| Event | Call page open for it | Else |
|---|---|---|
| `.finalizing` | "Saving…" | nothing |
| `.saved`, `.stopFailed` with a folder | the list is read; the meeting with this path, else with this folder name, is selected and the call page goes, all in one turn | nothing |
| the same, not listed, folder there | "Saving…" stays until the list changes, 2 s at most; found then: as above; else "Saved in …" with Show in Finder | nothing |
| the same, folder gone | the page that was there before the call page | nothing |
| `.stopFailed` without a folder | the page that was there before | nothing |
| a meeting picked, a link, a found row | the call page goes | – |
| another section | the call page isn't seen; it is there again on the way back while the call runs | – |
| Tasks for You, Show All, the filter | the call page stays | – |
| a title renamed in the list, or being edited | the call page stays; at the end the meeting opens and the field keeps the keys | – |
| ⌘K open | the page changes behind it and the panel keeps the keys | – |
| the window closed | the call page goes | – |
| `.started` of another meeting | stays at the one that is saved; the strip shows the new one | nothing |

"Not listed" doesn't mean that nothing was recorded: settings that became readable during the call move the meeting home, and the output folder can be changed
meanwhile.

A call page never opens by itself. While it is open no row of the list is marked; the selection behind it is kept.

### Last time

After the calendar's answer and only when the page is first in sight: `ContextMeetingScan.scan` and `EarlierMeetings.pick(limit: 1)` off the
main thread. No event: nothing. The rule that everyone here was in it is the one personal context uses, untouched. Open tasks are those not ticked; ticks that
can't be read: all tasks. Works with personal context off. Not in demo mode, except what a script puts in by hand.

### A screen recording's note

`ScreenRecordingRecord.note`, optional. `ScreenRecordingNote` (core) makes the sentence from the summary, and it is written with the
first sidecar in `handleFreshRecording`; the transcription keeps it. Its page shows it as one line under the chips. Kleoth 0.15 and older ignores it,
and drops it when it rewrites the file.

## Privacy

| Thing | Rule | How it is kept |
|---|---|---|
| Answers, Last time | closed until clicked, closed for the next call | state in the view, by folder; the `menu` script opens both, starts another call and looks |
| Last time | only meetings everyone here was in; stays on this Mac | `EarlierMeetings.pick`; no network or AI type in `CallPage.swift` |
| Calendar | read only with access, never asked for on the page | `CalendarStore` as today; asked only by the card's button |
| Title, people | in the window and the menu; not in the log, the icon's words or a notification | the script looks for the invented title in the process's log |
| The last dictation | in the menu only while that is open | not read before |
| Demo mode | no calendar, no `EKEventStore`, no dictation, no recording, no Last time, no Accessibility question | the gates that are there, and one for each new button |
| `~/Kleoth` | one new optional key, `note`, in a screen recording's `.json` | – |

## What can go wrong in a real meeting

| Fault | Then |
|---|---|
| The calendar hangs | the page keeps "Meeting at 15:30"; the recording doesn't know; Stop waits 3 s for it, then saves |
| The page crashes or hangs the main thread | the sound goes on: both lanes write on their own threads, and the launch pass finishes them. So nothing on the page may read files on the main thread. |
| The levels stand still | drawn as no sound, and said after 60 s |
| The headset changes during the call | the name is read again when the page comes into sight and every 10 s |
| Stop is pressed twice (page, strip, menu, pill) | as today: the second does nothing |
| A new meeting starts while one is saved | two calls, by folder; each page ends with its own |
| The window is closed during the call | the page is gone, the pill's bar and the icon stay |
| Quit during the call | as today, with the calendar's answer from the call; the page isn't asked |
| The settings can't be read | recording works as today; the title is there if calendar access is |
| A start fails | the reason is in the window and in the menu |

## Texts

Existing texts that move without a change (consent, settings, a meeting elsewhere, calendar card, waiting update, download, Quit) aren't here.

`MenuText`:

| Name | Text |
|---|---|
| `recordMeeting`, `dictate`, `recordScreen`, `stop` | Record Meeting · Dictate · Record Screen · Stop |
| `next`, `latest` | Next · Latest |
| `more(2)`, `less` | 2 more today · Show Less |
| `record` | Record |
| `when(event)` | 15:30, in 26 minutes · 15:30, in 1 minute (also the last seconds: rounded up, never 0) · 17:00 (an hour or more ahead) · Now, since 15:30 |
| `day(date)` | Today, 13:30 · Yesterday, 13:30 · 22 December, 13:30 |
| `tasksForYou(2)` | 1 task for you · 2 tasks for you |
| `dictated(date)` | Dictated today, 14:12 · Dictated yesterday, 14:12 · Dictated 22 December, 14:12 |
| `dictationFailed` | Dictation not transcribed |
| `copy`, `copied` | Copy · Copied |
| `screenRecording(length)` | Screen recording, 2:14 |
| `dictationOff` | Dictation is off. |
| `recordingScreen`, `saving` | Recording the screen · Saving… |
| `accessibility`, button | Dictation needs Accessibility. · Allow… |
| `pillHidden(until)`, button | The pill is hidden until 16:00. · Show Now |
| `update(version)`, button | Kleoth 0.17.0 is available. · Update |
| `dismiss` (✕) | Dismiss |
| `icon(state)` | Kleoth · Kleoth, recording · Kleoth, working · Kleoth, something failed · Kleoth, working, something failed |

`MeetingText`:

| Name | Text |
|---|---|
| `callTitle(start)` | Meeting at 15:30 |
| `callLine(call)` | Since 15:30 · Zoom · Odile, Bram, Tamsin |
| `you`, `them` | You · Them |
| `macSound` | This Mac's sound |
| `noMicrophoneSound` | No sound from your microphone. |
| `level(name, device, sound)` | You, MacBook Air Microphone, sound · You, MacBook Air Microphone, no sound |
| `checkedDuringCall` | Checked during this call |
| `answers(3)` | 1 answer · 3 answers |
| `pressToCheck(keys)` | Press ⌥⌘A to check something |
| `lastTime(day)` | Last time: Tuesday, 22 December |
| `noOpenTasks` | No open tasks. |
| `savedIn(folder)`, button | Saved in “Calls”, not in your meetings folder. · Show in Finder |
| `openCall`, `stopRecording` (VoiceOver) | Open the call · Stop recording |

`ScreenRecordingNote`, words of today made into sentences:

| Text |
|---|
| The display was disconnected, and the recording stopped. |
| Without a microphone. · Without a microphone: not allowed in macOS. |
| The microphone dropped out at 3:12. · The microphone was gone for 1.2 s at 3:12. |
| Recovered after Kleoth quit. |

Failed screen starts, red in the menu: "Quit and reopen Kleoth to record the screen." · "Screen Recording isn't allowed." · "Not enough free disk space." · "Nothing was recorded." ·
"Saving took too long. Kleoth looks at the file when it opens again."

## Where everything goes

| Part | File |
|---|---|
| Notice, Latest, Next | `Sources/KleothCore/MenuBar/MenuNotice.swift`, `MenuLatest.swift`, `MenuNext.swift` (new) |
| Icon's state, the wait before Dictate, the second click on Stop | `MenuBar/MenuBarIcon.swift`, `EarlierApp.swift`, `AfterStop.swift` (new) |
| Texts | `Setup/MenuText.swift` (new), `Setup/MeetingText.swift` |
| The call, Last time | `Page/LiveCall.swift`, `Page/LastTime.swift` (new) |
| Levels, silence | `Page/CallLevels.swift` (new) |
| Where the window goes | `Window/CallPlace.swift` (new) |
| One calendar read, Stop's rule | `Meetings/MeetingCalendar.swift`, `CalendarEvents.swift` (new) |
| The loudest channel | `app/Sources/KleothCapture/ScreenRecording/LevelWord.swift`, `MicCapture.swift` |
| What the status line said | `RecordingController.swift` (`windowMessage`), `Views/Window/WindowPieces.swift` |
| The note | `ScreenRecording/ScreenRecordingNote.swift` (new), `ScreenRecordingRecord.swift` |
| The menu | `app/…/Views/Menu/MenuView.swift`, `MenuNotices.swift`, `MenuLatestRows.swift`, `MenuRecording.swift`, `MenuModel.swift` (from `Views/MenuView.swift`) |
| The icon | `app/…/MenuBarIconView.swift` (from `KleothApp.swift`), which draws the other states over today's picture |
| The call | `app/…/Meetings/LiveCalls.swift`, `Views/Window/CallPage.swift` (new), `WindowPieces.swift`, `MainWindow.swift`, `MainWindowView.swift` |
| Checks | `app/…/DemoMenuChecks.swift`, `DemoCallChecks.swift` (new), `DemoCoverChecks.swift`, `DemoGlassControl.swift` (new) |

## What stays unchanged

`start()`, `stop()` up to its calendar read, both captures, the lanes, quit up to its calendar read and the launch pass; the pill, its bar, menu and faults; call
detection; Check that's presses, card, preparation time and what they send; `meta.json`; `kleoth` and MCP; Shortcuts and `kleoth://`, but for where `summarize-latest` says why it didn't start; the
consent window; Settings, but for the version while the settings can't be read; the meeting page after a call.

## Known limits

- The saved title of a meeting without an event stays "Recording · Zoom · Dec 26, 15:30", so the title changes after Stop.
- The minute of silence starts when the page is seen, not when the call began.
- The menu window can't be higher than the screen. All at once it needs 776 pt; a screen with less cuts its end, as today. Notices one at a
  time make that rarer.
- The strip's clock runs also when nobody sees it (0.6 % of one core, as today).
- A calendar event that is added or changed after the read isn't seen at Stop if the first answer already had a match. A meeting without a title from the calendar is looked up again by Transcribe, as today.
- A failure that couldn't be written into `status.json` (a full or locked disk) is said on the meeting for this launch and has no dot.

## Review Focus

1. Nothing between the click and `isRecording = true` got longer; no `await`, file or calendar read there or in the observers.
2. The bar of the pill and the icon say "recording" in every state of window and menu.
3. No tick while the page can't be seen, after closing and opening the window ten times.
4. The late answers: calendar, answers, Last time, for a call that ended or another one.
5. Answers and Last time closed in every new call, also in a window that stayed open.
6. The folder is compared by standardized path everywhere, and after Stop by its name too.
7. Everything the old popover had is in the table above or in its new place.

---

### Task 1: The menu's rules and texts (core)

**Files:** `MenuBar/*.swift`, `Setup/MenuText.swift`; tests `MenuNoticeTests`, `MenuLatestTests`, `MenuBarIconTests`, `EarlierAppTests`, `MenuTextTests`.

- [ ] **Step 1: Failing tests.** Notice: each alone; all at once gives the first; put away one by one gives the order of the table; ✕ on 4, 5, 7 and on broken settings only. Latest: 0, 2, 3, 5 meetings; an older failed one takes the third place, a dismissed one doesn't, one among the
      three changes nothing; a screen recording older, newer and equal to the third; a dictation without words. Next: none, one, three, one that has ended, one
      that runs, exactly 60 minutes. Icon: all combinations of recording, working, failed. Wait: window open, gone, Kleoth in front, 0.5 s over. Texts: length and
      singular. While recording: only a waiting update. ✕ on one version, time or kind of update doesn't close the next. The dot: a ready meeting with a failed second
      transcription. The dictation's words: gone while something records.
- [ ] **Step 2: Run** `swift test --filter 'Menu|EarlierApp'`. Expected: doesn't compile, then red.
- [ ] **Step 3: Build.** Values in, values out: no date from the clock inside, no AppKit.
- [ ] **Step 4: Run** all core tests. **Step 5: Commit** `git commit -m "Menu bar: which notice, Latest, Next and the icon's state"`

### Task 2: The call's rules (core)

**Files:** `Page/LiveCall.swift`, `Page/LastTime.swift`, `Page/CallLevels.swift`, `Window/CallPlace.swift`, `Meetings/MeetingCalendar.swift`, `MeetingText.swift`; tests for each.

```swift
public struct CallLevels: Sendable, Equatable {          // one for each side
    public static let shown = 90, silence = 600          // readings
    public mutating func add(_ level: Double)            // raw; the same one ten times in a row counts as none
    public mutating func pause()                         // not seen: the silence starts again
    public var bars: [Double]; public var hasSound: Bool; public var isSilent: Bool
}
@MainActor public final class MeetingCalendar {          // no EventKit
    public func events(for folder: String, read: @escaping @Sendable () async -> CalendarEvents?) async -> CalendarEvents?
    public func finished(_ folder: String) -> CalendarEvents?      // never waits
    public func ended(_ folder: String)
    public nonisolated static func atStop(_ finished: CalendarEvents?, seconds: Double = 3, read: …) async -> CalendarEvents?
}
```

- [ ] **Step 1: Failing tests.** Levels: 599 and 600 quiet readings; one sound in between; `pause` in between; a level that stands still; −80 dBFS from
      both sides; NaN. Calendar: two askers one read; the app known later: another event from the same read; ended in the middle: not kept; the next meeting isn't
      given the last one's answer; without access asked again. An event pinned 26 minutes ahead with a solo block running: the page's is the pinned one, Stop's the
      matcher's. Stop: a finished answer and no read; none and a read that never ends: back after the deadline, without it. Place: each row of "After Stop", with
      `/var` and `/private/var`, moved to another folder, listed late, never listed. Last time: a series, the same people, someone here who wasn't there, no event, no summary, unreadable ticks, itself never.
- [ ] **Step 2: Red. Step 3: Build. Step 4: All core tests. Step 5: Commit** `git commit -m "Call page: levels, one calendar read, where Stop leads"`

### Task 3: The note of a screen recording

- [ ] **Step 1: Failing tests.** Each sentence; the longest gap; a short one says nothing; the record with and without `note` both ways through
      the store; a transcription keeps it. **Step 2: Build** in core, `handleFreshRecording` and `RecordingDetailView`. `lastStopDetail` keeps only
      failures. **Step 3: Commit** `git commit -m "Screen recordings: the note stays with the recording"`

### Task 4: The call's record and the calendar (app)

- [ ] **Step 1: Failing test** in `KleothCaptureTests`: sound on channel 2 of 2 and on channel 3 of 3 is heard, interleaved or not. Then the meter.
- [ ] **Step 2:** `LiveCalls`; the calendar through `MeetingCalendar` for it, Check that's setup and its preparation; Stop's rule; `EndingRecording` carries the
      finished answer. **Commit** `git commit -m "One calendar read for a call, and Stop never waits for it"`

### Task 5: The menu bar window (app)

- [ ] **Step 1:** Split `Views/MenuView.swift` without a change in what it shows. Build. Commit.
- [ ] **Step 2:** The new content. Facts, dictation and Next are read when the window opens, off the main thread; `.onDisappear` ends the clocks.
- [ ] **Step 3:** Dictate with `dismiss()` and the wait.
- [ ] **Step 4:** The `menu` demo script, first part: a real `MenuBarExtra` scene below the desktop picture, as in the trial. For each state and
      each change: one change of the frame, the same top edge, the last line inside. The window is closed: no clock runs.
      Red once by putting `withAnimation` around a notice.
- [ ] **Step 5: Tick off** today's `MenuView.swift` line by line against "The menu bar window". **Commit** `git commit -m "Menu bar: one notice, three jobs, Next and Latest"`

### Task 6: The icon (app)

- [ ] **Step 1:** Pictures of the lyre working, with a dot, and both, 1x and 2x, from a script next to the one of today's glyph. Loaded with
      `KleothAssets.url`. `accessibilityDescription` on each.
- [ ] **Step 2:** The label view shows them and still opens the three windows, checked by the `smoke` script and the first run flag.
- [ ] **Step 3: Commit** `git commit -m "Menu bar icon: working and failed"`

### Task 7: The call page (app)

- [ ] **Step 1:** The window's notices say what the status line said.
- [ ] **Step 2:** The strip, the page, levels, silence, answers, Last time.
- [ ] **Step 3:** `CallPlace` in `MainWindow`; the list without a mark while the call page is open; `closed()` forgets it.
- [ ] **Step 4:** The `menu` script, second part, in the real window with a made-up recorder: the six runs of the trial with a picture every 25 ms, no empty
      page; a real click on a row while the call page is open; both sections closed in the next call; ticks counted while covered, ordered out, on another
      page, closed, and running again when seen. Can't be seen because another window is over it: "not checked", with that reason.
      Red once by comparing the folder as text, and once without the look at `occlusionState`.
- [ ] **Step 5:** The levels measured again as in the trial, release build. Over 8 % of the main thread: plain layers instead of `Canvas`.
- [ ] **Step 6: Commit** `git commit -m "A page for the running call"`

### Task 8: The `page` script's check of the buttons' glass

On an unlocked screen it fails now and then. A bare window without our code gets stuck at the same changes: 30 of 30 pairs agreed, 12 stuck
in both. So the fault is macOS's, and the check compares.

- [ ] **Step 1:** `DemoGlassControl`: a window with a coloured top, 3,000 pt of background and two toolbar menus, the same size, title bar and appearance as ours. It
      is made in the same run and scrolled in step with ours.
- [ ] **Step 2:** At each place both have 40 s, and once more after a scroll away.

| Ours | Control | Result |
|---|---|---|
| follows | any | ok |
| doesn't | follows | fails |
| doesn't | doesn't | "not checked: macOS doesn't change the glass of a bare window either" |
| doesn't, screen locked | any | "not checked", as today |

      The check that Copy and "…" can be read (4.5) runs only where ours followed; else it is "not checked" for the same reason.
      At least one place where ours and the control both changed to light and one where both changed to dark, else the script ends as "incomplete" (status 3),
      not as passed: a control that never follows would let everything through.
- [ ] **Step 3: Red on purpose.** An opaque background behind our two buttons, so their glass can't change: the script must fail where the
      control follows. Undo, run again. Three runs of `page` on an unlocked screen.
- [ ] **Step 4: Commit** `git commit -m "Page checks: compare the buttons' glass with a bare window"`

### Task 9: Pictures

Light and dark, by the `pages` script, looked at one by one, not committed.

- Menu: idle; nothing recorded yet; consent; each of the seven notices; a failed start; the download; "2 more today" open; an event that runs; a
  dictation without words; an older failed meeting in the third place; recording a meeting; the screen; both; saving; the longest titles.
- Icon: five states on light, dark and tinted, 1x and 2x.
- Call page: at the start without an event; with title and people; no sound; Check that ready, with one and with three answers, open; Last time closed
  and open, without open tasks; Saving…; 760, 1,180 and 1,600 pt; the longest title.
- The strip with a short and a long title at the narrowest list.
- A screen recording with its note.
- [ ] **Commit** `git commit -m "Pictures of the menu bar and the call page"`

### Task 10: Documents and full check

- [ ] **Step 1: Changelog**
  - Added: "A page for the running call: the time, both sides' sound, answers of Check that, and the summary from last time."
  - Added: "Dictate from the menu bar."
  - Added: "The menu bar icon shows when Kleoth is working and when something failed."
  - Added: "With calendar access, Kleoth reads the event at the start of each recording for the call's title and people. It stays on this Mac."
  - Changed: "The menu bar shows one notice at a time, the next event and the latest three meetings."
  - Changed: "Version and Check for Updates are in Settings → General."
  - Changed: "What went wrong in a screen recording stays with it, on its page."
- [ ] **Step 2: `CLAUDE.md`**

| Place | Change |
|---|---|
| Commands | the `menu` script |
| Architecture, KleothCore | `MenuBar/`, `LiveCall`, `LastTime`, `CallLevels`, `CallPlace`, `MeetingCalendar`, `MenuText`, `ScreenRecordingNote` |
| Architecture, KleothApp | `Views/Menu/`, `LiveCalls`, `CallPage`, `MenuBarIconView` |
| Data on disk | `note` in a screen recording's `.json` |
| Decision, new: "The menu bar and the call page" | the order of notices; what the dot counts; levels only while seen; both sections closed; one calendar read |
| Decision "Calendar deeper" | the read 2 s after each start; Stop takes its answer, else reads for 3 s |
| Gotchas, new | `MenuBarExtra`: close with `dismiss()`, no animated height, VoiceOver reads the picture's description; a meeting's id isn't always the folder's path as text; the meter keeps its last level |
| Tests' numbers, State | update |

- [ ] **Step 3:** `docs/meetings.md`, `README.md`'s words about the menu bar, the design's places from the last table.
- [ ] **Step 4: Full check** on an unlocked screen, with nobody at the Mac

```bash
D=$(mktemp -d)
swift build && swift test
swift build --package-path app && swift test --package-path app
KLEOTH_NO_INSTALL=1 KLEOTH_SMOKE_FRAMES="$D/smoke" bash app/make-app.sh release
bash app/pill-film-check.sh --quick
bun app/branding-src/demo/make-pages-data.ts "$D/data" --window
for S in menu call window page find cover pages rating settings; do
  KLEOTH_DEMO_SCRIPT=$S KLEOTH_DEMO_FRAMES="$D/$S" caffeinate -d -u -i -s bash app/branding-src/demo/make-app-demos.sh "$D/data"
done
```

- [ ] **Step 5: Commit** `git commit -m "Docs: the menu bar and the call page"`

### Task 11: Review and release

- [ ] Independent review of the branch against this page, Review Focus first. Fixes in KleothCore with a test that failed first.
- [ ] The owner looks at the pictures before the release.
- [ ] Merge when CI is green. Release by `docs/RELEASING.md`, install on both Macs.

**For the owner, five things:**

1. A real call with a calendar event: open the red strip. Title and people come after some seconds, both lines move. Cover the window and come back. Stop: "Saving…", then the
   meeting.
2. In a text editor, click Dictate in the menu bar and speak: the words land there.
3. During a recording with the call page open, mute the microphone for a minute: "No sound from your microphone."
4. Stop a recording while reading another meeting: that page stays.
5. The icon in your own menu bar: while it transcribes, and after a failure until ✕.

## Made again after this stage

A separate job. These show the old look:

| File | Shows |
|---|---|
| `docs/assets/screenshot-popover.png` | the old menu bar window; no script makes it, the `menu` script will |
| `docs/assets/screenshot-detail.png` | the old window (`make-app-demos.sh`) |
| `docs/assets/demo-meeting.gif` | the old window and page (`make-app-demos.sh`) |
| `docs/assets/demo-viewer.gif` | the old window around a screen recording (`make-app-demos.sh`) |
| `docs/assets/demo-screen.gif` | the pill with three fields instead of four (`make-demos.sh`) |

`demo-dictation.gif` shows no part of the old look; make it with the other pill film so both match. `hero.png` and `social-preview.png` show no window and stay. The alt
texts in `README.md` say "action items" and "Start Recording": change them with the pictures.

## Risks

| Risk | Against it |
|---|---|
| `dismiss()` doesn't close the window on macOS 14 or 15 | the dictation starts after 0.5 s all the same; not tried here |
| macOS says a window can be seen when it can't, or the reverse | 6 % of one core too much, or bars that stand still; the recording isn't touched |
| −80 dBFS is wrong for some microphone (a headset that cuts silence to zero) | the sentence is true all the same, goes with the first word, and changes nothing |
| The calendar's read now follows every start | same queue and store as Stop's; Stop waits 3 s at most |
| The new menu loses something of the old | tick-off in Task 5 |
| A dot from an old failure annoys | that meeting is in Latest; ✕ there takes it away for good |

## The owner's choices

| Choice | Decided | Where |
|---|---|---|
| The last dictation's words in the menu | shown; only time and Copy while a meeting or the screen records | `MenuLatest.showsWords` |
| The dot for older failures | every failure that wasn't dismissed | `MenuBarIcon.counts` |

## What differs from the approved design

The only list of departures. The builder keeps it true.

**The owner would notice**

| Approved | Now | Why |
|---|---|---|
| Red dot (mockup) | in the menu bar's colour | A coloured picture is wrong in a tinted bar. |
| Notices: fixing or dismissing brings the next | Accessibility, hidden pill and update get ✕ until Kleoth quits | A refused Accessibility would hide the update for ever. |
| Three newest meetings | an older failed one can take the third place | The dot needs its reason. |
| Opened from the red strip or the list | from the strip, which stands in the list | A second row for the same call says nothing new. |
| Version and Check for Updates move to Settings | they only go from the menu | They are in Settings and the app menu already. |
| No notice while recording (not said) | an update that waits for the end of it shows | It says why Kleoth will reopen. |
| – | the last dictation without its words while something records | The screen may be shared. |
| Last time with check boxes (mockup) | open tasks as text | The design says "shows"; they are ticked on that meeting's page. |
| "Open Library" (mockup) | Open Kleoth | The design's own words. |
| – | Record Screen while a meeting records | 0.15.0 had it, and the pill can be hidden. |
| – | after Stop the menu starts nothing for 1 s; nor does the screen's Stop work right after the meeting's | Record Meeting, or that Stop, comes to where Stop was. |
| "2 more today" opens the others | up to three are listed, and the number of the rest stands beside "Show Less" | The number was wrong on a full day. |
| – | `kleoth://summarize-latest` brings the window when it can't start | A link has no dialog, and the menu has no status line now. |

**Only the builder would**

| Approved | Now | Why |
|---|---|---|
| The calendar is read once | once, and everyone chooses from that answer | Else Check that could prepare for the wrong one of two events, which it doesn't today. |
| – | Stop and quit take the finished answer; without the event in it, one read of at most 3 s | They waited without an end; the event can be made during the call. |
| Nothing in the capture changes | the microphone's meter takes the loudest channel | Else "No sound from your microphone." could be false. |
| – | a level that stands still counts as none | The meter keeps the last one. |
| Silent for 60 seconds | 60 seconds that the page has seen | Levels are read only then. |
| The page reads levels while visible | its clock stops too | Nothing should run unseen. |
| "Mic dropped for 1.2 s at 3:12" | full sentences | They stay with the recording now. |

**Built differently from this plan**

| Plan | Built | Why |
|---|---|---|
| Two more icon files from a script | drawn in code over today's picture | One picture to change. |
| The old menu split first, without a change | one commit with the new one | The parts are other ones now. |
| One script, `menu` | two, `menu` and `call` | Two minutes less to wait for one of them. |
| "Buttons on a cover" passes or fails | also "incomplete", exit 3, when the bare window's never changed | Else a run that compared nothing would pass. |
| A message over the list goes with the next try | also with the window | It says what a click there couldn't do. |
