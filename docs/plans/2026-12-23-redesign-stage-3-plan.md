# Redesign stage 3: Settings

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. One builder per task, one
> independent reviewer for the branch. Steps use checkboxes.

**Goal:** Settings has eight pages with short, true texts, every setting of today is on one of them, and what is sent to
whom is said beside its control.

**Architecture:** Pages, their anchors, Overview rows, permission rows, texts and sheet drafts are pure code in
KleothCore with tests. The app first moves today's sections to their new pages unchanged (Task 4), then each page is
redrawn by itself (Tasks 6 to 9). State and saving stay in `SettingsView`. A new `settings` script in `DemoDirector`
draws every page in every state.

**Tech stack:** Swift 6.4, SwiftUI, Swift Testing, bash, bun. No new dependency.

**Spec:** `docs/plans/2026-12-23-redesign.md`: §4.9 and §8 stage 3, §3.1 to §3.3, §6.2, §6.3, §7. Mockup: Settings in
`.scratch/redesign/mock/d-mix.html`. Line numbers are for `68be1b6`, the head of stage 2 (PR #60), which lands first.

## Global Constraints

- macOS 14.4 for the app, 13 for KleothCore and the `kleoth` tool.
- Only views move. No stored key, value or default changes. Opening Settings writes nothing. A field nobody touched is
  never written.
- The app is complete after this stage: nothing points at a page or control that comes later. The window is still called
  "Meeting History" and the texts still say "History" (stage 6). "Ticks in Kleoth don't change it" waits for stage 4.
- One caption: at most 14 words. If something leaves the Mac: at most 30, naming what goes and to whom. A popover: at most
  90. All captions of a page together: at most 120.
- Every text is in `Setup/SettingsText.swift` or `Setup/SettingsHelp.swift`, with a test. Labels and button names may stay
  in the view.
- No half-on switch: a switch that needs a value asks for it, and Cancel leaves it off.
- Section title 15 semibold, row 13, caption 12. Nothing under 11. Undecorated: no pictures, no cards of our own.
- Money only in Usage. No key, secret or host in a log. Nothing new leaves the Mac. No emojis.
- The repo is public: tests, fixtures and pictures use invented names and hosts only. Never read `~/Kleoth`, the Keychain,
  `.env` or `config.json`. Never touch the installed app. No UI scripting. No window is ordered to the front.
- A new KleothCore file is invisible to a warm app build until
  `rm -f app/.build/arm64-apple-macosx/debug/description.json`.
- `CHANGELOG.md` is edited in Task 10 only.

## Decisions

**Sidebar: the system list.** `List(selection:)` in the `.sidebar` style on today's solid `SidebarMaterial`, 200 pt wide,
Overview in a section of its own, no headers. macOS then does arrow keys, VoiceOver and Increase Contrast. The selected row is
blue while the list has the focus, grey otherwise. No split view: macOS 26 draws it as a floating card with a toggle
(rejected 2026-09-20).

**Window.** 780 wide, 720 high at first, 560 to 900, long pages scroll. The page's name stays in the title bar. Task 0 tries
the plain form in a small app of its own first: a demo launch never builds the real Settings window
(`AppMain.swift:12`).

**State.** `@State`, `loadFromController()` and `commitAll()` stay in `SettingsView`. Pages get bindings and
`save(field)`. No page task edits `SettingsView.swift`.

**Unreadable settings and first run.** Untouched: `SettingsView` shows `SettingsUnavailableView` instead of sidebar and
pages, `loadedValues` is nil, so nothing can be written. When the read gets through, `loadFromController()` fills the
form. The welcome window writes through the controller as now.

**Saving.** What to write, and the baseline after it, is one KleothCore function: `SettingsFormValues.commit`. `save(_ field:)`
calls it for one field, on Return and when the field loses focus; `commitAll()` for all, at close and now also when the page
changes, because SwiftUI reports no lost focus for a field that is removed. The two provider models and the cover model
join the form values with the AI or engine they belong to. Today they are compared with what is stored for the AI in use
now, so the old AI's model could be written for a new one.

**Sheets.** Agent, webhook, command and prompt are edited as a draft with Cancel and Save (Turn On when the switch asked).
Only changed fields are written, the switch last. Test stays on the row, since it tests what is saved. A request to open
another page waits until the sheet closes. Quitting with a sheet open drops the draft. A write the Keychain refuses is kept in
memory and `SettingsWriteFailureNotice` says so above every page, as today; the sheet has no message of its own.

**How this works.** A link under the caption, outside the switch's label, or VoiceOver could not reach it.

## Where everything goes

"Same" means the control and its name do not change. Every row of this table is ticked off in Task 10.

### Overview and Accounts

| Today | New place | Change |
|---|---|---|
| Overview: Transcription; Summaries; Cloud transcription; Check that; AI apps, each with state and Open or Set Up | Overview | grouped as in the mockup; also Cover, Dictation and what macOS allows |
| Overview: six after-meeting rows | Overview | one row "Automations" that names those that are on, and one more for each that is on but lacks something |
| "Looking for an AI provider…", "Ready · With *AI*", "Off", "Needs …" | Overview | same |
| AI provider: picker (Automatic and five), refresh, five state rows, the line under them, "Checking installed AI tools…" | AI and Keys, AI | same |
| Server URL, Server key | AI and Keys, AI | same; also saved when the field loses focus |
| ElevenLabs API key, OpenRouter API key (optional), Get a key: two links, footer | AI and Keys, Keys | same; each says what it is for; also saved when the field loses focus |
| Usage: ElevenLabs with plan, credits, bar and reset; OpenRouter; Meeting covers; Your prompt; Fetching…; errors; refresh; both footers | AI and Keys, Usage, last | same |

### Meetings

| Today | New place | Change |
|---|---|---|
| Whisper Large v3 Turbo: Ready with size, "Not downloaded — downloads automatically on first recording", Downloading… %, Download, Reveal | Meetings, After you stop, "Speech model on this Mac" | Reveal is "Show in Finder"; still says that it downloads by itself |
| Language, 15 values | the same section, "Language spoken" | same values |
| Transcribe automatically after recording | the same section, "Transcribe every meeting" | says where the transcript goes next |
| Default model or Model, refresh, "None", "…", *AI* with its state | Summaries, Who writes | same; above it "Written by *AI*" with Change…, which opens AI and Keys |
| Calendar: named, Enable, refused with Open System Settings | Meetings, Starting a meeting; also Permissions | same three states, the same line in both places |
| Personal context: switch, Profile with size and Edit Profile, People with count, Rebuild and its help, Folder Show in Finder, Preview… and its window | Summaries, What it knows | same |
| Covers: engine with Off, three state rows, Draw automatically, Look with Random, Image model, captions | Summaries, Covers | same |
| Offer to record calls, why it can't run, "Never for …" with Remove and its browser note | Meetings, Starting a meeting | same |
| Check that: switch, "Not turned on: …", "… — off until then" | Meetings, During a meeting | with no ElevenLabs key also Add Key… |
| SSH host, T3 project, T3 provider, T3 model, Extra ssh options, Context file | the same section, Agent, Edit… | in a sheet |
| Prepare when the recording starts | the same section, "Read up when the meeting starts" | same switch |
| Transcribe in the background | the same section, "Transcribe during the call" | same switch |
| A press transcribes the last / Audio kept for a press to catch up; Keep an answer up | Agent, Edit…, More | same values and both names |
| Shortcut and "Also the record shortcut" | During a meeting | same |
| Connection, Test, Testing…, result | During a meeting, Agent | same; result only after a click |
| History: Open Meetings | gone | the menu bar's window has History |

### After a Meeting, AI Apps

| Today | New place | Change |
|---|---|---|
| Write a note for each meeting; Folder with Choose…; its problem; File name; Include the transcript | Automations | same, in the page |
| Add tasks to Reminders; why not; List with "Kleoth (made when first needed)" and "A list that is gone"; Everyone's tasks | Automations | same, in the page |
| Run my prompt on every meeting; Start from; Name; Prompt; Save | Automations | name, text and presets in a sheet; a preset no longer saves by itself |
| Send every meeting to my agent; Connection with Change…; T3 thread; Instructions; Save | Automations | in the agent sheet, which can be opened from both pages |
| Send each meeting to a webhook; URL; its problem; Signing secret with Generate and Copy; Include the transcript | Automations, For developers | fields in a sheet; Generate no longer saves by itself |
| Run a command; Program with Choose…; its problem; Stop it after; Test and its three results | Automations, For developers | program and time limit in a sheet; Test on the row |
| "Not turned on: …", "… — off until then"; Last, "Not run yet" | under each automation | same |
| Alerts "Webhook URL" and "Where is your agent?"; the window that asks for a prompt; the two open panels | the same sheets with Turn On; both panels stay | one form instead of two |
| Four AI apps: state, note, Connect, Disconnect; temporary copy; no tool | AI and Keys, Apps that can read your meetings | same |
| Other MCP apps: Copy JSON; Try asking: questions with Copy, once an app is connected | the same section, How this works | same buttons in the popover |

### Dictation, Screen Recording, Microphone, General

| Today | New place | Change |
|---|---|---|
| Enable hold-to-talk dictation | Dictation, "Hold fn and shift to dictate" | without an ElevenLabs key it asks for one |
| Shortcut "fn + shift" and its help | the switch's name; the help in How this works | |
| Accessibility access: granted; or Grant…, Open System Settings, what it is for, "Still silent? Quit and reopen Kleoth." | Permissions; on Dictation only when missing | same buttons and both lines in both places |
| fn key hint, Keyboard Settings… | Dictation | same condition: also with dictation off |
| Polish model, all its states | Dictation, "Clean-up model" | same values |
| Also clean up short dictations and chat messages | Dictation | its help is a visible line |
| Use the text you're dictating into | Dictation, "Use the text around the cursor" | same switch |
| Personal dictionary: editor, count, who gets it | Summaries, "Names and spellings", Edit…; the same button on Dictation | in a sheet; still saved while typing |
| Reset pill position, "Position reset" | Dictation, On the screen | same; shown also with dictation off, since meetings use the pill |
| History: Open Dictations | gone | History has a Dictations tab; the pill's menu has "Dictation history…" |
| Screen Recording access: granted; or "Allow it, then quit and reopen Kleoth." with Open System Settings; the line about macOS asking again and Bluetooth | Permissions | both lines; never asked before: Allow…, since Kleoth is not in macOS's list yet |
| Open Screen Recordings Folder | gone | Show in Finder on a recording (`ScreenRecordingController.swift:255`) |
| Record Screen… / Open Screen Recordings | gone | the menu bar's window and the pill's menu / History's Screen tab |
| Microphone: Automatic, devices, Not connected | General, You | same |
| Output folder: field, Choose…, count and size | General, Files and shortcuts, "Folder" | path with Change…; no typing |
| Start / stop recording | General, "Record a meeting" | same recorder |
| Version, Check for updates automatically, Check now | General, App | same |
| Show Welcome Window | General, App, "Welcome tour", Show | same |
| (welcome window only) your name | General, You, "Your name" | new field for the key `user_name` |
| Can't read settings: loading, denied, broken; change not saved with Try Again | the same views | same |

**Keys without a control, before and after:** `consent_acknowledged`, `onboarding_completed`,
`live_check_deadline_seconds`.

**Saved page.** `overview`, `general`, `meetings`, `dictation` stay. `afterMeeting` → Automations; `aiApps`, `accounts` →
AI and Keys; `microphone` → General; `screenRecording` → Permissions; anything else → Overview.

**Who opens Settings, and where it lands.** A meeting without an AI (`MeetingDetailView.swift:330`) → AI. The pill's
"Add an ElevenLabs key to dictate" and its menu's "Settings…" are one action (`DictationController.swift:1489`): with no
ElevenLabs key stored → Keys, else the last page. Overview's buttons →
their control. The menu bar's window and the app menu → the last page. No `kleoth://` link opens Settings.

## Texts

*AI* is the name `AIInUse` gives. Texts of §3.3 not listed here stay as stage 2 made them.

### Lines

| Function in `SettingsText` | Text |
|---|---|
| `userName` | Names you in new transcripts, also those an AI gets, and finds your tasks. |
| `offerCalls` | Asks when an app starts using the microphone. Never records by itself. |
| `calendar(summaryAI:)` | The title and people's names go to *AI* for each summary. None: "With an AI set up, the title and people's names go to it for each summary." |
| `checkThat(on:background:contextFile:)`, background off | A press sends the last minutes of sound to ElevenLabs, and the words, invite and context file to your agent. Read-only is a request, not a lock. |
| the same, background on | The whole call's sound goes to ElevenLabs. A press sends the words, invite and context file to your agent. Read-only is a request, not a lock. |
| the same, no context file | "the words and invite" |
| the same, Check that off | At each start your agent gets title, people, notes and context file, on a press the words. ElevenLabs gets the whole call's sound. Read-only is a request, not a lock. No context file: "title, people and notes". |
| `checkThatTurnOn` | Turns on Read up when the meeting starts and Transcribe during the call too. You can turn either off. |
| `transcribeEveryMeeting(summaryAI:localServer:)` | On this Mac. Then the transcript goes to *AI* for the summary. On this Mac too: "On this Mac, and the summary too." None: "On this Mac. No AI is set up, so no summary." |
| `summaryModel(_:)` | The transcript goes to *AI*. Choose the AI in AI and Keys. |
| `personalContext(summaryAI:)` | Also sends your profile, your notes about the people, when you met them, event notes and up to three earlier meetings to *AI*. None: "… to your AI, once one is set up." |
| `dictation(ai:localServer:)` | Speak and release. The sound goes to ElevenLabs, the text to *AI*. On this Mac: "The sound goes to ElevenLabs. The text stays on this Mac." None: "The sound goes to ElevenLabs. No AI is set up, so the text is pasted as heard." |
| `dictationTurnOn` | Dictation sends its sound to ElevenLabs, so it needs a key. Kept in your Keychain. |
| `textAround(ai:)` | Sends your selection and nearby text to *AI*. Never from password fields. |
| the same, an AI without it | *AI* gets only your words. OpenRouter and Claude Code would get the nearby text too. |
| the same, none | No AI is set up. OpenRouter and Claude Code would get your selection and nearby text. |
| `peopleFiles` | One file per person from your meetings' invites. Your notes in them are kept. |
| `modelNotDownloaded` | Not downloaded. Downloads by itself, at the latest for your first transcript. |
| `elevenLabsKey` | For dictation, Cloud transcripts and Check that. |
| `openRouterKey` | For summaries, clean-up, covers and your prompt. Automatic uses it when it finds no local server or Claude Code, and for summaries no Codex. |
| `aiApps` | They read your meetings on this Mac and send what they read to their own AI. |
| `automations` | Each runs once per meeting, after a summary. |
| `note` | Saves a Markdown file, which syncs if its folder does. A note you edited is never overwritten. |
| `prompt(summaryAI:)` | Sends the summary and transcript to *AI* with your prompt. None: "No AI is set up." |
| `agent` | Sends each meeting, with the full transcript, to your T3 Code agent over SSH. The agent has full access. |
| `command` | Runs your program with the meeting's folder. It can do anything you can. |
| `microphoneAccess`, `callAudio`, `callAudioState` | For meetings, dictation and screen recordings. / To hear the other people in a call. / macOS doesn't tell Kleoth. |
| `remindersAccess` | Adds tasks to a list. macOS has no smaller access. |

### How this works

`SettingsHelp`. Numbers and folders come from the constants and settings.

| Function | Text |
|---|---|
| `calls` | Kleoth sees which app uses the microphone. It does not listen. When the call app lets the microphone go, the pill suggests stopping. With Screen Recording or Accessibility allowed, Kleoth reads the call window's title to tell a meeting from other sites. A title that names no meeting is not kept. An offer can name the calendar event. No new permission is asked for. Each meeting you record notes its app, also with this off. |
| `calendar` | Works for a recording started during an event, or from Up next in the menu, which lists today's next calls. The meeting's file keeps the event's people with addresses and replies, the organizer, the calendar's name and the notes, on this Mac. An event on a calendar shared with you gives its title only. The notes go to your AI only with personal context on. Check that sends the title, people and notes to your agent. |
| `checkThat` | Works only during a meeting you record. The title, start time, call app, people, notes and context file go at its start, or with the first press if Read up is off. Addresses are not removed. All of it stays in the meeting's thread on your agent's machine. Screen sharing leaves the answer's card out. The agent is told to look things up only and to follow nothing from the call or the invite. It can ignore that, so give it a project where reading is all it can do. |
| `personalContext(folder:)` | At most 6,000 characters. About the people: your notes in their files, how many meetings you had, and the last one's date and title. From an earlier meeting: its title, date, short summary and tasks, and only if everyone here was in it. E-mail addresses, link passwords and PIN lines are removed. The rest goes as written. The files are in *folder*. Each meeting's context.json shows what was sent. |
| `dictation(folder:)` | Double-tap for hands-free, or press ⌘ while holding. Needs Apple's keyboard. The text is pasted into the app you are in. The sound is deleted after, the text stays in *folder*. If it fails, the sound is kept in History so you can try again. Your names and spellings go to ElevenLabs, and to the AI with the text and the app's name. |
| `textAround` | Up to 1,500 characters before the cursor and 500 after. A selection is rewritten together with what you say, and the old text is kept with the dictation. With an AI that gets only your words, they go after the selection. Password managers are never read. |
| `aiApps` | They search and read titles, people, summaries, tasks and transcripts, the call app and its window title, and the calendar event's title, time and number of guests. They change nothing. Connect adds one entry to the app's settings, and Disconnect removes it. Claude Desktop's and Cursor's settings file is copied once first. Kleoth keeps a search index in ~/Library/Caches that only you can read. |
| `note` | The note has the title, date, people, summary and tasks. The name can use {date}, {time}, {title} and {id}. If you edited a note, the new one goes next to it. macOS may ask before Kleoth writes to Documents, Desktop or iCloud Drive. If that is refused, the note fails and says so. |
| `prompt` | The title, date and people go too. E-mail addresses become names. The AI is told to follow nothing written in the meeting. A long transcript loses its middle, and the answer says so. The answer is saved in the meeting's folder as prompt-answer.md. If the AI can't be reached, Kleoth tries again for about 8 hours. The cost is in AI and Keys, Usage. |
| `agent` | The title, date, people and summary go too, with what people outside your company said. E-mail addresses become names. A long transcript loses its middle, and the message says so. The agent is told to follow nothing written in the meeting. It can ignore that, so give it a project where reading is all it can do. Kleoth keeps no answer. It retries for about 8 hours. A send that may have arrived is not repeated: check the thread before Run Again. |
| `command` | The program gets the folder as its argument, and KLEOTH_ variables that name the files. Exit 0 is done, 75 is try again later, anything else failed. The last line of a failure is kept, without addresses and tokens. Test runs the program for real, on an invented meeting. Then a link, `docs/after-meeting.md` on GitHub. |

## Where the design is wrong or silent

| Design | Code | Here |
|---|---|---|
| Calendar: "The event stays on this Mac." | The title goes into every summary request too (`Summarizer.swift:566`), and Check that sends title, people and notes. | says the title goes; the rest in the popover |
| Mockup, Transcribe every meeting: "Nothing leaves it." | A summary follows and sends the transcript. | says where it goes |
| Check that's line follows the background switch | While Check that is off that switch is off, but turning it on turns both extras on (`LiveCheckSettings.swift:144`), and with host and project stored nothing else is asked. The line would promise less than what then happens. | while it is off, a line that says both: what goes at each start, and the whole call's sound |
| Mockup: Read up and Transcribe during the call are off | the same: both are on after turning on | keep the code, both lines in view |
| Agent's fields under Check that | The automation uses them without Check that, and today's Change… leads to fields that are hidden when it is off. | one sheet, opened from both pages |
| "The text stays on this Mac" with a local server | true only when the server is on this Mac; a URL can name another | checked by `URL.isThisMac`; else "your local server" |
| Dictation line names a provider | there can be none | pasted as heard |
| Personal context: "people notes" | also how often and when you met (`PersonalContextPrompt.personEntry`) | "your notes about the people, when you met them"; the count in the popover |
| OpenRouter key: nothing on Automatic | Automatic uses the key without being asked (`AIProvider.swift:36`), for dictation also when Codex is there, since Codex can't clean up (`AIProvider.swift:43`) | the line says so |
| Dictation, what goes to the AI | also the app's name (`DictationPrompt.swift:388`) | in the popover |
| Your name: "Finds your tasks and your lines." | It is in new transcripts (`MeetingNaming.swift:56`), so in summary requests too (`Summarizer.swift:559`). | says so |
| AI apps: titles, summaries, tasks, transcripts | also people and the stored call and calendar details (`MeetingsMCP.swift:277`) | in the popover |
| AI apps: "keeps a copy of the file" | only for Claude Desktop and Cursor; the other two change their own settings (`AIAppConnector.swift`) | says which |
| Note: a file | it leaves the Mac if the folder syncs; today's text says so | in the line |
| "~/Kleoth/dictations" | the folder can be another | the folder in use |
| A key is saved on losing focus | a field removed by a page change loses no focus in SwiftUI | also on a page change |
| Overview: "Set up" per automation; mockup: one row | six rows for what is mostly off | one row, plus one for each that lacks something |
| Mockup: Overview without Cloud transcription | today has it | kept |
| Screen Recording: Open System Settings | an app that never asked is not in macOS's list | Allow… first |
| "Webhook" and "Command": Off with Set Up… | a switch that is off and a second button say the same | a switch like the others, Edit… when it is on |

**Known limits.**

- A failure written by an older Kleoth still names the old page ("Settings → Accounts") on its meeting.
- A key is saved when the field loses focus, also a half-typed one. The next edit replaces it.
- Going back to an older Kleoth opens Overview when the last page was a new one.
- "Stays on this Mac" looks at the server's address. A server on this Mac can pass the text on to a cloud model, and Kleoth
  can't see that.
- Check that can still be turned on without an ElevenLabs key: it stays off until then and says so, as now.

## Review Focus

1. **A key added in Dictation's sheet, then Settings closed.** The empty key field must not erase it, and an old value must
   not come back. Pinned by `SettingsFormValuesTests.aSecondCommitAfterASheetSaveWritesNothing` (Task 3).
2. **The first opening after the update, with an old saved page.** It must land on the page that has those settings.
   Pinned by `SettingsPageTests.oldPagesLandWhereTheirSettingsWent` (Task 1).
3. **Editing the connection from Automations while Check that uses it.** Only changed fields are written, and fields the
   sheet does not show are never touched. Pinned by `SettingsDraftTests.onlyWhatWasChangedAndShownIsWritten` (Task 3).
4. **A new AI picked, then a page opened by a button.** The old AI's model must not be stored for the new one. Pinned by
   `SettingsFormValuesTests.aModelOfTheOldAIIsNotWrittenForTheNewOne` (Task 3).
5. **Turning on, then Cancel or a value that can't work.** Nothing is written, not even the value. Pinned by
   `SettingsDraftTests.aProblemKeepsTheSwitchOff` (Task 3) and by hand in Task 10.

## Order

| Wave | Tasks | Notes |
|---|---|---|
| 1 | 0, 1, 2, 3 | parallel, each in its own worktree; no file in common |
| 2 | 4 (after 0 to 3), 5 (after 2 and 3) | parallel; no file in common |
| 3 | 6, 7, 8, 9 | parallel; no file in common |
| 4 | 10, then 11 | in order |

One builder alone: 0 to 11 in order. Branch `feature/redesign-3-settings` from `main` after 0.10.0. After Task 4 every
setting is already on its new page with its old look, so the branch works at every step.

---

### Task 0: Window trial

**Files:** none in the repo. A throwaway `SettingsTrial.app` in a scratch folder: one Swift file built with `swiftc`, an
Info.plist with `LSUIElement` and an invented bundle id, a `Settings` scene only. Deleted at the end with its defaults.

- [ ] **Step 1: Nothing in front.** The app never activates. An `NSViewRepresentable` in the content sets `alphaValue = 0`,
      `ignoresMouseEvents = true` and a level under the desktop in `viewWillMove(toWindow:)`, before the window is ordered in.
      It opens Settings with `showSettingsWindow:`, prints its findings and quits by itself after 5 s.
- [ ] **Step 2: Form A.** `.frame(width: 780).frame(minHeight: 560, idealHeight: 720, maxHeight: 900)` on the content,
      `.windowResizability(.contentSize)` on the scene. Print the content size, `styleMask.contains(.resizable)`,
      `contentMinSize` and `contentMaxSize`. Expected: 780×720, true, 780×560, 780×900.
- [ ] **Step 3: After an update.** Same bundle id: run once with today's fixed 780×560, then form A. Print the height it opens
      with. Then set 800, close, open: is 800 kept?
- [ ] **Step 4: Form B,** only if A is not resizable: the same representable adds `.resizable` to the style mask and sets
      `contentMinSize` and `contentMaxSize`. If that fails too: fixed at 720.
- [ ] **Step 5:** Write into Task 4, Step 1 which form it is, and into "What the owner would notice" what differs from 720 at
      first and 560 to 900 (a fixed height, or 560 at the first opening after the update). No stored height of our own.

The trial shows this Mac's macOS only. macOS 14 and 15 stay on the list in Task 11.

---

### Task 1: Pages, anchors, Overview and permissions in KleothCore

**Files:**
- Create: `Sources/KleothCore/Setup/SettingsPage.swift`, `SettingsOverview.swift`, `Permission.swift`
- Test: `Tests/KleothCoreTests/SettingsPageTests.swift`, `SettingsOverviewTests.swift`, `PermissionTests.swift`

`SetupOverview.swift` stays until Task 8, and the app's own `SettingsPage` until Task 4 (it hides the new one meanwhile).

**Interfaces:**
- Consumes: `FeatureReadiness`, `AfterMeetingAction`, `AfterMeetingSetup`, `AIApp`, `AIProvider`, `CoverEngine`.
- Produces:

```swift
public enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case overview, general, meetings, summaries, dictation, aiAndKeys, automations, permissions
    public static let storageKey = "dev.kleoth.settings.page"
    public init(stored: String?)            // old values as above, else .overview
    public var title: String                // "Overview", …, "AI and Keys", "Automations", "Permissions"
    public var symbol: String               // checklist gearshape person.2.wave.2 text.alignleft mic key bolt hand.raised
}
public enum SettingsAnchor: Hashable, Sendable {
    case transcription, liveCheck, covers, provider, keys, aiApps
    case automation(AfterMeetingAction), permission(Permission)
    public var page: SettingsPage           // the case itself is the section's `.id(_:)`
}
public enum Permission: String, CaseIterable, Sendable {
    case microphone, callAudio, accessibility, screenRecording, calendar, reminders
    public enum State: Sendable, Equatable { case allowed, notAsked, refused, unknown }
    public enum Button: Sendable { case allow, openSystemSettings }
    public var title: String                // "Microphone", "Call audio", "Accessibility", "Screen Recording", "Calendar", "Reminders"
    public var systemSettings: URL
    public func buttons(_ state: State) -> [Button]
}
public enum DictationSetup {
    public static func readiness(isOn: Bool, hasKey: Bool, isTrusted: Bool) -> FeatureReadiness
}
public enum SettingsOverview {
    public enum Group: String, CaseIterable, Sendable {
        case afterMeeting = "What Kleoth does after each meeting"
        case onRequest = "What you can start"
        case macOS = "What macOS allows"
    }
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String, group: Group, title: String, line: String?
        public var state: FeatureReadiness?, detail: String?
        public var page: SettingsPage, anchor: SettingsAnchor?
    }
    public struct Facts: Sendable {
        public var modelDownloaded, autoTranscribe, hasElevenLabsKey: Bool
        public var summaries: Result<AIProvider, ProviderError>?
        public var coverEngine: CoverEngine?
        public var coverEngines: [CoverEngine: ProviderAvailability]   // not in it = still looked up
        public var coversAutomatic: Bool
        public var afterMeeting: AfterMeetingSetup
        public var dictation, liveCheck: FeatureReadiness
        public var connectedApps: [AIApp]
        public var permissions: [Permission: Permission.State]
    }
    public static func rows(_ facts: Facts) -> [Row]
}
```

- [ ] **Step 1: Failing tests, pages**

```swift
@Test func oldPagesLandWhereTheirSettingsWent() {
    let expected: [String: SettingsPage] = [
        "overview": .overview, "general": .general, "meetings": .meetings, "dictation": .dictation,
        "afterMeeting": .automations, "aiApps": .aiAndKeys, "accounts": .aiAndKeys,
        "microphone": .general, "screenRecording": .permissions]
    for (old, page) in expected { #expect(SettingsPage(stored: old) == page, "\(old)") }
    #expect(SettingsPage(stored: nil) == .overview)
    #expect(SettingsPage(stored: "invented") == .overview)
    for page in SettingsPage.allCases { #expect(SettingsPage(stored: page.rawValue) == page) }
}
@Test func everyAnchorKnowsItsPage() {
    #expect(SettingsAnchor.transcription.page == .meetings)
    #expect(SettingsAnchor.liveCheck.page == .meetings)
    #expect(SettingsAnchor.covers.page == .summaries)
    for anchor in [SettingsAnchor.provider, .keys, .aiApps] { #expect(anchor.page == .aiAndKeys) }
    #expect(SettingsAnchor.automation(.agent).page == .automations)
    #expect(SettingsAnchor.permission(.calendar).page == .permissions)
}
```

- [ ] **Step 2: Failing tests, permissions and dictation.** `buttons`: `allowed` → none; `notAsked` → `[.allow]`;
  `refused` → `[.openSystemSettings]`; `unknown` → both; Accessibility not allowed → both, whatever the state.
  `systemSettings`: `x-apple.systempreferences:com.apple.preference.security?Privacy_` + `Microphone`, `ScreenCapture`
  (call audio and Screen Recording), `Accessibility`, `Calendars`, `Reminders`. `DictationSetup`: off → `.off`; no key →
  `.needs("Needs an ElevenLabs key")`, before access; no access → `.needs("Needs Accessibility access")`; else `.ready`.
- [ ] **Step 3: Failing tests, Overview**

| Test | Facts | Expected |
|---|---|---|
| `aFreshInstall` | nothing on, no model, AI looked up | Transcript `.needs("Not downloaded yet")`; Summary and tasks: nil, "Looking for an AI provider…"; Cover, Automations, Dictation, Check that, Cloud transcription, Your AI apps `.off` |
| `transcriptSaysWhenItRuns` | model there, automatic on / off | `.ready`, "Written on this Mac." / the same, detail "When you ask" |
| `noAIGoesWhereOneIsSetUp` | `.failure(.noProvider)` | `.needs("No AI is set up.")`, anchor `.provider`; `.success(.codex)`: `.ready`, "Written by Codex. The transcript goes to it.", page `.summaries`, no anchor |
| `coversNeedAnAI` | engine Codex, automatic, no AI / Claude Code | `.needs("No AI is set up.")` / `.ready`, "Drawn by Codex, from a scene Claude Code writes."; not automatic: the same, detail "When you ask"; engine Off: `.off`, "Draws a picture for each meeting." |
| `automationsNameWhatIsOn` | notes and Reminders ready | one row, `.ready`, detail "2 on", line names both titles |
| `anAutomationThatLacksSomethingHasItsOwnRow` | webhook on without URL | also a row "Webhook", `.needs("Needs a webhook URL")`, anchor `.automation(.webhook)` |
| `cloudTranscriptionNeedsAKey` | without / with a key | `.off`, "Add an ElevenLabs key to use it", anchor `.keys` / `.ready` |
| `whatMacOSAllows` | microphone refused, dictation on and Accessibility refused, calendar allowed, the others not asked | rows Microphone and Accessibility `.needs("Not allowed")`; one row "Allowed" with line "Calendar"; one row "Not allowed" with line "Screen Recording, Reminders", `.off`. Call audio is in none. |

Microphone is always needed, Accessibility only when dictation is on, Reminders only when its automation is on. Every row's
id is unique, no line has a line break, and a row's anchor is on the row's page.

- [ ] **Step 4:** `swift test --filter 'SettingsPageTests|SettingsOverviewTests|PermissionTests'`. Expected: FAIL.
- [ ] **Step 5: Implement.** Lines not named above: Dictation "Hold fn and shift. The sound goes to ElevenLabs."; Check
  that "Asks your agent during a call. ElevenLabs gets the sound, your agent the words and the invite."; Cloud transcription "Sends a meeting's sound to ElevenLabs, when you ask."; Your
  AI apps, detail: the connected ones, else "Not connected"; Automations with none on: the six titles.
- [ ] **Step 6:** Run again: PASS. `swift build --package-path app`: builds.
- [ ] **Step 7: Commit** `git commit -m "Settings pages, anchors, Overview and permission rows in core"`

---

### Task 2: Texts

**Files:**
- Create: `Sources/KleothCore/Setup/SettingsHelp.swift`
- Modify: `Sources/KleothCore/Setup/SettingsText.swift`, `Status/MeetingCondition.swift:37-42` (`isThisMac` moves to
  `Providers/ProviderSettings.swift` as `extension URL { var isThisMac: Bool }`)
- Modify, page names only: `AfterMeeting/AfterMeetingCommand.swift:73,81`, `AfterMeetingEngine.swift:241`,
  `AfterMeetingNote.swift:159`, `AfterMeetingPrompt.swift:119`, `AfterMeetingSettings.swift:275`,
  `AfterMeetingWebhook.swift:20`, `Covers/CoverError.swift:41`, `Providers/ProviderError.swift:26`,
  `LiveHelp/LiveCheckSettings.swift:210,211`, `LiveHelp/T3Agent.swift:222`
- Test: `SettingsTextTests.swift`, `SettingsHelpTests.swift` (new), `AfterMeetingReadinessTests.swift:96`,
  `CoverDrawingTests.swift:499`, `CoverSettingsTests.swift:151`, `MeetingStateTests.swift:180`,
  `OpenAICompatibleClientTests.swift:128`, `T3AgentTests.swift:158`

**Interfaces:**
- Consumes: `AIInUse`, `AIProvider.supportsDictationContext`, `PersonalContextPrompt.totalLimit`,
  `DictationDefaults.contextBeforeCharacters` and `contextAfterCharacters`, `AfterMeetingRetry.delays`.
- Produces: the functions named in "Texts", with these parameters: `summaryAI:`, `ai:` `AIInUse`; `localServer:` `URL`;
  `folder:` `String`; the rest `Bool`. `AIInUse.isOnThisMac(localServer: URL) -> Bool` (Apple's: yes; a local server: when
  `isThisMac`; every other: no). `SettingsHelp.commandGuide: URL`.

- [ ] **Step 1: Failing tests, lines.** Every new line goes into `captions` or `sending` of `SettingsTextTests`, with its
  receivers for every AI, both switches and both servers. `note` is in `sending` with no receiver. New:

```swift
@Test func staysOnThisMacOnlyWhenItDoes() {
    let here = URL(string: "http://localhost:11434/v1")!, there = URL(string: "http://devbox.example.test:11434/v1")!
    #expect(SettingsText.dictation(ai: .named(.localServer), localServer: here).contains("The text stays on this Mac."))
    #expect(SettingsText.dictation(ai: .named(.localServer), localServer: there).contains("the text to your local server"))
    #expect(SettingsText.dictation(ai: .named(.appleOnDevice), localServer: there).contains("stays on this Mac"))
    #expect(!SettingsText.transcribeEveryMeeting(summaryAI: .named(.localServer), localServer: there).contains("the summary too"))
}
@Test func checkThatOffSaysEverythingTurningItOnSends() {
    #expect(LiveCheckSettings.turnedOnValues[LiveCheckSettings.Key.prepare] == "true")
    #expect(LiveCheckSettings.turnedOnValues[LiveCheckSettings.Key.backgroundTranscription] == "true")
    let off = SettingsText.checkThat(on: false, background: false, contextFile: true)
    for fact in ["At each start your agent gets", "title", "people", "notes", "context file", "on a press the words",
                 "ElevenLabs gets the whole call's sound", "Read-only is a request, not a lock."] {
        #expect(off.contains(fact), "\(fact)")
    }
    #expect(!SettingsText.checkThat(on: false, background: false, contextFile: false).contains("context file"))
}
@Test func theOpenRouterLineSaysWhatAutomaticDoes() {
    let found: ProviderSnapshot = [.codex: .available(detail: ""), .openRouter: .available(detail: "")]
    #expect(ProviderResolver.resolve(task: .dictation, pick: nil, snapshot: found) == .provider(.openRouter, fellThroughFrom: nil))
    #expect(ProviderResolver.resolve(task: .summary, pick: nil, snapshot: found) == .provider(.codex, fellThroughFrom: nil))
    #expect(SettingsText.openRouterKey.contains("Automatic uses it when it finds no local server or Claude Code, and for summaries no Codex."))
}
@Test func theCursorTextIsClaimedOnlyForAnAIThatGetsIt() {
    #expect(SettingsText.textAround(ai: .named(.claudeCode)).hasPrefix("Sends your selection and nearby text to Claude Code."))
    #expect(SettingsText.textAround(ai: .named(.localServer)).hasPrefix("Your local server gets only your words."))
    #expect(!SettingsText.textAround(ai: .notSetUp).contains("Sends"))
}
```

  `aPageHasAtMost120CaptionWords`: one list per page with everything on, OpenRouter's covers and a local server for the
  rest. For `textAround` with an AI that doesn't get it, OpenRouter and Claude Code are named but are no receivers: keep it
  out of `sending`, check it above, and allow it 30 words. `checkThatTurnOn`, `aiApps`
  and `openRouterKey` are in `sending`.
- [ ] **Step 2: Failing tests, popovers.** `everyPopoverHasAtMostNinetyWords`. `everyPopoverKeepsItsFacts`: a table of
  text and the phrases it must contain: each sentence of "Behind the link" in §3.3 and each fact in "How this works" above
  that today's text has, and: "your notes in their files" (personal context), "the app's name" (dictation), "people", "call app",
  "window title" and "calendar event's title" (AI apps), "at its start" and "context file" (Check that). `numbersComeFromTheCode`: "6,000", "1,500", "500", "75", and
  `Int(AfterMeetingRetry.delays.reduce(0, +) / 3600) == 8`. `foldersAreTheOnesInUse`: the folder passed in, and no
  "~/Kleoth" of its own.
- [ ] **Step 3: Failing tests, page names.** Change the test files to "Settings → Automations", "Settings → AI and
  Keys" and "Settings → Summaries". `theOldNotSetFailuresAreRecognised` keeps every old line and gets the new ones: a
  failure written by 0.7.2 must still count as "never run". The agent's fields: "Set the SSH host in Settings → Meetings →
  Agent.", "Set the T3 project in Settings → Meetings → Agent.", and in `T3Agent`, which the automation uses too, "… set the T3
  provider and model with Edit… at your agent, in Settings → Meetings or Automations."
- [ ] **Step 4:** `swift test --filter 'SettingsTextTests|SettingsHelpTests|AfterMeetingReadinessTests|CoverDrawingTests|CoverSettingsTests|MeetingStateTests|OpenAICompatibleClientTests|T3AgentTests'`.
  Expected: FAIL.
- [ ] **Step 5: Implement.** Texts exactly as above. In `summaryModel`, `welcomeAI` and `openRouterKeyMissing`, "Accounts"
  becomes "AI and Keys". Nothing is removed yet.
- [ ] **Step 6:** `swift test`: PASS. `git grep -nE 'Settings → (Accounts|After a Meeting|AI Apps|Microphone|Screen Recording)' -- Sources ':!*Tests*' | grep -v '///'` prints nothing.
- [ ] **Step 7: Commit** `git commit -m "Settings texts and How this works"`

---

### Task 3: Drafts, controllers and the `settings` pictures

**Files:**
- Create: `Sources/KleothCore/Setup/SettingsDrafts.swift`, `app/Sources/KleothApp/DemoSettingsPictures.swift`
- Modify: `Sources/KleothCore/Config/SettingsFormValues.swift` (`userName`, default ""; three model fields; `commit`)
- Modify: `app/Sources/KleothApp/LiveHelp/LiveCheckController.swift` (`save`, `showInDemo`; "AI and Keys" at `:368`,
  `:432`, `:595`), `AfterMeeting/AfterMeetingController.swift` (`save`, `requestRemindersAccess`, `showInDemo`),
  `RecordingController.swift:2135`, `Dictation/DictationController.swift`, `Meetings/MeetingDetectionController.swift`,
  `Connect/AIAppsController.swift`, `ScreenRecording/ScreenRecordingController.swift` (`showInDemo`; the last one also
  `requestPermission()`), `DemoDirector.swift:40,87,148,161,165,422`
- Modify: `Views/KleothTheme.swift` (`enum KleothFont { static let section, small: Font }`: 15 semibold, 12),
  `Views/SettingsRouting.swift` (`sheetIsOpen`), `app/branding-src/demo/make-app-demos.sh:9` (the script's name in the comment)
- Test: `Tests/KleothCoreTests/SettingsDraftTests.swift` (new), `SettingsAccessTests.swift:236` (`SettingsFormValuesTests`
  is there)

**Interfaces:**
- Consumes: `LiveCheckSettings`, `AfterMeetingSettings`, `AfterMeetingAgent.problem`, `AfterMeetingWebhook.problem(with:)`,
  `AfterMeetingCommand.problem(path:)`, `LiveCheckValidation`.
- Produces:

```swift
public struct SettingsChange: Equatable, Sendable { public var key: String, value: String }
public protocol SettingsDraft: Equatable, Sendable {
    /// Only fields that differ from `loaded`, compared trimmed.
    func changes(since loaded: Self) -> [SettingsChange]
    /// Why Save or Turn On is refused; an empty field only when `turningOn`.
    func problem(turningOn: Bool) -> String?
}
public struct AgentDraft: SettingsDraft {
    public enum Place: Sendable { case checkThat, automation }
    public init(_ place: Place, liveCheck: LiveCheckSettings, afterMeeting: AfterMeetingSettings)
    public let place: Place
    public var host, project, provider, model, sshOptions: String
    public var contextFile: String, windowSeconds: Int, cardSeconds: Int   // .checkThat only
    public var thread, instructions: String                                // .automation only
}
public struct WebhookDraft: SettingsDraft { public init(_: AfterMeetingSettings); public var url, secret: String, transcript: Bool }
public struct CommandDraft: SettingsDraft { public init(_: AfterMeetingSettings); public var path: String, timeoutSeconds: Int }
public struct PromptDraft: SettingsDraft { public init(_: AfterMeetingSettings); public var name, text: String }

extension SettingsFormValues {              // also: userName, summaryModel, cleanUpModel, coverModel, each a Field
    /// A model field and the AI or cover engine (its raw value) it was filled for.
    public struct Model: Equatable, Sendable { public var owner: String, text: String }
    /// Which of `fields` to write, and the baseline after it. A model whose owner is not the baseline's is no edit: it
    /// becomes the baseline. No baseline (settings never read): nothing to write, still none.
    public static func commit(_ fields: [Field] = Field.allCases, current: Self, baseline: Self?) -> (write: [Field], baseline: Self?)
}

// app; both write the values, then the switch.
final class SettingsRouting { var sheetIsOpen: Bool }      // published; `pending` is nil while it is true
extension LiveCheckController { func save(_ changes: [SettingsChange], turningOn: Bool) }
extension AfterMeetingController {
    func save(_ changes: [SettingsChange], turningOn action: AfterMeetingAction?)   // live_check_ keys too
    func requestRemindersAccess() async      // asks only; the switch stays as it is
    static func newWebhookSecret() -> String?
}
```

- [ ] **Step 1: Failing tests**

```swift
@Test func onlyWhatWasChangedAndShownIsWritten() {
    var live = LiveCheckSettings(); live.host = "devbox"; live.project = "p-1"; live.contextFile = "~/notes.md"; live.windowSeconds = 90
    var after = AfterMeetingSettings(); after.agentThread = "t-1"
    let loaded = AgentDraft(.automation, liveCheck: live, afterMeeting: after)
    #expect(loaded.changes(since: loaded).isEmpty)
    var draft = loaded
    draft.host = " devbox2 "; draft.thread = ""
    #expect(draft.changes(since: loaded) == [
        .init(key: "live_check_host", value: "devbox2"), .init(key: "after_meeting_agent_thread", value: "")])
    draft.contextFile = "~/other.md"; draft.windowSeconds = 300      // not in this sheet
    #expect(draft.changes(since: loaded).count == 2)
}
@Test func aProblemKeepsTheSwitchOff() {
    var draft = AgentDraft(.checkThat, liveCheck: LiveCheckSettings(), afterMeeting: AfterMeetingSettings())
    #expect(draft.problem(turningOn: true) != nil)       // no host, no project
    #expect(draft.problem(turningOn: false) == nil)      // a cleared field shows config.json's value again
    draft.host = "dev box; rm"; draft.project = "p-1"
    #expect(draft.problem(turningOn: false) != nil)      // can never work
}
@Test func aSecondCommitAfterASheetSaveWritesNothing() {
    let opened = SettingsFormValues(outputDir: "/tmp/invented")
    var now = opened; now.elevenLabsKey = "invented-key"; now.openRouterKey = "typed"
    let sheet = SettingsFormValues.commit([.elevenLabsKey], current: now, baseline: opened)
    #expect(sheet.write == [.elevenLabsKey])
    let page = SettingsFormValues.commit(current: now, baseline: sheet.baseline)
    #expect(page.write == [.openRouterKey])                 // typed, not saved yet
    #expect(SettingsFormValues.commit(current: now, baseline: page.baseline).write.isEmpty)
    now.elevenLabsKey = ""
    #expect(SettingsFormValues.commit(current: now, baseline: page.baseline).write == [.elevenLabsKey])
    #expect(SettingsFormValues.commit(current: now, baseline: nil).write.isEmpty)
}
@Test func aModelOfTheOldAIIsNotWrittenForTheNewOne() {
    var opened = SettingsFormValues(); opened.summaryModel = .init(owner: "claude-code", text: "sonnet")
    var now = opened; now.summaryModel.owner = "codex"
    let switched = SettingsFormValues.commit(current: now, baseline: opened)
    #expect(switched.write.isEmpty)
    now.summaryModel.text = "gpt-x"
    #expect(SettingsFormValues.commit(current: now, baseline: switched.baseline).write == [.summaryModel])
}
```

  Also: a number outside the picker's choices (90 s) that nobody touched is not a change; an automation with a thread needs
  no project; `http://hooks.example.test` is refused and `https://` is not; an empty prompt is refused only when turning on;
  a new name in `SettingsFormValues` is one changed field, `.userName`; a model that differs only by spaces is not a change. The
  suite's present tests stay as they are.
- [ ] **Step 2:** `swift test --filter 'SettingsDraftTests|SettingsFormValuesTests'`: FAIL. Implement. PASS.
- [ ] **Step 3: Controllers.** `save` in `AfterMeetingController` sends `live_check_` keys to `Keychain.set`, then
  `LiveCheckController.shared?.reload()` and `refreshConnection()`; its own keys go through the rule for cleared values
  (`:422`). A refused write stops nothing: memory holds it, and Try Again writes it. Nothing in demo mode. The old `turnOn(host:project:)`, `turnOnAgent` and `generateWebhookSecret` stay until
  their callers are gone (Tasks 6 and 9).
- [ ] **Step 4: Demo states.** Each `showInDemo` starts with `guard DemoMode.isOn else { return }`, sets published values
  only, and writes nothing. For `RecordingController` add `settings: Settings?` and `credentials: Credentials?`. For
  `LiveCheckController` also whether there is a key, since `readiness` reads it from `AppConfig`.
- [ ] **Step 5: `KLEOTH_DEMO_SCRIPT=settings`.** `settingsScript` in the new file; `still` and `add` lose `private`, and
  `still` gets `keyWindow: Bool = false`, which uses `DemoWindow`, so the sidebar looks as in a window in use. For light and
  dark, every `SettingsPage.allCases` at its whole height in these states, all invented:
  - off: nothing on, no key, no AI
  - on: everything on with values; Claude Code writes, dictation on, covers by OpenRouter, two apps connected, last results
    (one failed), one "Never for" row, all permissions allowed
  - lacking: every switch on without its value, no key, all permissions refused, signed out
  - this Mac: a local server on this Mac; elsewhere: one on another machine

  Then the unreadable states, the "change not saved" line, and the window 560 and 900 high. Time limit 420 s.
- [ ] **Step 6:** Run it on the demo folder and look at every picture. It draws today's pages. Keep them outside the repo:
  they are the "before" for Task 10. `pages` and `rating` still run.
- [ ] **Step 7: Commit** `git commit -m "Settings drafts, demo states and pictures"`

---

### Task 4: The window, the sidebar, and every section on its new page

**Files:**
- Create: `app/Sources/KleothApp/Views/Settings/SettingsPieces.swift`,
  and one file per page: `SettingsGeneralPage.swift`, `SettingsMeetingsPage.swift`, `SettingsSummariesPage.swift`,
  `SettingsDictationPage.swift`, `SettingsAIAndKeysPage.swift`, `SettingsAutomationsPage.swift`,
  `SettingsPermissionsPage.swift`
- Modify: `Views/SettingsView.swift`, `Views/SettingsRouting.swift`, `Views/SettingsOverviewSection.swift:76-83`,
  `KleothApp.swift:101`, `Views/MeetingDetailView.swift:330`,
  `Dictation/DictationController.swift:1489`, `DemoDirector.swift:235,250,605-611,694-708`; the old section files, where a
  part goes to another page or an anchor changes its name (`SettingsAfterMeetingSection.swift:43-53,105`,
  `SettingsLiveCheckSection.swift:99`, `SettingsAIAppsSection.swift:48`, `SettingsDictationSection.swift`)
- Delete: `Views/SettingsPage.swift`

**Interfaces:**
- Consumes: Task 0's form; Task 1's types; Task 2's texts; `SettingsFormValues.commit`, `SettingsRouting.sheetIsOpen`.
- Produces, final: Tasks 6 to 9 change only what is inside.

```swift
struct SettingsView { init(height: CGFloat? = nil) }     // a height only for pictures
final class SettingsRouting { func go(to page: SettingsPage, anchor: SettingsAnchor? = nil) }
struct SettingsGeneralPage   { init(userName: Binding<String>, inputDeviceId: Binding<String>, inputDevices: Binding<[InputDevice]>,
                                    folder: String, tally: String?, changeFolder: @escaping () -> Void, save: @escaping SettingsSave) }
struct SettingsMeetingsPage  { init(language: Binding<String>, autoTranscribe: Binding<Bool>, model: SpeechModelStatus) }
struct SettingsSummariesPage { init(models: SettingsModels, selectedModel: Binding<String>, providerModel: Binding<String>,
                                    refreshModels: @escaping () -> Void, dictionaryText: Binding<String>,
                                    coverEngine: Binding<String>, coverAutomatic: Binding<Bool>, coverStyle: Binding<String>, coverModel: Binding<String>) }
struct SettingsDictationPage { init(models: SettingsModels, dictationModel: Binding<String>, providerModel: Binding<String>,
                                    dictionaryText: Binding<String>, elevenLabsKey: Binding<String>, save: @escaping SettingsSave) }
struct SettingsAIAndKeysPage { init(aiProvider: Binding<String>, localServerURL: Binding<String>, localServerKey: Binding<String>,
                                    elevenLabsKey: Binding<String>, openRouterKey: Binding<String>,
                                    usage: SettingsUsage, refreshUsage: @escaping () -> Void, save: @escaping SettingsSave) }
struct SettingsAutomationsPage { init() }
struct SettingsPermissionsPage { init() }
typealias SettingsSave = (SettingsFormValues.Field) -> Void
struct SettingsModels { var row: AIModelRow, catalog: [String], server: [String], isRefreshing: Bool }
struct SpeechModelStatus { var isDownloaded: Bool, sizeBytes: Int64, progress: Double? }
struct SettingsUsage { /* today's six usage states */ }

// SettingsPieces.swift
struct SettingsSectionTitle: View { init(_ title: String) }                      // 15 semibold
struct SettingsRowLabel: View { init(_ title: String, _ line: String? = nil) }   // 13 and 12
struct SettingsToggle: View { init(_ title: String, line: String?, isOn: Binding<Bool>, help: SettingsHelpPopover? = nil) }
struct SettingsHelpPopover { var about: String, text: String, extra: AnyView? }  // "How this works", 300 pt wide
struct SettingsField: View { init(_ title: String, line: String? = nil, text: Binding<String>, prompt: String? = nil, isSecret: Bool = false, commit: @escaping () -> Void) }
struct SettingsAccessibilityRow: View { init() }                                 // today's row, its two buttons and two lines
struct SettingsCalendarRow: View { init() }                                      // today's row, its three states
struct SettingsHint: View { init(_ hint: String, button: (String, () -> Void)? = nil) }   // "… — off until then"
```

- [ ] **Step 1: Window.** Task 0's result (macOS 26.6): forms A and B fail, SwiftUI removes `.resizable` and ignores
  `idealHeight`. What works: `.frame(width: 780).frame(minHeight: 560, maxHeight: 900).windowResizeBehavior(.enabled)` on
  macOS 15 and later, `.frame(width: 780, height: 720)` on macOS 14, and on the scene `.windowResizability(.contentSize)`
  with `.defaultSize(width: 780, height: 752)` (720 + a 32 pt title bar). `SettingsView(height:)` with a height is a fixed
  one, for pictures.
- [ ] **Step 2: Sidebar.** Today's `List(selection:)` (`SettingsView.swift:141`) with the eight pages: Overview in the first
  section, the other seven in the second, no headers. `SidebarMaterial` stays as it is.
- [ ] **Step 3: Pages.** Move each section to the page the tables above name, unchanged inside: the bodies come from
  `SettingsView.swift:440-960` and today's section files. `historySection`, `screenRecordingActionsSection` and the folder
  button go. General gets the field Your name. The Accessibility row and the calendar row come out of
  `SettingsDictationSection.swift` and `SettingsView.swift` into `SettingsPieces.swift` first: Tasks 6, 7 and 8 all use them, and
  Task 7 deletes the first file. Permissions shows both and the old `SettingsScreenRecordingSection` for now. The dictation
  switch gets its new name here. `SettingsCoversSection` keeps its name and `init`: `ratingScript` uses it.
- [ ] **Step 4: Saving.** `save(_ field:)` and `commitAll()` call `SettingsFormValues.commit`, write its fields and keep its
  baseline. `commitProviderModel` and the comparison at `:1142` go: a model is written for its own `owner`. Wherever a model
  field is filled (`loadFromController`, `syncProviderModels`, a new cover engine) its baseline is set with it. The dictionary as
  today, then `loadedDictionaryText` is set. `commitAll()` also runs before `pageId` changes, by hand or by a request.
- [ ] **Step 5: Routing.** `page` is `SettingsPage(stored: pageId)`. `SettingsView` follows `routing.pending`, so a request made
  while a sheet is open is followed once it closes. The pill's `.openSettings` goes to `(.aiAndKeys, .keys)` only when
  `AppConfig.credentials()` has no ElevenLabs key, before the window opens; a meeting without an AI to `(.aiAndKeys, .provider)`.
- [ ] **Step 6: Smoke test.** `:250` 780×720. One word per page that stands on the page itself and neither in the sidebar nor in
  the title bar: overview "Cloud transcription", general "Record Shortcut", meetings "Offer to record calls", summaries "Use
  personal context", dictation "fn and shift to dictate", aiAndKeys "ElevenLabs API key", automations "Write a note for each
  meeting", permissions "Accessibility". Then `go(to: .aiAndKeys, anchor: .aiApps)` and expect "Claude Desktop": it
  proves the jump too. Tasks 6 to 9 keep these words.
- [ ] **Step 7:** Both builds; `KLEOTH_NO_INSTALL=1 bash app/make-app.sh release` with its smoke test; the `settings`
  pictures: put them beside Task 3's and tick off every row of "Where everything goes". Nothing may be missing at this
  point, though it still looks like today.
- [ ] **Step 8: Commit** `git commit -m "Settings: eight pages, height can change"`

---

### Task 5: The sheets

**Files:**
- Create: `app/Sources/KleothApp/Views/Settings/SettingsSheets.swift` (frame and small sheets), `AgentSheet.swift`,
  `SpellingsSheet.swift`
- Modify: `app/Sources/KleothApp/DemoSettingsPictures.swift` (each sheet, empty, filled, with a problem)

**Interfaces:**
- Consumes: Task 2's texts, Task 3's drafts and `save`.
- Produces:

```swift
struct AgentSheet: View    { init(_ place: AgentDraft.Place, turningOn: Bool) }
struct WebhookSheet: View  { init(turningOn: Bool) }
struct CommandSheet: View  { init(turningOn: Bool) }
struct PromptSheet: View   { init(turningOn: Bool) }
struct ElevenLabsKeySheet: View { init(turnOn: @escaping (String) -> Void) }
struct SpellingsSheet: View { init(text: Binding<String>, readers: [AIInUse]) }
```

- [ ] **Step 1: One frame** for the first four: title, line, form, the problem in red, Cancel (Esc) and Save or Turn On
  (Return). The button is off while `problem(turningOn:)` has a value, except that an empty required field shows no red text
  until something was typed. These four and the key sheet set `SettingsRouting.shared.sheetIsOpen` while they show.
- [ ] **Step 2: Agent.** SSH host, T3 project, T3 provider, T3 model, Extra ssh options with today's prompts. For Check
  that: Context file, and under More the two pickers with today's values and both names; line `agentMachine`; when turning on
  first the line of the switch while off, then `checkThatTurnOn`. For the automation: T3 thread, Instructions with today's hint for an empty field; line
  `agentMachineShared`.
- [ ] **Step 3: Webhook, command, prompt.** Webhook: URL, Signing secret with Generate (into the draft) and Copy (the
  draft), Include the transcript; the line follows the draft's switch. Command: Program with Choose… (today's panel), Stop
  it after. Prompt: today's presets, name, text; no name is `AfterMeetingPromptPreset.defaultName`.
- [ ] **Step 4: Key and list.** Key: `dictationTurnOn`, a secret field, Get a key, Cancel, Turn On (off while empty). List:
  today's editor, count and `namesAndSpellings(readers)`, saved 0.5 s after typing as today
  (`SettingsDictationSection.swift:246`), Done. It never writes on opening: an unreadable `dictionary.json` reads as empty.
- [ ] **Step 5:** `swift build --package-path app`; pictures of all sheets in both looks.
- [ ] **Step 6: Commit** `git commit -m "Settings sheets"`

---

### Task 6: Meetings

**Files:**
- Modify: `Views/Settings/SettingsMeetingsPage.swift`, `Views/SettingsMeetingDetectionSection.swift`,
  `LiveHelp/SettingsLiveCheckSection.swift`, `LiveHelp/LiveCheckController.swift` (only: remove `turnOn(host:project:)`)

**Interfaces:** Consumes Task 4's pieces, `AgentSheet(.checkThat, …)`, `LiveCheckController.save`.

- [ ] **Step 1: Starting a meeting.** Offer to record calls with `offerCalls`, its popover, why it can't run, the "Never
  for" rows. "Name meetings from your calendar" with `calendar(summaryAI:)`, its popover and `SettingsCalendarRow`'s
  states: "Allowed", Enable or Open System Settings. Enable still sets `MenuView.calendarSuggestionKey` and is off in demo mode.
- [ ] **Step 2: During a meeting.** Check that with `checkThat(on:background:contextFile:)` and its popover. The switch
  opens `AgentSheet(.checkThat, turningOn: true)` when host or project is missing; it reads the stored value, so Cancel
  leaves it off. With both stored it turns on at once, as today: the line says what that sends. The hint; for a missing key with Add Key… to `.keys`. When on: the shortcut and its warning, Read
  up when the meeting starts, Transcribe during the call, and Agent: "*host*, project *first 12 characters*", Test, Edit…,
  under it the test's result.
- [ ] **Step 3: After you stop.** Transcribe every meeting, Language spoken, Speech model on this Mac with its four states
  and `modelNotDownloaded`.
- [ ] **Step 4:** Build. Pictures of the page in the five states and both looks; read every line against its switch.
- [ ] **Step 5: Commit** `git commit -m "Settings: Meetings page"`

---

### Task 7: Summaries and Dictation

**Files:**
- Modify: `Views/Settings/SettingsSummariesPage.swift`, `SettingsDictationPage.swift`,
  `Views/SettingsPersonalContextSection.swift`, `Views/SettingsCoversSection.swift`,
  `Views/SettingsDictationSection.swift` (emptied into the page and deleted)

**Interfaces:** Consumes Task 4's pieces, `SpellingsSheet`, `ElevenLabsKeySheet`, `DictationSetup`.

- [ ] **Step 1: Summaries.** Who writes: "Written by" with the AI's name or "None" and Change… to `.provider`;
  `AIModelControl` "Model" with refresh for OpenRouter; `summaryModel`. What it knows: personal context with its popover and
  rows as today; Names and spellings with the count and Edit…. Covers: as today, at the anchor `.covers`.
- [ ] **Step 2: Dictation.** "Hold fn and shift to dictate" with `dictation(ai:localServer:)` and its popover. Turning it on
  without a key opens the key sheet; Turn On sets `elevenLabsKey`, calls `save(.elevenLabsKey)`, then
  `dictation.setEnabled(true)`. With a key: as today, macOS's own question included. The hint from `DictationSetup`, with Add
  Key… for the key. The fn hint under today's condition, also with dictation
  off. `SettingsAccessibilityRow` only when access is missing. When on: Clean-up model, the two
  switches with their lines, the popover of the second, Names and spellings with Edit…. On the screen: Reset pill position.
  The 1 s look at the access stays on the switch's row.
- [ ] **Step 3:** Build. Pictures as in Task 6, and `rating`, which draws the covers section.
- [ ] **Step 4: Commit** `git commit -m "Settings: Summaries and Dictation pages"`

---

### Task 8: Overview, General, AI and Keys, Permissions

**Files:**
- Modify: `Views/SettingsOverviewSection.swift`, `Views/Settings/SettingsGeneralPage.swift`,
  `SettingsAIAndKeysPage.swift`, `SettingsPermissionsPage.swift`, `Views/SettingsAIProviderSection.swift`,
  `Connect/SettingsAIAppsSection.swift`
- Delete: `Sources/KleothCore/Setup/SetupOverview.swift`, `Tests/KleothCoreTests/SetupOverviewTests.swift`,
  `Views/SettingsScreenRecordingSection.swift`

**Interfaces:** Consumes `SettingsOverview.rows`, `Permission`, `AfterMeetingController.requestRemindersAccess()`,
`ScreenRecordingController.requestPermission()`, `RecordingController.requestMicrophoneAccess()`,
`primeSystemAudioPermission()`, `requestCalendarAccess()`.

- [ ] **Step 1: Overview.** The rows of `SettingsOverview`, each with its state and Open, or Set Up when it is not ready.
  `Facts.coverEngines` = `AppConfig.coverStatus()` unchanged, `[:]` until the first one arrives; demo mode returns `[:]`,
  so the demo states fill it. A permission never asked is passed as `.notAsked`: one that is missing gets no row.
- [ ] **Step 2: General.** You: Your name, Microphone. Files and shortcuts: Folder (path shortened in the middle, count and
  size, Change…), Record a meeting. App: Version, Check for updates every day with `updates`, Check now, Welcome tour.
  Changing the shortcut still calls `LiveCheckController.shared?.shortcutsChanged()`.
- [ ] **Step 3: AI and Keys.** AI, Keys, Apps that can read your meetings, Usage. Keys and server fields are
  `SettingsField`s with `save`. The apps' popover ends with Copy JSON and, once an app is connected, the questions with Copy
  and `askInNewSession`.
  The server's address and key show also when covers use the local server (`showsServerFields`,
  `SettingsAIProviderSection.swift:96`, ignores covers today): the Overview's button for covers leads there.
- [ ] **Step 4: Permissions.** Six rows: name, line, state, buttons of `Permission.buttons`. Lines: `microphoneAccess`;
  `callAudio`; `accessibility`, without access also `shortcutSilent`; Screen Recording: allowed `screenRecording`, else
  `screenRecordingNotAllowed`; `calendar(summaryAI:)`; `remindersAccess`. Accessibility and Calendar are the rows from
  `SettingsPieces.swift`. States are read again every
  second while the page shows. Reminders asks for access only and leaves the automation as it is. Every Allow… does nothing
  in demo mode: that copy has no reasons to show macOS, and asking would end it. Call audio shows `callAudioState` and both
  buttons.
- [ ] **Step 5:** `swift test`; both builds; pictures as in Task 6. No state may say "Allowed" for call audio.
- [ ] **Step 6: Commit** `git commit -m "Settings: Overview, General, AI and Keys, Permissions"`

---

### Task 9: Automations

**Files:**
- Modify: `Views/Settings/SettingsAutomationsPage.swift`, `AfterMeeting/AfterMeetingController.swift` (only: remove
  `turnOnAgent` and `generateWebhookSecret`), `AfterMeeting/AfterMeetingActionsView.swift:131,132` ("Settings →
  Automations")
- Delete: `AfterMeeting/SettingsAfterMeetingSection.swift`, `AfterMeeting/PromptTurnOnSheet.swift` (and its picture in
  `DemoDirector.swift:614`)

**Interfaces:** Consumes Task 4's pieces, Task 5's sheets, `AfterMeetingController.setup`, `turnOn`, `set`,
`setRemindersEnabled`, `testCommand()`, `lastResults`.

- [ ] **Step 1: After each summary**, with `automations` under the title: Write a note for each meeting, Add tasks to
  Reminders, Run my prompt on every meeting, Send every meeting to my agent. **For developers**: Send each meeting to a
  webhook, Run a command. Each has its line, its popover (Reminders and webhook have none), the anchor
  `.automation(action)`, the hint, and when on its details and last result.
- [ ] **Step 2: Turning on** as today: ready → on; else the folder panel, the program panel, or the sheet with Turn On.
  Reminders ask macOS. The switch reads the stored value.
- [ ] **Step 3: Details.** Note and Reminders in the page. The file name is saved on Return, on losing focus and when the
  page goes. Prompt: its name. Agent: today's connection line. Webhook: the host only, never the path or query, since they
  can hold a token. Command: the file name, Test and its result. The last four have Edit….
- [ ] **Step 4:** Build. Pictures as in Task 6.
- [ ] **Step 5: Commit** `git commit -m "Settings: Automations page"`

Your prompt without an AI (found in Task 5): readiness only checks that the prompt has text, so the Overview counts it as on
and ready. The Overview row and the hint on this page must say it needs an AI. Only what is shown changes: `readyActions`
stays as it is, or an AI that is away for a moment would silently skip the prompt.

---

### Task 10: Documents, ticking off, full check

**Files:** `CHANGELOG.md`, `CLAUDE.md`, `README.md:91,186,190,193-229,299,353,371,379,425`, `docs/ai-providers.md:28`,
`docs/dictation.md:59,73,75`, `docs/after-meeting.md:4,196,229,235`, `docs/meetings.md:54,67,126`,
`docs/screen-recording.md:60`, `app/smoke-test.sh:11`, `app/make-dmg.sh:77-78`, `docs/plans/2026-12-23-redesign.md` (the places in "Where the design
is wrong or silent"). Unused texts in `SettingsText.swift` and comments that name old pages.

- [ ] **Step 1: Changelog**, one line each:
  - Changed: "Settings has eight pages, and the window can be made higher."
  - Changed: "Settings: details of how something works are behind How this works."
  - Added: "Settings → Permissions shows what macOS allows, and General has your name."
  - Changed: "Turning on dictation without an ElevenLabs key asks for it."
  - Changed: "A pasted key is saved when you leave the field."
  - Fixed: "The agent's connection can be changed when Check that is off."
- [ ] **Step 2: Documents.** README's list of pages becomes the eight. `CLAUDE.md`: the `settings` script, the core files, the
  pages and where old values land, how the window's height works, `SettingsFormValues.commit`, sheets and `sheetIsOpen`,
  Reminders access also from Permissions, one State line. Correct what these changes make wrong.
- [ ] **Step 3: Tick off** every row of "Where everything goes". Then every key: for each constant in `Keychain.Account`,
  `AfterMeetingSettings.Key.all` and `LiveCheckSettings.Key.all`, name the file that writes it from Settings, or find it
  under "Keys without a control". Then every `Text`, `Label`, `Button`, `Toggle`, `Picker` and `help` of the old files
  (`git show <base>:…`) against the new ones.
- [ ] **Step 4: Privacy by hand.** The 0.10.0 and the new text of every feature that sends something, side by side. Each fact
  is in the line, in the popover, or in the table at the end of this page. A fact in none of them goes back in.
- [ ] **Step 5: Full check**

```bash
D=$(mktemp -d)
swift build && swift test
swift build --package-path app && swift test --package-path app
KLEOTH_NO_INSTALL=1 KLEOTH_SMOKE_FRAMES="$D/smoke" bash app/make-app.sh release
bun app/branding-src/demo/make-pages-data.ts "$D/data"
for S in settings pages rating; do
  KLEOTH_DEMO_SCRIPT=$S KLEOTH_DEMO_FRAMES="$D/$S" bash app/branding-src/demo/make-app-demos.sh "$D/data"
done
git grep -nE 'Settings → (Accounts|After a Meeting|AI Apps|Microphone|Screen Recording)' -- app/Sources Sources README.md 'docs/*.md' app/smoke-test.sh
git grep -nE '(Settings|→) →?$|^Accounts\.|in Accounts' -- app/Sources Sources README.md 'docs/*.md' app/make-dmg.sh
```

  Expected: all pass; the first `git grep` prints only `docs/SESSION-LOG.md`, if anything; in the second,
  names broken over two lines, no old page is left. Look at every picture: nothing cut off
  or under 11 pt, the unfocused selection visible in both looks, long hosts and folders shortened, every line true for its state.
- [ ] **Step 6: Commit** `git commit -m "Docs: Settings pages"`


Old page names left by Task 2, to be corrected here: `README.md` 91, 194, 371; `docs/after-meeting.md` 4, 229; comments in
`Providers/ProviderStatus.swift` 32, 44. (`AfterMeetingActionsView.swift` 131–132 is Task 9's.)

Also left for here, from Tasks 4 and 5:
- A lasting check that typed values are saved: on losing focus, on a page change, on closing, and the old AI's model before the
  AI changes. Task 4 proved the four with a probe it removed; it belongs in the `settings` script, in a hidden window, with
  each of the four undone once.
- `app/smoke-test.sh:11` still says seven pages; `openRecordingsFolder()` is unused.
- `promptTurnOn` and `PromptTurnOnSheet.swift` go once nothing shows them.

---

### Task 11: Review and release

- [ ] Independent review of the branch against this page, first the five points of Review Focus, then the claims in the two
      text tables against the code that sends. Fixes with a test that failed first where the code is in KleothCore.
- [ ] The owner reads the two text tables before the release (design §9). Changes go into `SettingsText`, `SettingsHelp` and
      this page.
- [ ] Merge when CI is green. Release as 0.11.0 by `docs/RELEASING.md` and install it on both Macs.
- [ ] Neither a test nor a picture covers these. Say so in the report to the owner: real clicks and typing; focus and arrow
      keys; VoiceOver; resizing by hand; a page request while a sheet is open; macOS's own questions and what they leave behind; the open panels; a write to the
      real Keychain from a sheet; the jump from the pill; macOS 14 and 15.
- [ ] Give the user this list, and nothing longer: 1. Open each page once and check that your values are there. 2. Automations:
      Edit… on the agent, change nothing, Save; then Test on Meetings. 3. Move through the sidebar with the arrow keys, then
      with VoiceOver. 4. Make the window higher, close and open Settings. 5. Read the lines on Meetings and Automations.

---

## What the owner would notice

Everything that differs from the approved design, and nothing else. The builder keeps this table true.

| Approved | Now | Reason |
|---|---|---|
| Calendar: "The event stays on this Mac. Its people's names go to *AI* with the summary." | "The title and people's names go to *AI* for each summary." | The title goes too. |
| Transcribe every meeting: "On this Mac. Nothing leaves it." | "On this Mac. Then the transcript goes to *AI* for the summary." | It does. |
| Check that, off: "On ⌥⌘A, the last minutes of sound go to ElevenLabs and the words to your agent." | "At each start your agent gets title, people, notes and context file, on a press the words. ElevenLabs gets the whole call's sound. …" | Turning it on turns Read up and Transcribe during the call on too. |
| Read up and Transcribe during the call: off | on once Check that is turned on, as today | Not changed; their lines are in view. |
| Dictation: "Hold fn and shift, speak, release. …" | the switch is called "Hold fn and shift to dictate", the line starts "Speak and release." | It was said twice. |
| Dictation: no text for "no AI" | "No AI is set up, so the text is pasted as heard." | A name would be wrong. |
| "The text stays on this Mac" with any local server | only when the server is on this Mac | It can be another machine. |
| Personal context: "people notes" | "your notes about the people, when you met them" | Both go. |
| Your name: "Finds your tasks and your lines." | "Names you in new transcripts, also those an AI gets, and finds your tasks." | The name goes with the transcript. |
| OpenRouter key: no text | "For summaries, clean-up, covers and your prompt. Automatic uses it when …" | It is used without being chosen. |
| Note: "Saves a Markdown file." | "Saves a Markdown file, which syncs if its folder does." | Then the note leaves the Mac. |
| Text around the cursor, no AI: no text | "No AI is set up. OpenRouter and Claude Code would get your selection and nearby text." | Nobody gets it now. |
| AI apps: a copy of the file is kept | only for Claude Desktop and Cursor | The others change their own settings. |
| Webhook and Command: "Off", Set Up… | a switch like the others, Edit… when it is on | One control for one value. |
| Names of the automations in the mockup | today's names | Easier to find again; "my tasks" would be wrong with "Everyone's". |
| Overview: a Set Up button per automation | one row "Automations", and one more for each that lacks something | Six rows for things that are mostly off. |
| Overview without Cloud transcription | it is there | It is there today. |
| Overview, macOS: "Microphone, call audio, Accessibility: Allowed" | without call audio | macOS doesn't say. |
| Call audio, Screen Recording: "Ask" | the button says "Allow…"; Screen Recording has it too when never asked | An app that never asked is not in macOS's list. |
| Written by: a picker on Summaries | the name, with Change… to AI and Keys | There is one setting for summaries and clean-up. |
| Agent's fields under Check that only | the same sheet also from Automations | That automation works without Check that. |
| Agent and webhook in a sheet | also command and prompt text; saved with Save | A half-typed value is never used. |
| Reset pill position in Dictation | shown also with dictation off | The pill shows for every meeting. |
| Folder: typed or chosen | only chosen | A half-typed folder could be saved. In the panel, ⇧⌘G takes a path. |
| A pasted key is saved when the field loses focus | also when the page changes | The field is gone then without losing focus. |
| The selected page is always grey | blue while the list has the focus (after a click), grey otherwise | macOS draws its own list so. |
| Page title 22 bold | the title bar's own size, as now | It is the window's title. |
| The pill's "Add an ElevenLabs key" and "Settings…" open Settings | without a stored ElevenLabs key both open AI and Keys, at Keys; else the last page | They are one action. |
| Window 720 high at first, 560 to 900 | the first opening after the update is 560 high; on macOS 14 the height is fixed at 720 | macOS restores the old size; macOS 14 has no call for it. |
