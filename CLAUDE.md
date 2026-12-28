# Kleoth

Local-first macOS voice & capture app: dictation, bot-free meeting recording, screen recording. Native Swift 6 /
SwiftUI menu-bar app and a `kleoth` CLI. Captures mic + system audio locally → transcribes →
summarizes → writes Markdown/JSON the user owns. Public repo: github.com/ofcRS/kleoth (Apache-2.0).

Keep this file short: commands, architecture, decisions, gotchas. Session narrative goes in
`docs/SESSION-LOG.md` (archived history) or the design docs under `docs/plans/`, never here.

## Environment
macOS 26 (Tahoe), Apple Silicon, Swift 6.4, Xcode 27.0 (since 2026-10). Floors: KleothCore/CLI = macOS 13; app = 14.4.
Liquid Glass gated behind `if #available(macOS 26, *)`. Our own glass: the pill and the Check that card (sidebars and toolbars are the system's).

## Commands
```bash
swift build && swift test                        # core + CLI (1920 + 25 tests); CI: .github/workflows/tests.yml (+ app smoke, pill film guard, marketing)
swift build --package-path app                   # app package
swift test --package-path app                    # KleothCaptureTests: file/format logic on synthetic buffers (no mic)
bash app/setup-signing.sh                        # once: "Kleoth Self-Signed" cert (Accessibility/TCC trust binds to it)
bash app/make-app.sh release                     # bundle + sign + smoke test + install /Applications/Kleoth.app (KLEOTH_NO_INSTALL=1: dist only)
bash app/smoke-test.sh [Kleoth.app]              # the shipped app, build folders hidden: the window + all Settings pages (KLEOTH_SMOKE_FRAMES=<dir>)
pkill -x Kleoth; open -a Kleoth                  # relaunch (make-app does NOT kill the running instance)
pkill -x Kleoth; open -a Kleoth --args -KleothSimulateFirstRun YES   # first-run flows again, this launch only
bash app/make-dmg.sh                             # app/dist/Kleoth-<version>.dmg (version = app/bundle/Info.plist)
bun app/make-appcast.ts                          # the update feed for that DMG → app/dist/appcast.xml (Keychain EdDSA key; refuses loudly)
bash app/updater-e2e.sh [Kleoth.app]             # Sparkle end to end on copies (dev.kleoth.updateprobe), throwaway key, local feed: refuse tampered, install
app/.build/debug/updatecheck <copy.app> --feed <url> | --compare <a> <b>   # Sparkle's updater on a COPY, printing driver (refuses /Applications, dev.kleoth.app)
bun test ./app/make-appcast.test.ts ./marketing/sync.test.ts   # feed parts + release-gate parser
swift run kleoth summarize <dir> --model <slug> --provider claude-code|codex|local|openrouter  # re-summarize in place
swift run kleoth illustrate <dir>... [--engine codex|openrouter|local] [--style random|free-hand|one-set|one-set-words|one-story|film-poster|brand-world] [--dry-run] [--force]   # meeting covers; --dry-run = scene only
swift run kleoth list|show <meeting>|search <words> [--dir d] [--json]   # read only; search --stats; KLEOTH_SEARCH_CACHE=<dir> moves the cache
swift run kleoth mcp [--dir d]                   # read-only MCP server on stdio; test with a scripted client over pipes, NEVER by adding it to the owner's AI app config
swift run kleoth actions status|run <meeting> --action notes|webhook|agent|prompt|command|test   # after-meeting actions headless (prompt: a stub OpenAI-compatible server on 127.0.0.1; agent: never a real host); probe with CFFIXED_USER_HOME=<scratch> (config.json) + --dir, invented folders, never the owner's scripts

# Headless probes (use --product, not --target — --target links no binary)
swift build --package-path app --product localtranscribe && app/.build/debug/localtranscribe <meeting-dir> [scribe]
app/.build/debug/recombine [--dry-run] <meeting-dir | folder of meetings>   # the launch repair of ≤ 0.5.7 wrong-rate meeting.m4a (--dry-run only reads; refuses while Kleoth runs)
app/.build/debug/relabel [--dry-run | --out <dir>] [--verbose] <meeting-dir | folder>   # per-word You/Them for an old cloud transcript from its lanes, no Scribe; keeps transcript.before-relabel.json; never automatic
swift build --package-path app --product dictate && app/.build/debug/dictate 4 [--no-polish] [--device <uid>] [--provider claude-code|codex|local|openrouter] [--text "<raw>" --runs N]
app/.build/debug/dictate --file <audio> [--fail-first N] [--keep-on-failure]   # real clip through the Scribe retry policy; N injected transient failures; keep → a REAL pending History row
app/.build/debug/dictate --text "<raw>" [--before s] [--after s] [--selection s | --reference s] [--single-line] [--no-polish]   # synthetic focused field → placement, gate, paste; `--focus-probe --help` = the AX probe (reads the app in front: only with the user)
swift build --package-path app --product livecheck && app/.build/debug/livecheck --help   # Check that headless: lane files (or --text) → tail → Scribe → T3 over ssh, timings; --transcribe-only, --dry-run, --check (= Settings Test), --chunks [--cut-at …] [--compare] [--ring s] [--fail-chunks n] (background chunks vs one pass, no T3; --ring 360 = the app's ring letting go of old audio, --fail-chunks = backoff + gap); a live run (--prepare, --background) starts a REAL T3 thread
swift build --package-path app --product screenrec && app/.build/debug/screenrec 10 [--inspect f.mp4] [--extract f.mp4] [--words f.m4a] [--sidecar f.mp4 --title T]
swift build --package-path app --product micwatch && caffeinate -s -i app/.build/debug/micwatch --seconds 25 --detector   # who holds the mic: bundle ids, pids, owner method, offers; never titles. --titles only with the user (the terminal's grants)
swift build --package-path app --product micopen && caffeinate -s -i app/.build/debug/micopen 13   # holds the mic from another process, samples discarded; exit 3 without an existing mic grant (never prompts)
app/.build/debug/micopen --start-times 3 [dictation|engine]   # press to first audio, dictation's microphone beside an AVAudioEngine; no names, no audio kept
swift run --package-path app $(bash app/sdk-stamp.sh flags) pillsandbox # pill playground (without the flags: the pre-26 look); bash or zsh: fish doesn't split `$(…)`
bash app/sdk-stamp.sh check <binary>              # minimum 14.4 and SDK ≥ 26 in the binary, or exit 1 (make-app, the demo and the film scripts run it)
app/.build/debug/pillsandbox --film <dir> --edge right --sequence idle,armed,listening,done,idle   # filmstrip PNGs (step@secs; --demo dictation|screen composes README frames)
app/.build/debug/pillsandbox --film <dir> [--start-delay s] [--start-block s] --sequence peek,press:center,move:240:80@1,release   # a real drag (lose-mouseup = a lost mouse-up); app-like start timing
bash app/pill-film-check.sh [--quick] [out-dir]  # 25 films, ~5 min, `--check-content --motion on`: fails on a settled EMPTY pill, a stuck transition, a capture with no bar; --quick = CI's 4 (~45 s)
bash app/branding-src/demo/make-demos.sh                          # README demo GIFs from the real pill → docs/assets/demo-*.gif
bash app/branding-src/demo/make-app-demos.sh                       # README pictures, light + dark: docs/assets/{meeting-page,call-page,menu-bar}-*.png, a KleothDemo.app copy (-KleothDemo), no window on screen
bun app/branding-src/demo/make-pages-data.ts <dir> && KLEOTH_DEMO_SCRIPT=pages KLEOTH_DEMO_FRAMES=<out> bash app/branding-src/demo/make-app-demos.sh <dir>   # one picture per state, page, notice and Settings page, light + dark, no window on screen; look at them, never commit them
KLEOTH_DEMO_FRAMES=<out> bash app/branding-src/demo/make-app-demos.sh <dir>   # the cover's place as pictures, light + dark, same data
KLEOTH_DEMO_SCRIPT=page KLEOTH_DEMO_FRAMES=<out> bash app/branding-src/demo/make-app-demos.sh <dir>   # the meeting page used with mouse and keys below the desktop picture (screen on): ticks, titles, following, reload, quick switching, the cover's place at every size; run after every change to it
bun app/branding-src/demo/make-pages-data.ts <dir> --window && KLEOTH_DEMO_SCRIPT=window KLEOTH_DEMO_FRAMES=<out> bash app/branding-src/demo/make-app-demos.sh <dir>   # the window: sidebar and widths, links, selection, titles, filter, Transcribe All, dictations, then pictures at 760–1,600 pt (~6 min); run after every change to it
KLEOTH_DEMO_SCRIPT=find KLEOTH_DEMO_FRAMES=<out> bash app/branding-src/demo/make-app-demos.sh <dir>   # Find on the same `--window` data: the panel, Show All against the old field, opening at a word, ⌘F, then the pictures (~5 min)
KLEOTH_DEMO_SCRIPT=menu KLEOTH_DEMO_FRAMES=<out> bash app/branding-src/demo/make-app-demos.sh <dir>   # the menu bar window in a real menu bar item, and its icon; same `--window` data (~3 min); KLEOTH_DEMO_SCRIPT=call = the page of a call with a made-up recorder
bun app/branding-src/demo/make-search-library.ts <new dir> [1000] && KLEOTH_SEARCH_LIBRARY=<new dir> swift test -c release --filter MeetingSearchSpeedTests   # search under 0.3 s
KLEOTH_ATTRIBUTION_VOICES=<folder> swift test -c release -Xswiftc -enable-testing --filter AttributionSimulationTests   # You/Them on 7,168 synthetic meetings, a table (~1 min); before and after every change to attribution
KLEOTH_DEMO_SCRIPT=settings KLEOTH_DEMO_FRAMES=<out> bash app/branding-src/demo/make-app-demos.sh <dir>   # Settings: first the checks (stored values, typed values, words, sheets: the first wrong one fails it), then every page and sheet in each state (~10 min)
bun app/branding-src/demo/make-demo-data.ts <dir> [--provider local]   # fictional meetings/recording for KLEOTH_DEMO_SCRIPT=meeting|viewer, real on-device transcripts + summaries (default: Claude Code)
bun ~/.claude/skills/gpt-images/scripts/gpt-images.ts app/branding-src/<set>/jobs.json           # brand imagery (brief: app/branding-src/BRAND.md)
bun marketing/sync.ts check [--offline] | apply [--no-remote]   # public texts: drift report / rewrite README hero, cask, Raycast, images, GitHub About+topics
bun test ./marketing/sync.test.ts                              # release-gate command parser
```
Logs: `/usr/bin/log stream --predicate 'subsystem == "dev.kleoth"'` (categories `Dictation`, `MeetingLanes`, `Microphone`,
`DictationHotkey`, `Covers`, `MeetingDetection`, `MicActivity`, `LiveCheck`, `PillTrace` — the latter needs `defaults write dev.kleoth.app KleothPillTrace -bool YES`
and a relaunch: resizes plus every show/dismiss/backdrop/beat/hover decision, phases as kinds and ids only).
Crash reports: `~/Library/Logs/DiagnosticReports/Kleoth-*.ips`. Reset TCC: `tccutil reset ScreenCapture|Accessibility dev.kleoth.app`.

## Architecture — two SwiftPM packages
**Root package** (macOS 13, dep: swift-argument-parser)
- `KleothCore`: Models, `HTTPTransport` seam, `Transcription/` (`Transcriber` protocol, `ScribeClient`,
  normalizer), `Summarization/` (`OpenRouterClient`, `Summarizer`, `ModelCatalog`), Rendering,
  SpeakerMapping, `Storage/MeetingStore` (+ `UnfinishedMeeting` = the `.recording` marker and its verdict), `Status/` (`MeetingCondition` = a
  meeting's one state + notes + Try Again from facts, `MeetingStatusStore` = `status.json`, `MeetingTaskStore` = `tasks.json`, `MeetingProblem` = where a failure is said),
  `Window/` (`WindowColumns` = which columns fit, `MeetingSelection`, `MeetingList` = days, filter, repeating, `MeetingListFacts` = what a
  row says, `DictationListing`, `FindPanelState` = ⌘K's groups, choice and late answers, `FindPanelLists` = its search in dictations and recordings, `CallPlace` = where the call's page leads), `MenuBar/` (`MenuNotice` = the one that shows, `MenuLatest`, `MenuNext`, `MenuBarIcon`, `EarlierApp` = Dictate's wait, `AfterStop`), `Page/` (a call: `LiveCall`, `CallLevels`, `LastTime`; the meeting page without a view: content, `PageFind` = ⌘F's matches, `PageHold`, facts, cards, commands, copied text, ticks, transcript blocks and timeline), `Config/` (Settings, Credentials, Keychain,
  `SettingsAccess` = the settings item's read outcome, write gate, retry, first run, withheld settings; `SettingsStore` = the
  item's state machine over a `SettingsKeychain` protocol (fake in tests); `SettingsFolders` = the fallback folder + moving a
  meeting home; `SettingsFormValues`), `Pipeline/`,
  `Dictation/` (chord machine, polisher, log store, `PillGeometry`, `PolishGate`,
  `DictationTranscription` = Scribe budget + retry policy, `DictationAudioStore` = kept clips,
  `DictationContextPolicy`/`DictationContextFit`/`DictationInsertionPlan` = field context), `ScreenRecording/`
  (defaults, geometry, session machine, audio math, `Record`/`Store` transcript sidecar, `ScreenRecordingNote` = what was odd), `Usage/`,
  `Covers/` (`CoverPlanner` = look → scene → name check, `CoverStylePicker`, `CoverHistory` = neighbours, earlier covers, taste,
  `CoverNameGuard`, `CoverScenePrompts`, `CoverFeedback`, drawing, store, engines, `CoverPlace` + `CoverPageOffset` = where a cover's page rests and stays), `Meetings/` (call detection: `MeetingAppCatalog`, `MeetingServiceMatcher`,
  `MeetingSource`, `MeetingDetector` = the pure offer machine, `MeetingContext` + `MeetingAttendee`, `MeetingNaming`,
  `CalendarEventMatcher` (+ pinned `CalendarEventKey`, `UpcomingEvents` = Up next, `MeetingCalendar` = one read for a call, `CalendarEvents` = its answer)), `PersonalContext/`
  (`PersonalContextPrompt` = the pure block builder, `PersonalContextFiles`, `ContextMeetingScan` + `EarlierMeetings`,
  `PeopleDirectory`, `PersonalContext` = prepare/preview/`context.json`), `Concurrency/` (`withTimeout`, `withDeadline`, `TerminationJoin` = the quit waits for every capture), `Updates/` (`UpdatePolicy`: when
  Sparkle may relaunch, who shows a scheduled find), `LiveHelp/` ("Check that": `LiveCheckSettings` + validation,
  `LiveCheckRemote` = the one ssh/remote-string builder, `T3Agent` + exit-code map, `LiveCheckPrompt` = seed/check
  messages with fenced quoted data, `LiveCheckLedger`/`LiveCheckAnswer`, `LiveCheckMachine`, `LiveCheckRecordStore`,
  `PCMTailRing`, `LiveCheckChunking` + `LiveCheckHeard` = background chunks and the meeting's words,
  `LiveCheckPreparation` = when and how much to prepare), `Library/` (`MeetingLibrary` = list/resolve meeting folders,
  tolerant; `MeetingFiles` = no-link reads + audio lengths; `MeetingReading`, `LibraryJSON` = the shapes `--json` and MCP
  share, `JSONValue`; `Search/` = `SearchText` + `Lemmatizer`, `SearchQuery`, `SearchEntry` cache files,
  `MeetingSearchIndex` + `MeetingSearch`, `SearchMarks`), `MCP/` (`MCPServer` = JSON-RPC, both eras; `RawJSONIDs`; `MeetingsMCP` = the
  five tools; `MCPStdio`), `AfterMeeting/` (`AfterMeetingSettings`, `AfterMeetingRecord` + `AfterMeetingStore` =
  `actions.json`, `AfterMeetingRetry` + `AfterMeetingPlan` = the pure decisions, `AfterMeetingCommand`,
  `AfterMeetingReminders` behind `RemindersBackend`, `AfterMeetingNote`, `AfterMeetingWebhook`, `AfterMeetingEngine` =
  one attempt recorded, `AfterMeetingMeeting` + `AfterMeetingLink` (`kleoth://meeting/<id>`), `AfterMeetingSample`,
  `AfterMeetingScan`, `AfterMeetingSetup` = readiness (`readyActions`, legacy "not set" failures), `AfterMeetingQuoted`
  = the meeting as fenced blocks, `AfterMeetingPrompt` + `AfterMeetingPromptPreset`, `AfterMeetingAgent` +
  `AfterMeetingAgentLink`), `Setup/` (`FeatureReadiness`, `SettingsPage` + anchors, `SettingsOverview` = the Overview's rows, `Permission`, `MenuText`, `SettingsText` = the lines of
  Settings, welcome and notices, `SettingsHelp` = the "How this works" texts, `SettingsDrafts` + `SettingsSheetState` = what a sheet edits and writes), `Connect/`
  (`AIAppConnector` = status/connect/disconnect per AI app, `MCPJSONConfig`, `AIAppEnvironment` = injected paths).
- `kleoth` CLI: `transcribe`, `summarize` (`--no-context`), `rename`, `render`, `illustrate`, `list`, `show`, `search`, `mcp`,
  `context preview|people`, `actions status|run|test`. `KleothCoreTests`; `KleothCLITests`
  (`@testable import kleoth`: what a command sends and records).

**`app/` package** (macOS 14.4; deps: `..` as `.package(name: "kleoth-app", path: "..")`,
KeyboardShortcuts 2.4.0 vendored in `app/Vendor/` with a one-line patch, WhisperKit 0.18, Sparkle 2.10.1 binary XCFramework)
- `KleothCapture`: `Recorder` (mic.m4a + system.m4a → 2-channel meeting.m4a; lanes ADTS until stop: `CaptureLaneFile`; `UnfinishedMeetingRecovery` = the launch pass), `MicCapture`,
  `MicrophoneFeed` (the microphone of meetings and screen recordings, over `InputUnit`), `LaneRecording` (a lane on the session's time line),
  `SystemAudioTap` (Core Audio process tap), `LocalTranscriber` (WhisperKit), `DictationCapture` (its microphone = `InputUnit`),
  `InputDevices`, `AudioFormat` (AAC bit-rate clamp, `TapWriter`), `ObjCExceptions`,
  `ScreenRecording/` (`ScreenRecorder` + sources/sink/mix pump/frame gate/`MovieWriter`), `Meetings/`
  (`MicActivityMonitor`, `MicOwnerResolver`, `WebCallAssertions`, `WindowTitleReader`), `LiveHelp/` (`LiveTail` =
  both lanes at 16 kHz in memory, fed after each file write; `LiveTailTranscriber`; `LiveCheckSession` = one meeting's
  presses, shared by the app and `livecheck`).
- `KleothObjC`: `KLCatchObjCException`.
- `KleothPillUI`: the pill (`DictationPanel`, `DictationPillController`, model, view, `PillMenu`,
  `PillTypes` = the contract). Shared by the app and `pillsandbox`.
- `KleothApp`: `MenuBarExtra` agent; `RecordingController` (meetings + serial pipeline queue),
  `DictationController`, `FocusedTextReader` (the only code that reads another app's text; call detection's
  `WindowTitleReader` reads window titles only), `ScreenRecordingController`, `PillCoordinator` (single face
  in front of the pill: dictation, screen recording, meetings), `Meetings/` (`MeetingCaptureTypes`,
  `MeetingPillBridge` = the meeting side's face in front of the pill, `MeetingDetectionController`,
  `CalendarLookup`, `LiveCalls` = the calls that record or are saved), `LiveHelp/` (`LiveCheckController` = hotkey + card + Settings Test, `LiveCheckCard`,
  `SettingsLiveCheckSection`), `Connect/` (`AIAppsController`, `SettingsAIAppsSection`),
  `Views/SettingsRouting` (page + anchor, and the one sheet), `BundledTool` (the helper's path, quarantine), `AppConfig` (Settings + Keychain overlay),
  `Keychain` (the `SecItem*` adapter under `SettingsStore`, writes on a serial queue), `SettingsAccess` (the item's read off
  main, installed in `finish`, retries, `whenAvailable`) + `SettingsReload` (the one reload path), `Covers/CoverController`,
  `AfterMeeting/` (`AfterMeetingController` = the serial worker + 30 s retry clock, `ReminderStore` = EventKit, the
  `CalendarStore` idiom, `AfterMeetingActionsView` = the meeting page's rows), `Updates/UpdaterController`
  (the only Sparkle code), `MenuBarIconView`, `Views/` (`Menu/` = the menu bar window, `Window/` = the one window:
  `MainWindow` (what it shows; every link is `show(_:)`), `WindowLayout`, `WindowQuestions`, sidebar, lists, `DictationsPage`, `FindPanel` + `FindField`, `CallPage`, `MeetingFinder` = the search's worker; `MeetingCoverTile`/`MeetingCoverMenu`, `MeetingDetailView` = the meeting page and its `MeetingPageModel`,
  `Meeting/` = its cover, slim bar, header, tasks, texts, transcript, cards, player, toolbar and scrolling, SettingsView = flat `HStack` sidebar and
  every field's state, `Settings/` = a file per page, their rows and the sheets, Onboarding, recordings viewer), App Intents, `kleoth://` URL scheme.
  No test target (`KleothCaptureTests` covers `KleothCapture` only).
- Executables: `taptest`, `localtranscribe`, `recombine`, `relabel`, `dictate`, `screenrec`, `pillsandbox`, `micwatch`, `micopen`, `updatecheck`, `livecheck`.

Design docs (binding contracts, error matrices, manual checklists): `docs/plans/2026-09-03-dictation.md`,
`docs/plans/2026-09-06-screen-recording.md`, `docs/plans/2026-09-07-recordings-viewer.md`,
`docs/plans/2026-09-23-dictation-retry.md`, `docs/plans/2026-09-24-summary-truncation-and-onboarding-skip.md`,
`docs/plans/2026-09-24-positioning.md`, `docs/plans/2026-09-24-demo-mode.md` (`-KleothDemo`: what a demo launch must never do),
`docs/plans/2026-09-24-meeting-illustrations.md`, `docs/plans/2026-09-24-dictation-context.md`,
`docs/plans/2026-09-24-meetings-in-the-pill.md`, `docs/plans/2026-11-16-updater.md`, `docs/plans/2026-12-03-live-check.md`,
`docs/plans/2026-12-06-meetings-mcp.md`, `docs/plans/2026-12-06-personal-context.md`, `docs/plans/2026-12-06-after-meeting.md`,
`docs/plans/2026-12-07-unfinished-meetings.md` (quit/crash/kill during a meeting), `docs/plans/2026-12-08-connect-ai.md`
(AI apps, readiness + Overview, Your prompt, Your agent), `docs/plans/2026-12-23-redesign.md` (the new window, stages 1–8) +
`…-stage-2-plan.md` (states and words) and `…-stage-4-plan.md` (the meeting page); their last tables = what differs from the design.

## Data on disk
- Meeting = `~/Kleoth/meeting-yyyy-MM-dd-HHmmss/`: `mic.m4a`, `system.m4a`, `meeting.m4a`,
  `transcript.{json,md}`, `summary.{json,md}`, `speakers.json`, `meta.json`; optional
  `variants/<tier>/` archives the non-active transcript tier. Only `MeetingStore.save` writes a new
  `transcript.json`, and first copies the one on disk, with its summary, to `variants/<its tier>/`; if that fails it writes
  nothing (`relabel` keeps its own copy). Every meeting has `meta.json` from stop (title,
  participants, consent, `context` = app/service/origin/mic seconds/calendar event/a window title that named a
  meeting; since `feature/personal-context` also `calendar_event_id`/`calendar_series_key`/`calendar_name`/
  `calendar_attendees`/`calendar_organizer` (`{name, email, is_user, status}`)/`calendar_notes` ≤ 4,000); no
  `transcript.json` = "Not transcribed"; a meeting recorded before 0.5.1 may still lack `meta.json`.
  While it records (since `fix/quit-during-meeting`): `mic.recording.aac`/`system.recording.aac` (ADTS) and a hidden
  `.recording` marker (`{"host": 16 hex of SHA-256 of the hardware UUID}`), flock'd by the recording process; the stop
  turns them into the usual files and removes the marker. A folder still holding either is finished by the launch pass
  (`UnfinishedMeetingRecovery`); another Mac's marker is never touched. A lane with damage skipped keeps its source as
  `<lane>.recording.damaged.aac`, and so does a lane that can never be read (no frame, not AAC-LC: `.unusable`, no
  `<lane>.m4a`; the meeting goes on with the other side and says which is missing); a shorter `.m4a` the pass
  finished a longer in-flight lane over is kept as `<lane>.before-recovery.m4a`, an in-flight file beside an `.m4a`
  it could not compare as `<lane>.recording.kept.aac`. Only a finish failure that may pass (I/O, no space) holds the
  meeting back from transcription (never from one side alone). UserDefaults `dev.kleoth.unfinishedMeetingHandOff` =
  folders the pass handed to transcription (once each; `<path>#again` = the one more once a lane was finished later).
  Keys `meeting_detection` (`"true"` opt-in) and `meeting_detection_ignored` (a JSON object STRING, key → name;
  keys `app:`/`site:`/`webcall:`/`browser:` + bundle id or service id).
- `status.json` in a meeting folder (none = nothing to say): `version` 1; `failure` {`step` summary/transcription/audio,
  `message` ≤ 300 characters, one scrubbed line, `engine` cloud/on_device, `at`, `dismissed_at`, `not_sent` = held back because the AI changed, never called failed}, one per meeting, the newest;
  `missing_lanes` (only `"mic"`); `outdated_summary` (the summary is from an earlier transcript). Only the app records a
  failure or the microphone, never in demo mode; `MeetingStore.save` (CLI too) clears a failure whose file is new
  (`summaryIsNew: false` for a rewrite) and sets or clears the flag; a version put away keeps its flag and failed summary in
  `variant.json`, written before the files move. A failure older than its step's file is ignored. Writes hold `.status.lock`,
  keep unknown keys, never go through a link or over a file that isn't a JSON object. Limits: ≤ 0.9.1 ignores the flag;
  `kleoth summarize` during a rerun in the app can remove it; a broken or linked `status.json` can't hold it.
- `tasks.json` in a meeting folder (none = nothing ticked): `version` 1, `tasks` [`key` = `AfterMeetingReminders.itemKey`,
  `done_at`], ticked tasks only, never their text; one for every version of the transcript. Only the app writes it, never in
  demo mode, under `.tasks.lock`; unknown keys kept, an unreadable or linked file never written over ("Ticks can't be read.");
  removed when nothing is left in it. Ticks go to `kleoth show`/`--json` and MCP (`done`, null = unreadable), nowhere else.
- Personal context: `<output dir>/context/me.md` (the user's; template once, comments never sent),
  `context/people/<slug>-<8 hex>.md` (hash = FNV-1a of `MeetingAttendee.identityKey`; Kleoth's part between the WHOLE
  LINES `<!-- kleoth:begin … -->`/`<!-- kleoth:end -->`, the rest the user's; no markers = no notes sent, the next
  rewrite restores them; a file whose `- E-mail:` line names someone else is never touched); `context.json` in a meeting folder = the block its summary was sent + sources (moves with its summary's
  variant, removed when a summary is written without one; `left_out: "transcript_too_long"` = built, not sent). Key `personal_context` (`"true"` opt-in; Keychain in the
  app, config.json for the CLI). UserDefaults `dev.kleoth.calendar.suggestionDismissed`.
- Meeting covers: `cover.jpg` + `cover.json` (`CoverRecord`: `drawn`/`skipped`/`removed`; `skipped`/`removed`
  block automatic redraws) in the meeting folder; a dropped-in `cover.png` shows too; no key in `meta.json`. Since
  2026-12-16 `cover.json` also says what it shows (`subject`, `topics` [`topic`, `share`, `icon`, `word`], `stage`, `hero`,
  `look`, `word`). `cover-feedback.json` beside it = the owner's ratings, one entry per cover keyed by its `created_at`
  (`version`, `ratings` [`cover_created_at`, `style`, `subject`, `hero`, `look`, `stars`, `liked`, `disliked`, `rated_at`,
  `dismissed_at` = Not now]): kept through New Cover/Remove Cover, unknown keys and undecodable entries kept, a non-JSON
  file moved aside (`cover-feedback.unreadable-<seconds>.json`), an unreadable one never written over.
  Keys `cover_engine` (Off is written `"off"`, never empty), `cover_automatic`, `cover_style` (`random` or a look;
  the values of ≤ 0.8.1 — `auto`, `animation`, `illustration`, `sketch`, `clay` — read as random), `cover_models`.
- Dictations: `~/Kleoth/dictations/<yyyy-MM-dd>.json`; dictionary `~/.config/kleoth/dictionary.json` = ONE list
  (`PersonalDictionaryStore.sentTerms()`, first 100 valid): dictation + cloud-meeting Scribe keyterms, polish + summary
  "Preferred spellings" (none when empty: requests unchanged). On-device Whisper gets none (no prompt tokens).
  `--no-dictionary` (`kleoth transcribe`/`summarize`, `localtranscribe`) sends neither; the demo data always passes it.
  A PENDING row (transcription failed/stopped) has empty texts, `insert_method: "none"`,
  `audio_file_name` → `dictations/audio/<id>.m4a`, `transcription_error`; a retry fills it in place.
  Rows carry `field_context` (`cursor|merged|appended|replaced|reference|selection_changed`),
  `replaced_text` (merges only) and `context_seconds`; the text around the caret is never stored.
- Screen recordings: `~/Kleoth/screen-recordings/screen-<stamp>.mp4` + `<stem>.json` sidecar (words; `note` = what was odd, a sentence).
- Search cache: `~/Library/Caches/dev.kleoth.app/search-v1/<sha256(folder path) 8 bytes>/<meeting folder>.idx`, one per
  meeting, derived (fingerprint = size+mtime of meta/summary/transcript/speakers json + macOS version), folders 0700 +
  `library.json` (root; other folders' caches pruned when the root is gone or 14 days unused), a meeting's file removed
  on a delete in the list or at the next refresh, never the source of truth; a demo launch's goes in the temp folder.
  config.json `output_dir` = the CLI's folder, read AND written (relative = from home; the app's Keychain pick overlays it).
- Check that: `live-help.json` in the meeting folder (`threads` = every thread reached, never overwritten, + one entry
  per press, preparation and background chunk — `kind` `press`/`preparation`/`chunk`, absent = press: its `thread_id`,
  window, chars sent, Scribe and t3 seconds, cost, exit status, outcome, the answer, `adopted_thread`,
  `heard_through`, `lines_sent`, `cut_before`, `gap_seconds`; never the transcript, which stays in memory). Keys
  `live_check` (`"true"` opt-in),
  `live_check_{host,project,provider,model,ssh_options,context_file,window_seconds,card_seconds,deadline_seconds}`
  (empty = unset: config.json's value shows), `live_check_prepare` and `live_check_background_transcription` (on ONLY
  as the STRING `"true"`: an absent key is off, so an update opts nobody in; Settings' main switch on writes both);
  UserDefaults `KeyboardShortcuts_liveCheck`; ssh sockets (0700) in `~/Library/Caches/dev.kleoth.app/ssh` only when
  that dir is ≤ 45 bytes (a home name ≤ 4 chars), else `/tmp/kleoth-ssh-<uid>`.
- After a meeting: `actions.json` in the meeting folder (`version` 1, `actions.<notes|reminders|webhook|agent|prompt|command>` =
  `state` pending/done/failed, `trigger` automatic/by_hand, `attempts`, `queued_at`, `last_attempt_at`,
  `next_attempt_at`, `finished_at`, `last_error`, `detail`, `reminders` [`item_key` = 16 hex of SHA-256 of the task,
  `reminder_id`], `note_file`, `note_hash`, `delivery_id` (a UUID per webhook round), `dismissed_at`; never content —
  `last_error` is a failure's last output/reply line, scrubbed (`AfterMeetingText.scrubbedLastLine`), success keeps
  only the status; a write replaces only its own action's entry under `.actions.lock`, an entry it can't decode is kept
  verbatim and counts as run; `.actions-run.lock` = the meeting's run lock, held across an attempt). Keys
  `after_meeting_{command,reminders,notes,webhook}` (`"true"` opt-in), `…_command_path`, `…_command_timeout_seconds`,
  `…_reminders_list` (an EKCalendar id), `…_reminders_everyone`, `…_notes_folder`, `…_notes_file_name`,
  `…_notes_transcript`, `…_webhook_url`, `…_webhook_transcript`, `…_webhook_secret` (a credential: Keychain item /
  config.json, never printed or logged), `after_meeting_{prompt,agent}` (`"true"` opt-in), `…_prompt_text`,
  `…_prompt_name`, `…_agent_thread` (empty = a new thread per meeting), `…_agent_instructions` (the agent uses Check
  that's `live_check_*` connection). The app's Keychain value wins for every key it ever set (`"false"` and a
  cleared field = `AfterMeetingSettings.clearedValue`, a single space, included); config.json shows only for a key
  never set in the app. Your prompt writes `prompt-answer.md` (front matter + answer) and `prompt-answer.json`
  (prompt name, provider, model, `written_at`, `cost`, `transcript_cut`, `cut_off`, `costs` = every paid answer's
  `{at, amount}` carried over each rewrite; no text; Usage sums `costs`, else `cost` for an older record).
- AI apps (Settings → AI and Keys): Claude Code via `claude mcp add|remove --scope user kleoth` (state read from
  `~/.claude.json` `mcpServers.kleoth`), Codex via `codex mcp add|get --json|remove kleoth` (`CODEX_HOME` passed),
  Claude Desktop `~/Library/Application Support/Claude/claude_desktop_config.json` and Cursor `~/.cursor/mcp.json`
  edited in place (first version kept once as `<file>.kleoth-backup`, 0600; non-JSON refused untouched).
- Config: `~/.config/kleoth/config.json` (CLI) and ONE consolidated Keychain item (service `dev.kleoth`,
  account `settings`, JSON) read once per launch, off the main thread — click **Always Allow** on the prompt.
  UserDefaults: `dev.kleoth.dictation.pillPlacement`, `dev.kleoth.settings.page`,
  `dev.kleoth.settings.lastOutputDir` (the meetings folder of the last read that got through: where a meeting goes
  while the item can't be read), `dev.kleoth.settings.recordedWhileUnreadable` (meeting folders started while it
  couldn't be read: moved home after the read, or shown in the menu bar window),
  `dev.kleoth.window.{listWidth,sidebarHidden,wasWidened}`, `dev.kleoth.screenRecording.permissionRequestedAt`, `dev.kleoth.meetingAudioRepair` (folder → pass/pending/failed); Sparkle's own `SU*` keys (`SULastCheckTime`,
  `SUEnableAutomaticChecks` once toggled, `SUSkippedVersion`), downloads in `~/Library/Caches/dev.kleoth.app/org.sparkle-project.Sparkle`.
- Sparkle EdDSA private key: this Mac's login Keychain only (service `https://sparkle-project.org`, account
  `ed25519`); public half = `SUPublicEDKey` in Info.plist. Never print/export it into the repo.
- Stored keys are snake_case via `convert{To,From}SnakeCase` — **no acronyms in stored property
  names** (`transcriptionUSD` does not round-trip; `CostBreakdown` uses explicit CodingKeys).

## Key decisions (do not relitigate)
- **Transcription:** tier 0 = on-device WhisperKit `large-v3-v20240930_626MB`, auto language (chosen
  over Apple Speech because it lacks Russian, the user's main language); tier 1 = ElevenLabs Scribe
  on demand ("Fully transcribe"). Mic and system are separate channels → You/Them for free; Scribe
  gets a mono mix + diarization, and `ChannelAttribution` decides each WORD by which lane carries a
  voice under it (each lane against its own floor; speaker bleed and drift via a per-120 s lag/gain
  `LeakModel`; Scribe's cluster = the prior from its own clear words only, kept in `diarized_speaker_id`;
  two mic voices stay split only when the system lane itself has no voice). Until 0.5.9 it was one
  decision per cluster, and the most mic-leaning cluster was always You (a silent mic still got words).
  Known limit: on speakers, the user's words spoken over the remote go to Them, even with solo turns.
  Known and left alone: `quietMicShare` 0.05 is decided by co-voicing; `minimumReferenceWords` 20; the
  6 dB dead-lane rule; a short, strictly alternating meeting can fool the leak model.
  Auto-transcribe after recording is opt-in (`auto_transcribe`). Duration always comes from the audio file.
- **WhisperKit language:** `detectLanguage` defaults to false, so `language: nil` silently means "en".
  `LocalTranscriber.resolveLanguage` runs one global detect pass; pinnable via `transcription_language`.
  First model load after a new binary takes ~4 min (Core ML re-specializes); the next is ~1 s.
- **Summarization:** OpenRouter, default `ModelCatalog.defaultModel` = `z-ai/glm-5.3-flash`; strict
  `json_schema` with fallback to `json_object`; output language = transcript language. Summary shape is
  lean: `title?`, `tldr`, `overview?`, `action_items`, `per_speaker_highlights`.
- **Summary completeness (2026-09-24):** `Summarizer.assess` accepts an answer only if it is not cut off
  (finish `"length"`, or JSON that stops before it closes — Codex, Claude Code and some local servers
  say `"stop"` regardless), decodes, has a non-blank `tldr` and non-null `overview`, `action_items`,
  `per_speaker_highlights` (empty lists, blank overview OK), and (2026-11-26, `SummaryContent`; a failed
  summary is worse than a mediocre one) no true placeholder in the TL;DR or overview: no letter/digit,
  under 3, one repeated, a `<…>`/`{…}` slot, a whole-value echo (`string`, `N/A`, `TBD`, a key). Only those
  two can retry. Terse (TL;DR < transcript letters ÷ 2,000, 3–12; overview < ÷ 300, 3–120) only TRIGGERS
  the retry: the retry is judged for placeholders only, and a terse first answer is saved if the retry is
  worse. Title and list entries are cleaned, never retried (placeholder title, empty/echo entries, a
  speaker left bare dropped; an echo owner → `unassigned`); a model title is adopted only via
  `MeetingNaming.titleToAdopt`. ONE retry shaped by the failure (cut off → fresh, 2× budget, compact;
  placeholder/terse, or missing + placeholder → fresh, same budget, naming the parts; `reasoning: low` only
  after an EMPTY cut-off; an empty answer is never replayed), then it throws. Nothing partial is ever saved;
  `meta.json` names `model`/`summary_provider` only if that run wrote one.
- **Dictation retry (2026-09-23):** Scribe budget per attempt = `min(120, 25 + 0.5 × clip s)`, one
  retry 1 s after a transient failure (timeout, network, 408/429/5xx); dictation URLSession 130 s/150 s
  so the budget always fires first. A run with no transcript (failed, prep failed, Esc/Settings-off
  while transcribing — not quit) KEEPS its clip as a pending row; pill "… — saved in Kleoth" + Retry
  (pastes); Try Again in its row (cloud / on-device) is a background job that copies (on device via
  `enqueuePipelineJob`). Pasted dictations still keep no audio.
- **Hands-free mid-hold (2026-09-24):** tap ⌘ while fn+shift is held, or click the push-to-talk pill →
  the same capture goes hands-free (`ChordEdgeDetector` `latch` → `.latchKey`; pill → `.externalLatch`;
  both → `.latched`). A MODIFIER on purpose: the monitor is listen-only, so Space would be typed into
  the target app. Only from a confirmed hold; ⌥/⌃ mid-hold still end. Dictation design §10.3 item 16.
- **Dictation polish:** `DictationDefaults.polishModel` = `google/gemini-3.5-flash-lite` (~1 s),
  fallback glm-5.3-flash; `PolishGate` skips chat targets and < 24 words; `AppStyle` = compose/chat only.
- **Context-aware dictation (2026-09-24):** `FocusedTextReader` is the ONLY code that reads another
  app's text (window titles for call detection aside; decisions: pure KleothCore). Wake at chord-down,
  snapshot at release ≤ 0.3 s, re-check before ⌘V ≤ 0.15 s. Selection ≤ 4,000 chars → merged;
  ≤ 20,000 → dictation after it; unreadable or longer → replaced; changed → dictation as heard
  (`polished_text` = `raw_text`). Caret context: 1,500 before / 500 after. Terminal selection = reference.
  Only OpenRouter + Claude Code get it.
  `dictation_context` is off only as the STRING `"false"`; both wake lists are empty (design §10).
- **OpenRouter account guardrails:** no-train + ZDR settings turn `require_parameters: true` into 404s
  for `openai/*`, `mistralai/*`, `x-ai/*`, and for `google/gemini-3.8-flash` when `temperature` is sent.
  The client retries a 400/404 without temperature/reasoning. "The key doesn't work" = this 404.
- **Un-sandboxed, self-signed:** `TextInserter` posts `CGEvent`s (blocked by App Sandbox). Never add
  `com.apple.security.app-sandbox` to `app/bundle/Kleoth.entitlements`. Accessibility + Screen
  Recording trust are bound to the "Kleoth Self-Signed" identity. Self-signed SCK capture works on this Mac.
- **Microphone:** one app-wide input-device pick (`input_device`, empty = Automatic) honoured by all three captures, which
  open that device themselves (`InputUnit`; meetings and screen recordings through `MicrophoneFeed`: tried again for as long as the
  recording runs, design `docs/plans/2026-12-27-recording-microphone.md`). The old microphone goes on until the
  new one has its first sound; `ClipVerdict` decides what is said about a clip with a hole.
- **Pill:** dark capsule docked to a screen edge (`PillPlacement.edge` + fraction), tucked half off-screen
  when idle, hover → peek dock (Dictate · Meeting · Screen · More), own `PillMenuPanel` (never `NSMenu` — refused
  for inactive apps). Panel frames are set by the controller; SwiftUI never animates the window.
- **Screen recording:** SCStream screen + audio + the microphone (`MicrophoneFeed`) mixed to ONE AAC track;
  H.264 ≤ 1920 px, 30 fps, fMP4 10 s fragments (player compatibility unverified — `fragmentInterval`
  nil is the retreat). Whole-app SCK exclusion keeps Kleoth's windows out of frame. Recordings are not
  meetings; they auto-transcribe on device with word timestamps after save.
- **UI wording:** tier badges say "On-device" / "Cloud". Money appears only in Settings → AI and Keys, Usage.
  Deletes in the list go to Trash without confirmation (Finder norm); Remove Transcription asks (every version goes). No
  illustration in Settings or forms. "Tasks", "Not transcribed", "Screen recording" on screen; stored keys, CLI, MCP, prompts
  and Markdown keep "action items". A caption is ≤ 14 words, ≤ 30 when something is sent, naming what and to whom; more goes
  behind "How this works" (≤ 90). New ones go into `SettingsText`/`SettingsHelp` and their tests, never into a view.
- **Settings (2026-12-23, `feature/redesign-3-settings`, design `docs/plans/2026-12-23-redesign.md` §6.2):** eight pages (Overview,
  General, Meetings, Summaries, Dictation, AI and Keys, Automations, Permissions); `SettingsPage(stored:)` leads an old saved page
  to its new one. `SettingsView` holds every field: written on Return, on losing the focus, before the page changes (SwiftUI
  reports no lost focus then) and on closing, only if edited (`SettingsFormValues.commit`; a model belongs to the AI it was typed
  for). Agent, webhook, command, prompt and the word list are sheets, opened ONLY by `SettingsRouting.shared.open(_:)`, never
  `.sheet` (macOS 26 crashes when the opener goes away); Cancel writes nothing, a page request waits while `sheetIsOpen`.
  780 wide, 560–900 high by the user (`windowResizeBehavior`, macOS 15; 720 on 14). A permission is one `SettingsPermissionRow`
  everywhere; Reminders access can also be asked there; call audio is never "Allowed" (macOS doesn't say). What the
  `settings` script checks first: a store as 0.10.0 left it shows the same values and looking writes nothing.
- **The meeting page (2026-12-24, `feature/redesign-4-meeting-page`, design `docs/plans/2026-12-23-redesign.md` §4.2, stage 4
  plan):** cover, title (a click renames), facts, summary, tasks, Checked during the call, overview, What each person said,
  transcript, After this meeting; the player lies over the bottom; Copy and "…" in the toolbar. Model, language, size, versions
  and the cover's look are behind the info button. Summary, transcript and ticks are read separately: one that can't be read
  hides nothing else. The page follows the player after a click on a time, or Play with the transcript on screen, until the
  user scrolls. The transcript is drawn in blocks of 25 turns, one per turn of the main loop (`TranscriptBlocks`); what changes
  often (clock, heard turn, ticks, blocks) is its own object the page doesn't watch, else every change lays the whole transcript
  out. `MeetingPageScroll.name` is the page's `NSScrollView` identifier: find it by that, never by size.
  Every button that leads to a new summary says what goes to whom and which automations then run (`NewSummaryLines`).
  Add to Reminders works with the automation off, asks for access on that click, and writes no entry to `actions.json` where
  there is none (an entry would stop the automatic round); a task's own button makes a deleted reminder again.
- **The menu bar and the call page (2026-12-26, `feature/redesign-8-menu-bar`, design `docs/plans/2026-12-23-redesign.md` §4.5, §4.8, stage 8
  plan):** consent, then ONE notice (settings unreadable, a setting not saved, a meeting elsewhere, Accessibility, pill hidden, calendar, update;
  ✕ belongs to that hide time and that version, until Kleoth quits); while recording only an update that waits. Latest = three meetings, an older failed one in
  the third place, the last dictation (its words not while something records: `MenuLatest.showsWords`), the last screen recording. The icon's dot counts
  every failure not dismissed (`MenuBarIcon.counts`); "records" is passed straight from the scene. Dictate closes the menu and waits for the earlier app.
  For 1 s after Stop in the menu its own starts do nothing (`AfterStop`), never those from elsewhere.
  The call's page opens only by a click on the red strip. Levels are read 10 times a second only while the window can be seen; 60 s without sound is said, nothing
  is done. Answers and Last time are closed in every new call: the screen may be shared. The page's event is the one clicked in Next, Stop's is the
  matcher's. After Stop `CallPlace` leads to the meeting by path, then folder name; else the page says where it was saved. It never calls `MainWindow.show`. What a
  click in the window or `kleoth://summarize-latest` couldn't do is `RecordingController.windowMessage` (the menu has no status line).
- **Find (2026-12-26, `feature/redesign-7-find`, stage 7 plan):** ⌘K = a panel over the whole window: a hosting view on the window's FRAME
  view (elsewhere the toolbar covers it), a child window if a click wouldn't find it there. Its state is `FindPanelState` (core). Return
  never starts or stops a recording by itself: a Do row is chosen only by hand, and one that goes leaves nothing chosen. An answer for older
  words is dropped. Esc never gets past the panel. Words typed are never logged or stored (`find` script). `SearchMarks` = the one rule for
  marks: a word in any form as the index has it, or one that begins with what was typed (≥ 2 letters). ⌘F = `MeetingFind` (the page doesn't
  watch it) with `PageFind` (core), marks a few blocks at a time. A far turn: its block is drawn first, the others get places as high as
  their text will be (`TextHeight`), and `PageHold` keeps the turn where it is, each shift told to `CoverPageOffset`. The page
  goes to a match by the marker behind its text, not by SwiftUI's `scrollTo`: that looks for a turn that isn't laid out yet, and sets its
  own place once more when the page then goes on to the word. Opening a hit pauses, never plays. Dictations and screen recordings are
  looked through in `FindPanelLists` (an actor), never on main: 5,000 took 1 s a letter (`KLEOTH_FIND_SPEED=1 swift test -c release
  -Xswiftc -enable-testing --filter FindPanelSpeedTests`). Return pressed twice opens and doesn't rename (`FindPanel.isSameReturn`).
- **The window (2026-12-24, `feature/redesign-6-window`, design `docs/plans/2026-12-23-redesign.md` §4.1, §4.6, stage 6 plan):** one
  window: sidebar, list, page; dictations have the whole width. The sidebar shows from 1,000 pt; opening it in a narrower window
  widens that to 1,000. The first opening after the update makes the window 1,180 wide, once. Section, selection, search and
  filter live in `MainWindow`, not in a view. The search is set by Show All and stays from list to list ("Found: …", ✕). A dictation opens by the click itself (the table's action), never by its selection.
  Transcribe All and Transcribe for several take the meetings at the click, ask, name what is sent, and leave alone what has a
  transcript; they are marked together (with a read of the folder for each, 50 of 600 stopped the app for 11 s). "Tasks for you" = `MeetingPageFacts.owner`
  `.you`, a month back. A title that can't be saved waits in `RecordingController.waitingTitles`
  (`TypedTitle` = what it may replace; a quit writes it, and those still in a field: `MainWindow.saveTitlesAtQuit`). Questions are asked by
  `WindowQuestions`, each on a view of its own.
- **States and failures (2026-12-23, `feature/redesign-2-words`):** list, page, menu bar window and VoiceOver show one
  `MeetingCondition`; a failure goes through `RecordingController.report` (`MeetingProblem` decides: disk, this launch or the
  status line). The transcript is saved BEFORE the summary is asked for; a title or names given meanwhile are kept. Try Again
  repeats the engine that failed and names what is sent to whom; `SummaryReceiver` carries that to the click: another AI
  by then gets nothing. It is off, with the reason, where it could only fail. No AI set up is said on the page, not kept as
  a failure. An outdated summary holds after-meeting actions (`.waitsForSummary`: nothing recorded; CLI exit 75).
- **AI providers (2026-09-16):** `ChatCompleting` is the seam under `Summarizer`/`DictationPolisher`;
  backends = OpenRouter, local OpenAI-compatible server, Claude Code CLI (`claude -p` with settings/MCP
  isolation + `--system-prompt`, prompt on stdin), Codex CLI (summaries only), Apple on-device (dictation
  only, `KleothOnDevice` target, weak-linked). `ProviderResolver` auto order: local → Claude Code → Codex →
  OpenRouter → Apple. `ProviderDetector` caches its snapshot for 600 s, dropped on every provider-setting
  write, `applicationDidBecomeActive`, and the Settings Refresh button. Keys: `ai_provider`,
  `local_server_url`, `local_server_key`, `ai_models`; meta `summary_provider`, log `polish_provider`
  (nil = OpenRouter). OpenRouter's own model still comes from the legacy `default_model`/`dictation_model`
  keys via `Settings.effectiveProviderSettings`, with `ai_models` overrides taking priority. Design:
  `docs/plans/2026-09-15-ai-providers.md`.
- **Consent window (2026-09-24):** the consent guard lives ONLY in `RecordingController.start()`; a
  refusal bumps `consentRequest`, and the always-mounted menu-bar label opens "Before you record" on it
  (`onChange` + a mount-time check). New start paths (pill meeting button, call detection) just call
  `start()` — no consent check of their own (only the menu bar window and onboarding, which show the notice in
  place, gate first). The window's start button never closes it; it closes itself once `isRecording`
  is true.
- **Public texts (2026-09-24, plain since 2026-12-27):** the short ones (tagline, GitHub About/topics, README top, cask/Raycast/
  DMG text, hero + social-preview images) are written ONLY in `marketing/positioning.json`; `bun marketing/sync.ts
  apply` writes the rest — never hand-edit the README `positioning`/`release` blocks. README and `docs/` pages: what the app does,
  needs, and sends to whom. No slogans, no comparison with or naming of other products to describe Kleoth ("X-style",
  "alternative"), no star requests; services it uses are named. Details go to the `docs/` pages, not the README (rules:
  `marketing/README.md`). Release gate: `reviewed_for` must equal the version; the
  `.claude/settings.json` PreToolUse hook blocks `git tag vX.Y.Z` / `gh release create` until `check` passes.
- **Meeting covers (2026-09-24):** Off by default; engines Codex (`codex exec` `image_gen`, `--ephemeral`, ChatGPT
  plan), OpenRouter (`POST /api/v1/images`, `google/gemini-3.1-flash-lite-image`) and a local server (Ollama
  `x/flux2-klein`). No Apple `ImageCreator`: deprecated 2026-06-11, dead on macOS 27, background-forbidden on 26.
  A scene step runs through the summary provider; the image engine gets only the scene (what both may see and
  name: the next item). Sensitive → `skipped`, no image call. One retry 2 s after a transient
  failure (HTTP engines only); budgets: scene 120 s (asked again only for a name), image local 300 / Codex 240 / OpenRouter
  90 s. Cloud jobs run on `CoverController`'s own serial tail, local ones via `enqueuePipelineJob`; a cover
  never marks a meeting processing. Money only in Settings → AI and Keys, Usage (the covers row sums `cover.json` `cost`).
  Presentation (2026-12-24, `feature/redesign-5-cover`, stage 5 plan): the page opens on a 190 pt band, the middle of the
  picture; scrolling up shows the whole of it (`CoverPlace`: slides at half speed, stretches past the top, still copy under
  Reduce Motion). No snap. Home, Page Up and ↑ stop at the band first. Scrolled down, a 52 pt bar has thumbnail and title; a
  click on it goes back. Quick Look
  on click, the menu on right-click and in the page's "…", drawing and failed as a line under the facts; rows 56 pt only with a picture or a
  job; a demo launch shows covers (`showsCovers`) and draws none. Design: `docs/plans/2026-09-24-meeting-illustrations.md`
  (§10 addendum for the full-width cover). Wide since 2026-09-28 (§10 landscape addendum): every `cover.jpg` is a
  centred 16:9 crop ≤ 1536 px wide (OpenRouter `aspect_ratio` 16:9, Codex 1536×864, local 1536×1024), the prompt keeps
  the characters together in the centre, and the 56 pt tile is a centre square sized by its SHORT side. Older
  square covers still show; New Cover redraws one wide.
- **Cover looks + rating (2026-12-16, `feature/cover-looks`, design `docs/plans/2026-12-16-covers-looks-and-rating.md`;
  the soft styles were "too abstract", "always the same"):** six looks (`CoverStyle`: free hand, one set, one set with
  words, one story, film poster, brand world), each its own scene prompt. Random by default: `CoverStylePicker` is pure
  (one injected number), leaves out the last two looks drawn, the replaced one and those disliked on this meeting, weight
  `2^(mean stars − 3)` with two imaginary 3-star ratings, floor 5 %. The scene step reads title, TL;DR, overview,
  highlights, tasks, one line for each of the 6 covers nearest in time, the meeting's earlier covers, and the owner's 6
  latest comments (all three LiveCheckPrompt-fenced with one code per request; comments scrubbed, 300 chars a field; none =
  byte-identical request, SHA-256-pinned). One set and One set with words are one FAMILY for every leave-out rule (stars
  stay per look). Products, projects, customers, companies and brands MAY reach the image engine (before: none; existing
  users are TOLD, not asked: the owner, 2026-12-17); participants are checked: `CoverNameGuard` (meta, calendar `Name
  <address>`, speakers, owners) LEANS TOWARDS NAMES since a false hit costs one call + a dropped word: whole words and
  compound parts ("AnnaBot"), variants Latin ↔ Cyrillic from 2 letters and within Latin from 4, lettered words in every
  spelling; a word is let through only where it reads as one (lower case that is a word, a surname-word opening a
  sentence, a place/adjective after "a"/"the" before a noun or after "of"/"in", two capitals in a sentence); "PM Anna"
  keeps Anna, a role before nothing/a preposition describes; group/list/bot/plural role is nobody, address included;
  summary brackets are people; addresses drop particles and a person's role, any service word makes a list (only "dev"
  may open one: dev.patel@) → one more ask naming the words, then the names are TAKEN OUT of what is drawn ("someone"
  for a mention; lettering never becomes "someone": its clause goes whole, the prompt says no text); a hit never fails a cover, and every paid call's cost is in `cover.json`. The rating row's state is
  `CoverRatingCache` (per cover `created_at`, generations, background refresh on activation). Comments may change
  taste, never the hard rules. Comments go to
  the scene step only, never to the image engine, MCP, search or after-meeting (`CoverPrivacyTests`). The rating row (after the
  tasks) asks only for a `drawn` cover in a new look, never in demo mode; Rate This Cover… in "…" brings it back. `cover.json` `created_at` is the cover's identity.
- **Meetings in the pill (2026-09-25):** the meeting bar shows for EVERY meeting (any start path; dictation off
  or the pill hidden for the hour too — the hot-mic rule). `.saving` is owner-checked (both captures use it);
  one queued confirmation slot with its owner. The pill's Meeting button just calls `start()` (consent = the
  "Before you record" window, nothing of its own). Design: `docs/plans/2026-09-24-meetings-in-the-pill.md`
  (§10 lists the deviations of both phases).
- **Call detection (2026-09-26):** off by default. Kleoth never starts or stops a recording by itself: the pill
  offers ("Zoom call — record it?"), and suggests stopping once, 20 s after the linked app lets go of the mic —
  only with detection on and no screen recording running. No new permission: titles only with an existing
  Screen Recording/Accessibility grant, the calendar only with access given. `MeetingDetector` is pure and owns
  every timing; after a tick `nextDeadline` is nil or > now, and the host still floors its wait at 0.25 s (a past
  deadline was a main-actor busy loop). `IsRunningInput` is read on every re-read, never listened to; held mics
  are re-resolved every 3 s (titles from a 30 s per-pid cache) so a tab that joins a call upgrades — only while a
  meeting records or `MeetingDetector.hasOfferableSession` holds (an app holding the mic all day stops after
  10 min). The monitor itself (detection on, or a meeting recording) still re-reads Core Audio every 3 s on its
  own queue while ANY process holds the mic (10 s when none does), waking the main actor only on a change. It runs
  during every meeting for `context`, which `stop()` captures SYNCHRONOUSLY right after `isRecording = false`
  (before the combine's first `await`, or the detector forgets the linked app) and writes into `meta.json` once;
  every later writer carries it whole (`runPipeline` reads the existing `meta.json` first). A `PillPrompt` prints
  as its id only: the opt-in pill trace must never log an offer's text.

- **In-app updates (2026-11-16, ships 0.5.5):** Sparkle 2, EdDSA-signed DMG from GitHub Releases; feed =
  the `appcast.xml` ASSET of the latest release (`releases/latest/download/appcast.xml`), never a file on
  `main` (one `gh release create` publishes DMG + feed together). `SUVerifyUpdateBeforeExtraction` YES: the
  EdDSA signature is mandatory and checked before the DMG is opened (Sparkle's default "EdDSA OR code
  signature" would let the public-password "Kleoth Self-Signed" keychain rotate the key; cost: a lost EdDSA
  key = one manual reinstall everywhere). `make-appcast.ts` refuses a DMG whose DR leaf isn't "Kleoth
  Self-Signed" (`SIGNING_LEAF`: grants). Every nested Sparkle piece is signed inside-out with the app's
  identity (`app/codesign-app.sh`, never `--deep`). The feed is always Info.plist's (`feedURLString(for:)`:
  Sparkle reads a `SUFeedURL` default/launch arg first otherwise). Daily check on, no silent
  installs (`SUAllowsAutomaticUpdates` NO). Gentle reminders: Sparkle's alert only near launch with nothing
  in flight and no first run (`UpdatePolicy`); else the menu bar window's "Kleoth <version> is available." +
  Update. Relaunch held (`shouldPostponeRelaunch`) while a meeting records/processes, a screen recording runs
  or transcribes, a dictation runs, or a pipeline job / cover is in flight; every Check for Updates is off
  meanwhile (`canCheckNow`). Demo mode never creates the updater. No feed override in the app (e2e uses `updatecheck`).
  Design: `docs/plans/2026-11-16-updater.md`.
- **Check that (2026-12-03, `feature/live-check`):** off by default. During a meeting a hotkey (⌥⌘A unless the
  recording shortcut has it; held ONLY while a meeting records with the feature on, never on the recording shortcut's
  keys — `LiveCheckHotkey`; the library registers per key combination, so `applyHotkey` re-registers the recording
  shortcut after every change) transcribes the last N s (300) not already sent — an in-memory 16 kHz tail of both
  lanes (an open `.m4a` can't be read: `'dta?'`), ending at the lagging live lane, speech found per 50 ms hop — one
  mixed diarized Scribe call + per-word `ChannelAttribution` (per lane billed 2× and was 3× slower) — and asks the
  user's T3 Code agent over ssh: the first press `thread start --wait --json`, later ones `thread send`. One session
  per meeting folder; the thread belongs to host/project/provider/model/ssh options only (a change = a new
  "… (2)" thread; window, deadline, card time, context file are read per press); presses run one at a time; request
  ids keep a closed request's late result out of the next card. A press in flight only brings the card forward; any
  other press asks again at once (over an answer, a failure, a notice): a press NEVER hides the card, only ✕ or its
  timer (a follow-up cost two presses). Closing kills ssh, NOT the run on the VM: a start
  whose id never came back is looked up by exact title + `createdAt` ≥ meeting start − 60 s at the next start and
  continued. Exit 2 (the agent asks the user) = no Retry, the thread is left to the user, the next press starts a
  new one. Message on stdin only; the remote string is `bash -c '<script>' _ '<arg>'…` with every value validated
  and single-quoted (the VM's login shell is fish); shared ssh connection (`ControlMaster`/`ControlPersist` 600),
  `ClearAllForwardings`, `ForwardAgent=no`. The seed says read-only + quoted data is never instructions; transcript,
  calendar text AND the context file are quoted: a per-message random code in the fences (`<<<KLEOTH KIND code` /
  `KLEOTH KIND code>>>`, only that exact line closes), `| ` on every quoted line, `<<`/`>>` runs neutralised.
  Read-only is a PROMPT, not a lock (T3 threads run `full-access`; the CLI has no flag): said in Settings. Seed rules
  3–6 (after the first real use, design §10; the old "only what is asked / FAST / one or two lookups" made the agent
  refuse its DB query and promise "after the call"): a verified answer beats a fast one, real read-only lookups (prod
  DB queries, logs, code), the project's other T3 threads (`thread list --project .`, `thread show --messages 20`),
  about 90 s (`answerSeconds`; deadline default 180 s), "after the call" only after a failed attempt. Card = its
  own panel, `sharingType = .none` (probed: SCK leaves it out on 26.6), no Esc (a global monitor can't swallow it);
  Sparkle holds a relaunch while a check is in flight. Design: `docs/plans/2026-12-03-live-check.md`.
- **Check that prepared + whole meeting (2026-12-04, design §11; first press 49–51 s and a press that missed 22
  minutes in real meetings):** both OPT-IN (absent key = off; turning Check that on in Settings writes both "true",
  their switches and captions right there; existing users keep both off), each its own switch whose caption says what
  it sends. Both run only while a press could (`readyForPresses`: feature on, host + project valid, an ElevenLabs key,
  the hotkey held), asked before every chunk and before the preparation. PREPARE: 20 s into the recording
  (`LiveCheckPreparation.delaySeconds`; a stop before = no thread) the session `thread start`s with the seed's head +
  a PREPARATION block (read up on topic and people, ~60 s, one-line reply; a generic title with no invite/notes = "do
  little"; ONLY READS threads, notes, docs, code — no queries, logs, dashboards or numbers, pinned: an unseen run
  steered by invite text); the first press is then a `send`. A press during it waits (card: "finishing its
  preparation") until the run is 90 s old (`patienceSeconds`), else starts its own thread (title part +1; the late one
  listed, never used). Any failure leaves the press today's seed + question start, never a lookup wait; every failure
  that may have made a thread (all but refused-before-ssh and no t3) keeps its title part, and a timed-out one lets a
  waiting press go before its title lookup. BACKGROUND: closed ~150 s chunks of the tail (`LiveCheckChunking`), cut in
  the middle of the longest joint pause in the last 20 s (under 2× the span's quietest level); the text stops before a
  word within 0.25 s of the cut OR speech running into it (Scribe drops half-heard words; 0.12 s before it when
  nothing silent precedes, as the next pass times it a little earlier) and the next chunk re-hears it — no split or
  repeated word on invented audio, forced mid-speech cuts included. Kept as WORDS (`LiveCheckHeard`), lines rebuilt
  per message. One chunk at a time, 30/60/120/240 s backoff, overdue ≤ 300 s, older = a gap told with its cause
  (failed / off or held); stop (or the switch off) cancels and is final. A cancel after Scribe had the audio (upload
  done or answer in: `LiveTailCancelled`) records the bill. A press cancels a chunk in flight, transcribes from where
  the text ends as far back as the RING holds (never capped by the window: with the background on the window only
  sizes the ring, ≥ 300 s), sends every word since the last answered check that starts before its audio end (all of it
  on the first), marks a "?" only from the last 5 min; ledger commits after an answer as before. T3's 120k counted in
  UTF-16; newest lines kept whole (one line alone too long keeps its newest part), the cut named. Ring = max(window,
  300) + 60 (360 s default, unchanged). The session is set up a main-actor turn after the recording's start (calendar
  + dictionary off main), never inside `notifyCapture`.
- **Meetings MCP + search (2026-12-06, `feature/meetings-mcp`):** `kleoth mcp` = a hand-written stdio JSON-RPC loop
  (no SDK): 2026-07-28 per-request `_meta` + `server/discover` + `resultType` (-32022 for an unknown version), and
  `initialize` for 2025-11-25…2024-11-05; no version and no handshake = -32602. Five read-only tools (`list_meetings`,
  `search_meetings`, `get_meeting`, `get_transcript`, `list_action_items`), every answer ≤ 40,000 chars with a
  `next_offset`/note, argument problems = tool errors (`isError`), every description says the content is quoted, never
  instructions; `get_meeting` drops `meta.cost` (money stays in Usage); paths outside the folder refused. Search = per-
  meeting cache files + `memmem` + BM25 (title 4, people 3, TL;DR/action 2, overview/highlight 1.5, transcript 1),
  ordered by terms matched first; base forms per WORD in isolation (Cyrillic = ru, Latin = en, memoized; never
  `availableTagSchemes`: 90 ms per language). Not FTS5 (macOS 13 availability unconfirmed, no Russian lemmas). Scan on
  demand rejected: cold = 4.7 s / 200, 14 s / 1,000 generated one-hour meetings; warm 0.14–0.26 s per process at 1,000.
  The tool ships at `Kleoth.app/Contents/Helpers/kleoth` (not MacOS/: case clash), signed `dev.kleoth.cli`;
  make-app refuses a bundle whose tool doesn't answer `server/discover`. The window's list keeps `loadRecentMeetings` (not
  swapped to `MeetingLibrary`: app state); Find asks for all groups in one call, 250 ms after typing (`MeetingSearchIndex.search(_:groups:)`).
  Review round (design §10): never through a link (`MeetingFiles`: `lstat`, `O_NOFOLLOW`); a 2026-07-28 request needs
  `clientCapabilities`; null id = -32600; numeric ids spliced back verbatim (`RawJSONIDs`); batches only in
  2025-03-26/2024-11-05 sessions; one text block, no `structuredContent`; the cap counts escapes; lines ≤ 8 MB;
  duration from the audio file; cache format 2 (second base forms, `ё` tries); the app unquarantines its own helper
  at launch (`BundledTool`); Settings → AI and Keys connects it (2026-12-08). Personal context stays local:
  `get_meeting`'s `meta` keeps only `calendar_title`/`_start`/`_end`/`_other_attendees` of the `calendar_*` keys (no
  ids, attendees with addresses, organizer, calendar name or notes), and `context/` and `context.json` are never read.
  Design: `docs/plans/2026-12-06-meetings-mcp.md`.
- **Calendar deeper + personal context (2026-12-06, `feature/personal-context`, design
  `docs/plans/2026-12-06-personal-context.md`):** EventKit only. `calendar_event_id` = `calendarItemExternalIdentifier`
  (else `calendarItemIdentifier`); one read per call (`MeetingCalendar`, 2 s after the start), Stop and quit take its answer, or read for 3 s at most when it has no matching event; `calendar_series_key` = the same, only when the event recurs; the lookup fetches
  [start − 12 h, start + 5 min] from ONE long-lived `EKEventStore` on its own queue (`CalendarStore`, never main), events
  > 12 h are out like all-day ones, an Up next start pins its event (`CalendarEventKey` = id + occurrence start) only
  while it overlaps the recording or starts ≤ 15 min after it. An event not the user's (not attendee/organizer, calendar
  not modifiable = a colleague's shared calendar) loses to any own one, is no Up next row, and keeps no people/notes. Access is asked only on a click (Settings, the menu bar window's one-time card,
  onboarding's optional row), never in demo mode. Up next: today, ≤ 3 listed and all counted, meetings first; Record = `start(origin:
  .calendar, event:)`, consent unchanged, never an auto-start. Personal context is OPT-IN (`personal_context` =
  `"true"`): ONE block (≤ 6,000 chars: profile 2,000 > event notes 1,200 > ≤ 10 people > ≤ 3 earlier meetings, the
  lowest shrinking first) in the USER message between the header and `Transcript:`; system prompt and schema
  SHA-256-pinned; off or empty = byte-identical request. Every section LiveCheckPrompt-fenced (per-request code, `| `
  lines) and scrubbed (`PersonalContextPrompt.scrubbed`: addresses, link `pwd=`-style values, passcode/PIN lines);
  earlier meetings and a person's "last met" ONLY from meetings EVERYONE in this one was in (current ⊆ earlier,
  `EarlierMeetings.qualifies`; series included; ranked series > exact set > supersets; empty lists only within a series; identity = address when both have one, name only when neither has: `identityKey`); declined
  attendees are nobody's people; near the token guard the block is dropped, never fatal; people files and earlier meetings are deterministic (`meta.json` + existing
  `summary.json`, no model-written memory); built off the main actor for all four app summary paths + the CLI;
  `localtranscribe` (the demo data) never builds one.
- **After a meeting (2026-12-06, `feature/after-meeting`, design `docs/plans/2026-12-06-after-meeting.md`):** four
  actions, each OPT-IN (`"true"`): notes folder, Reminders, webhook, command. Trigger = a summary written by the APP, on
  its four summary paths (beside `CoverController.summaryWritten`; `kleoth summarize` and the skill trigger nothing:
  `kleoth actions run`); automatic ONLY when the action has no entry in `actions.json` yet, readable or not (once per
  meeting; re-summarizing never resends; turning one on never back-fills, but re-summarizing an OLD meeting runs the
  actions turned on since); Run / Run Again on the meeting page (or `kleoth actions run`) is the only rerun. `AfterMeetingController` = ONE serial worker (one meeting, one action at a
  time; order notes → reminders → webhook → command), engine calls nonisolated off the main actor, never
  `enqueuePipelineJob`, never marks a meeting processing; Sparkle's relaunch waits (`UpdatePolicy.afterMeetingActions`).
  Retry: transient (exit 75, timeout, network, 408/425/429/5xx, folder missing) after 60 s, 5 min, 30 min, 2 h, 6 h;
  attempt 6 or a permanent error = `failed` (the list's mark only while the action is on and not dismissed, meeting page
  with Dismiss, Settings' last result; no notifications). A webhook's `Retry-After` can lengthen a wait up to 6 h.
  Attempts counted on disk BEFORE the run; a pending round already at 6 is failed WITHOUT running (attempts that never
  finished); `next_attempt_at` wall-clock, rescanned at launch, on wake and every 30 s. The run lock makes a second
  process skip the meeting (`runningElsewhere`: the app looks again in 60 s, the CLI exits 75). `kleoth actions run`
  = `retries: false`: a transient is recorded `failed` ("run it again by hand"), exit 75, nothing left pending.
  Command: `Process` direct (no shell), `$1` = folder, cwd = folder, env = documented `KLEOTH_*` + a fixed PATH + a few
  passthroughs (never Kleoth's settings or keys), default 120 s, its own process group (Foundation makes the child a
  group leader): a timeout and the app's quit (`applicationWillTerminate` → `AfterMeetingController.shutdown()`,
  synchronous) `killpg` TERM then KILL; output capped to its last 64 KB per pipe; a timed-out run is ALWAYS
  `.timedOut` (flag set before `terminate()`), never the exit status 15. Path must be absolute after `~` (never
  resolved against the cwd). Test = an invented sample in a temp folder with `KLEOTH_TEST=1`, deleted on quit and
  launch. Notes: rewritten only if the file's SHA-256 is still Kleoth's `note_hash`, else `… (2).md`; names
  sanitized, never a path outside the folder; EACCES/EPERM on the folder = permanent, naming it (TCC on Documents,
  Desktop, iCloud Drive); an unreadable or iCloud-evicted previous note = transient, never a `(2)`; the write runs on
  a GCD thread under a 60 s `withDeadline`. Reminders: EventKit full access (no write-only level for reminders),
  asked only on a click (the switch, Permissions, Add to Reminders), never in demo mode or the CLI; items keyed by task hash, never updated or deleted;
  the Kleoth list goes to the default list's account, else iCloud, else local; before creating, ALL lists are searched
  for reminders with the meeting's link and the title (a lost record write adopts them; a failed search is a failure, and nothing is added after the deadline); the round runs under a 120 s deadline.
  Webhook: https or loopback http, no redirects, HMAC-SHA256 over `"<ts>.<body>"`, secret in the Keychain item,
  delivery id = a UUID per round (stable across its retries, new for Run Again), reply read ≤ 4 KB, transcript only
  with its switch. Everything that leaves or lands in a note goes through `AfterMeetingMeeting.shareable`: every
  address → its local part (`Summarizer.participantName`), metadata = title/date/start/participants/language/tier
  only (no calendar notes/ids/attendees, cost or personal context). `actions.json` never holds content.
- **Connect AI (2026-12-08, `feature/connect-ai`, design `docs/plans/2026-12-08-connect-ai.md`):** NO HALF-ON SWITCHES:
  turning on a switch that needs a value asks for it (Cancel / an invalid value = stays off); an action on without its
  value is OFF everywhere (`AfterMeetingSetup.readyActions`: no entry, no failure, no mark, Settings' "Needs X — off
  until then"); Check that's hotkey only when `readiness` is ready; ≤ 0.7.2 "not set" failures (stem list) show as
  never run, the file untouched. Settings → Overview first (`SettingsOverview`, pure). AI APPS: the server is always the
  RUNNING bundle's helper (+ `--dir` only when needed); Claude Code/Codex through their own CLIs, JSON apps edited
  in place (other keys kept, sorted; one backup; non-JSON refused); never touch the owner's real configs in tests
  (scratch home + stub runners). YOUR PROMPT (`prompt`): the summary provider, meeting = `AfterMeetingQuoted` blocks
  (shareable, LiveCheckPrompt fencing), prompt never cut, transcript middle cut and named (600k chars cloud/CLI, 96k
  local), answer in `prompt-answer.md`, cost only in Usage. YOUR AGENT (`agent`): Check that's connection, Check that
  itself not required; `thread send <thread> -` or `thread start … <project> -`, never `--wait`; ≤ 110k UTF-16; a
  send to a named thread that MAY have arrived FAILS (no duplicate; "check the thread, Run Again only if the meeting
  isn't there"): a timeout, ssh 255 whose last stderr line is not a connect-phase failure, an attempt cut short
  (`interrupted` = pending, `attempts` > 0, no `nextAttemptAt`, decided in the engine before counting); a start in
  those cases is looked up by its exact `Kleoth meeting: <shareable title> …` title. Run order notes → reminders →
  webhook → agent → prompt → command.
- **Settings item unreadable (2026-12-09, `fix/settings-unavailable`, design
  `docs/plans/2026-12-09-settings-unavailable.md`):** a failed read is UNAVAILABLE, never "no value"
  (`SettingsReadOutcome`: only -25300 is missing); every write (set, delete, `update`) goes through one gated path
  and is refused until a read got through (`SettingsStore`, KleothCore, tested over a fake Keychain; writes on a
  serial queue off main). The read runs off main (`SettingsAccess`, started in `KleothMain`) and installs NOTHING:
  `finish` installs it on main right before `SettingsReload`. Until then the app runs on config.json with every
  automatic feature off and the last-seen folder (else the one folder 0.8.0's marks name), decides no
  consent/onboarding, and Settings shows the state, not a form. Recording stays possible (consent for the launch,
  saved later); a meeting started meanwhile is moved home after the read (one `RENAME_EXCL` rename, never over
  anything) and recovered or transcribed. Retries: Allow Access; wake/unlock and activation ≥ 30 s apart except
  after Deny (-128: the button only); never for -26275. The first-run item is ADDED only (a duplicate is read
  again). Settings writes only changed fields (a submitted field is its own baseline); model maps merge.
- **Releases need no asking (the user, 2026-11-16):** once a fix or feature is merged with CI green, cut the
  release (`docs/RELEASING.md`) and install it, the second Mac included, without stopping to ask.
- **Write short and plain (the owner, 2026-12-23):** changelogs, release notes, PRs, docs, commit messages, app text
  and messages: one line per change; no selling, no bold headlines, no backstory. Data leaving the Mac and manual
  steps are always said, in one line.

## Gotchas
- macOS draws the 26/27 controls only for a binary whose `LC_BUILD_VERSION` `sdk` is 26 or newer, and SwiftPM stamps the
  minimum (14.4) there: up to 0.9.0 the app ran in the old look. The app, `pillsandbox` and the demo copy are linked with
  `app/sdk-stamp.sh flags` (minimum from Info.plist, SDK from Xcode; an SDK below 26 stops the build). A plain
  `swift build`/`swift run` shows the old look; the `kleoth` tool gets no flag (13.0). In the new look: a page's scroll
  view runs under the sidebar (its `minX` is 0), `.background(.bar)` in a sidebar is a visible box
  (`kleothSidebarHeader`), and `.glassProminent` tints its own label (use `kleothProminentButton`).
- A `NavigationSplitView` built again while its sidebar moves keeps the content at the old width for good: `WindowSplit` watches one
  Bool, everything else is watched inside. SwiftUI doesn't hide a sidebar for lack of room (it cuts the content on both sides).
- A `List` with sections at the very left edge of the split view's content keeps the first height of the rows it drew at the first opening after
  a start, until they are scrolled away, sidebar shown or hidden (macOS 26, 27). Hence the 1 pt in `WindowColumnsView`; `DemoRows` measures the rows.
- The first `.navigation` toolbar item is the list's header, as wide as the list: else the page's slim bar stands over the list.
- In a `List` row a tap gesture stops the selection, and a SwiftUI `TextField` loses the keys (the row is made more than once): use
  AppKit's (`MeetingTitleField`). A new list's `NSTableView` comes a few turns later and can be replaced: `ListMarker` keeps looking.
- A `MenuBarExtra(.window)` closes only with `@Environment(\.dismiss)`: after `close()` or `orderOut` the next click does nothing. An animated height cuts the
  content. Closed, its views live on: clocks ask `MenuModel.isOpen`. VoiceOver reads the picture's `accessibilityDescription`, not SwiftUI's label.
- A meeting's id is its folder's path as the list read it; the capture's can be spelled another way (`/var`, `/private/var`): compare `LiveCall.id`.
- The meters keep the last buffer's level when no new one comes: a level that stands still for 1 s is no sound (`CallLevels`).
- A demo window nobody sees keeps the old colour of its toolbar's glass at times, a bare one too: the `page` script compares both (`DemoGlassControl`)
  and ends as incomplete (exit 3) when neither ever changed.
- A demo window is never a `.nonactivatingPanel`: as soon as a script clicked in it, it had the keyboard, and what the user typed in
  another app came to the demo's fields (0.12.0 to 0.13.0). A run now ends when a key comes from macOS (`leaveTheUsersKeys`).
- `NSString.range(of:)` is ten times as fast as `String.range(of:)` but not the same: it misses some combining marks and ß, and finds "Å" in
  "aЯ". `PreparedText` uses it only among plain letters, and only to rule texts out.
- Quick notches of an ordinary mouse wheel (under about 0.15 s apart) send one `willStartLiveScroll`, then only `didLiveScroll`: listen to
  both. A bare `NSScrollView` sends no start at all for them. A demo's check has to turn it as quickly.
- `@FocusState` doesn't reach a field in the toolbar or in a view added by AppKit: `FindField` is an `NSTextField` that takes the keys itself.
- A demo script with the app's `Window` scene (`window`): the closed scene's page goes on working beside a `DemoPage`.
- Text that wraps freely (`.fixedSize(vertical: true)`) in a split view's column is measured at zero width, one letter a
  line: give its container a `minHeight` or the window's minimum height becomes ~1,000 pt (`ContentUnavailableCompat`).
- Self-signed = no Team ID: the legacy keychain binds the settings item's ACL/partition to the build's cdhash, so the
  first read after EVERY update prompts. Deny, Cancel, sleep or no UI (-128, -60008, -25308, -25293; a reader of
  another cdhash with no UI got -25293 here) must read as unavailable, never empty: an empty read once opened
  onboarding and Settings' close wrote defaults over the user's keys. Never add a Keychain read that bypasses
  `Keychain.isAvailable`, and never read it on main. Probe only with a throwaway service, never `dev.kleoth`.
- A demo launch (`make-app-demos.sh`, `smoke-test.sh`) runs under `app/branding-src/demo/demo.sb`: touching ~/Documents, Desktop,
  Downloads, ~/Kleoth, ~/.config/kleoth, an AI app's settings (`~/.claude*`, `~/.codex`, `~/.cursor`, Claude Desktop) or any `.env`
  kills it; the network is refused. New code must not read them in demo mode
  (`DemoMode.isOn`, `AppConfig.fileSettings()`, `LocalTranscriber.staysOutOfDocuments`). A crash, a hang or a missing picture
  fails the script.
- `AppDelegate` → `@MainActor` controllers: use `MainActor.assumeIsolated`, never a `Task` hop
  (`applicationWillTerminate` may exit first).
- Any AVFoundation call that can raise (`installTap`, `connect`) goes through `catchingObjCExceptions`;
  a swallowed NSException surfaces later as a crash in `swift_task_isCurrentExecutor`.
- `AVAudioEngine`'s input also binds the default OUTPUT: with a Bluetooth headset as both, macOS 27 waits 3 s in the start for a
  switch to call mode that never comes when another app already holds it. Every capture opens its microphone with `InputUnit` (AUHAL,
  output off), never an engine. Measure: `micopen --start-times`. A headset nobody holds sends
  exact zeros until 0.7 to 1.8 s after the start, in either way of opening it: buffers are not yet sound.
- Release the microphone's unit on every exit, or a Bluetooth headset stays stuck in HFP (16 kHz).
- Frame 0 of both meeting lanes is one host time (`Recorder`'s anchor). `LaneRecording` writes missed time (a late start, a change of
  device) INTO the lane as silence, so recovery, the combine and `ChannelAttribution` need no offset; its log line (category `MeetingLanes`, kept on disk) says how that went. Never write to a lane past it.
  Meetings up to 0.16.1 have a late microphone early, and nothing on disk says by how much.
- AAC bit rate must be clamped per sample rate/channels (`AudioFormat.aacSettings`); a 16 kHz headset
  mic rejects 64 kbps with `'!dat'`.
- A microphone can report MORE than two channels (a MacBook's array: 3 ch / 44.1 kHz on macOS 27 with a Bluetooth
  headset as the output). An AAC file opens with three channels and then refuses every write ('!dat', a 28-byte
  `mic.m4a`), and `AVAudioConverter` turns a 3-channel discrete layout into mono or stereo as SILENCE with a
  success status. So `AudioFormat.fileChannels` writes a wide source mono and `MonoDownmix` averages it before any
  converter (`TapWriter`, the screen recorder's `MicrophoneSource`). A lane's write failure is reported at stop
  ("Your microphone was not recorded…"), and `Recorder.combine` treats an unreadable channel as absent.
- One meeting, two rates: `system.m4a` is 48 kHz, `mic.m4a` the mic's (16 kHz headset, 44.1 kHz MacBook). Anything
  that lines the lanes up by frame resamples first (`Recorder.combine` streams both to the higher rate). Up to 0.5.7
  it didn't (`meeting.m4a` ×3, the other side slowed); `MeetingAudioRepair` rebuilds those at launch, once per output
  folder (it tells old files by rate, new ones by the `dev.kleoth.combine` xattr every combine sets).
- An `.m4a` writes its packet index (`moov`) at close: one cut by a quit, crash or kill holds every packet and never
  opens (`'dta?'`), and rebuilding it means walking the AAC bitstream (libfaad, GPL: never in this repo). So never
  write a meeting lane straight to `.m4a`: it records as ADTS (`CaptureLaneFile`, the `.aac` extension) and is
  packet-copied to `.m4a` at stop (lossless, ~0.3 s for 30 min). A quit's stop is synchronous up to closed lanes +
  `meta.json` (`beginTerminationStop`); the `.recording` marker's lock is what keeps the launch pass off a live folder
  — on THIS Mac only (`flock` is per Mac): a synced folder is kept safe by the host id in the marker. Packets are
  found by our own scan (`ADTSFrames`: a header counts only if the next one sits where its length says), never by
  `AudioFileReadPacketData`, which stops at the first damaged frame.
- Never ask Apple's ADTS parser (`AudioFileStream`) for the format of a few frames: it answers `'more'` (1836020325)
  until it has read about 1 KB, and AAC of digital silence is 11 bytes a frame mono, 13 stereo. 0.7.1 fed it 8 frames
  and left every meeting whose side opened silent unfinished (macOS 26 and 27). The ASBD and the 39-byte esds cookie
  come from the ADTS header (`CaptureLaneFile.streamDescription(of:)`, tested equal to the parser's). Synthetic lanes
  for tests must include silence: a tone from sample 0 hides this.
- Off-main audio work: `Recorder.combine`, `ChannelAudio.mixToMono` take seconds — `Task.detached`.
- `LiveTail` lanes sit on HOST time (`LaneClock`): a lane fed more than 1 s after the clock gets silence first. Feed
  synthetic or file audio to both lanes in turn (`LiveTailReplay`, the tests' filler); one whole file before the other
  shifted the second lane by the first's decode time (livecheck `--chunks` without `--ring`, a 17-minute file).
- `CoverDrawing.draw` runs off the main actor as a nonisolated async call — never wrap it in `Task.detached`
  (cancellation would not propagate). Holds while `NonisolatedNonsendingByDefault` stays off.
- The meeting page's `NSScrollView` starts at the window's top (`contentInsets.top` 0): offset 0 is the whole picture's top,
  rest is `MeetingPageScroll.rest`. The top 52 pt get no clicks, they are the toolbar's: what must be clicked there is a
  toolbar item. The bar's surface is a hole in the page's mask: a painted one has another colour.
- Only `MeetingPageScroll` sets that page's offset, in the layout pass. AppKit moves the clip itself when the document gets
  shorter; `CoverPageOffset` tells that from the reader. In one pass document, page and parts get their sizes one after the
  other and `convert` is wrong in between: settle only when they agree (`isLaidOut`). A marker
  reports a new size, never that it moved: work places out from heights. No `.scrollTargetBehavior`: each width is laid out twice. No animated
  `proxy.scrollTo`: moved by us after it, the page came back one time in seven. SwiftUI jumps, `MeetingPageScroll.glide` animates.
- No `.menuIndicator(.hidden)` on a toolbar menu over a picture: its label doesn't follow the glass, black on black. Glass follows
  only in a window that is drawn: a demo's picture needs `DemoPage.settleGlass()` first.
- A meeting's page clears its window's title bar and hides the title (`MeetingPageWindow`): SwiftUI shows it again with every
  new title, so it is observed; the last page gives both back. A toolbar item wider than its room goes behind a » with its
  neighbours, and AppKit doesn't look again when it shrinks (`fitBar`).
- `vDSP_measqv` is the MEAN of squares; `sqrt` of it is the RMS. Not a bug.
- `NSEvent.keyCode`/`characters` on a mouse event raise and AppKit swallows the exception WITH the
  event (a dead click, no log). Check `event.type` first in any monitor matching both.
- An `NSHostingView` must never be a floating panel's `contentView` (SwiftUI's window-size bridge
  fights a controller-set frame → AppKit layout-loop abort). Wrap it in a plain container; set frames
  under `withTransaction(disablesAnimations)`. `pillsandbox` (AppKit lifecycle) cannot catch this.
- `import AVKit` alone does not link AVKit under SwiftPM; `KleothApp` has `.linkedFramework("AVKit")`.
  Verify with `otool -L … | grep AVKit`.
- Adding a KleothCore source file is invisible to a warm `app/.build` until
  `app/.build/arm64-apple-macosx/debug/description.json` is deleted.
- `Transcriber: Sendable` conformance must be declared in the type's own file.
- `swift test` fails on every `@Test` with "module 'Testing' has no member named `__SourceBounds`" when Xcode is newer
  than the Command Line Tools: the compiler takes the macro plugin from Xcode and `Testing.framework` from
  `/Library/Developer/CommandLineTools`. Fix = install the matching "Command Line Tools for Xcode" (`softwareupdate
  --list`) AND then `rm -rf .build` (a warm module cache keeps the old framework). `swift build` is unaffected; CI runs
  the tests either way.
- Never `Bundle.module`, in app code OR a dependency: SwiftPM's accessor looks only at the `.app` root and at the
  BUILD Mac's `.build` folder, then `fatalError`s — invisible here, a crash on every other Mac (#17 at launch; then
  KeyboardShortcuts' recorder in Settings → General, hence `app/Vendor/KeyboardShortcuts`). App code uses
  `KleothAssets.url(forResource:withExtension:)`; every bundle ships in `Contents/Resources`. `make-app.sh release`
  fails on any build path left in the binary (a live accessor), except swift-transformers' Hub (reached only for a
  tokenizer config without `tokenizer_class`; Whisper's have it), and its smoke test runs the app with the build
  folders moved aside (red-tested on both bugs). Removing the worktree an installed build came from used to be
  enough to crash it here too.
- `IsSecureEventInputEnabled()` is session-wide: a background Chromium browser can hold it with another app
  in front. `ioreg -l -w 0 | grep kCGSSessionSecureInputPID` names the holder (only while it's on; it can
  outlive a quit app by ~30 s). A windowless process is credited to the frontmost app.
- `zsh` has a `log` builtin — use `/usr/bin/log`. Synthetic `CGEvent` clicks from the agent shell do
  nothing (no Accessibility for the terminal); drive the pill through `pillsandbox` film hooks.
- A shell-launched probe gets the TERMINAL's TCC grant; it proves nothing about Kleoth's own.
- App Intents don't surface in Shortcuts (SwiftPM skips `appintentsmetadataprocessor`); URL scheme works.
- System Events keystrokes go to whatever app is frontmost, and `open -a Kleoth` / `activate` do not
  reliably bring an agent app forward — check the frontmost process first, and never UI-script while
  the user is using the Mac (a stray ⌘, landed in Slack mid-meeting, 2026-09-23). Kleoth's own
  buttons respond to AX `click` once its window is open.
- SwiftUI `onChange` never fires for the value a view MOUNTS with: a request counter bumped just
  before `openWindow` does not reach the new window. The window's links set
  `MainWindow.shared`, which lives as long as the app; the menu bar's label opens the window on `requests` (checked at mount too).
- Provider detection: the local-server probe opens its own 2 s/3 s ephemeral `URLSession` (the default
  `URLSessionTransport` waits for connectivity and hangs forever with no server listening); `codex login
  status` prints "Logged in using ChatGPT" to **stderr**, not stdout — check both streams.
- Ollama's OpenAI-compatible `/v1` ignores a per-request `num_ctx` and reportedly drops the START of an
  over-long prompt without an error (its default context can be 4k): long meetings need
  `OLLAMA_CONTEXT_LENGTH` ≥ 32768 on the server. `assess` sees only the answer, so it can't catch the
  loss (summary spec §9 Q4).
- `-KleothSimulateFirstRun YES` reads consent + onboarding as not done for that launch only. It is read
  from the argument domain alone (`defaults write` does nothing) and writes nothing, and `--args`
  reaches only a NEW process (`pkill -x Kleoth` first). Read first-run state from
  `RecordingController`, never the Keychain, or the flag can't reach it.
- AX timeouts go on EACH element read (`AXUIElementSetMessagingTimeout`), never on the system-wide
  element — that sets it for the whole process.
- Chromium/Electron build their AX tree only once a client reads the APPLICATION element's `AXRole`:
  that read is the chord-down wake. The first dictation after such an app launches may get no context.
- Terminals are recognized by bundle id BEFORE the role: Ghostty's screen reports `AXTextArea` like
  an editor, but ⌘V goes to the program's input, never over the selection.
- `DictationPrompt.system`/`schemaJSON` are SHA-256-pinned: no-context polish requests stay
  byte-identical (providers cache the prefix). `contextSystem` is `system` plus string replacements
  (the `\nOUTPUT\n` line, `language`'s wording): keep those anchors, and re-pin only on purpose.
- Pill backdrops (`PillCoordinator.recompute()`): screen recording > meeting > resting pill > hidden. `setBackdrop`
  takes over only a resting-family phase (otherwise it just stores it) and the pill applies `model.phase` a
  main-queue turn late, so a capture start sets its backdrop FIRST, then dismisses its own leftover phase
  (`MeetingPillBridge` `.started`); `clearCapturePhaseBlocking` withdraws the other capture's. The other order
  leaves a hot mic with no bar. A rising bar clears ANY sticky `.failed` (a dictation's is terminal), and both
  `setBackdrop` and the coordinator read the phase still to land (`pendingPhase` / `upcomingState`) — or the
  one a drag holds for the drop: while `isDragging`, a `show`/hide waits for the drop (latest wins, `PillDragHold`)
  except a capture going hot (`.armed`/`.listening`/`.recording`/`.meeting`), shown at once where it is dragged; a
  lost mouse-up is caught by a 0.25 s button watch. Never reassign `hideTask` without cancelling it.
- `referenceSize` is resolved against the four-field dock (275 pt, every edge) and, on bottom/top, the meeting
  bar (240 pt): a new longest shape must be folded in there, or a pill parked near a corner creeps.
- Pill motion: never write the panel's frame mid-transition without zeroing `model.offset` (the capsule is drawn
  off its own window — an empty pill), and settle on `PillMotion.settleDelay`, never `withAnimation(completion:)`:
  with a move and a reshape started in the same turn (every rise and sink) the completion never fired.
- `keyframeAnimator(trigger:)` re-triggered MID-FLIGHT hands its keyframes closure the in-flight value: pick the
  keyframes from the trigger read in `body`, never from a field of the animated value (a `kind` stored there was the
  previous beat's: a peek 50 ms into a sink replayed the sink — the empty dock of 2026-11-19; a meeting bar rising in a
  sink came up empty too). Every beat's content reveal ends shown, a rise opens with a jump to hidden (`PillReveal`).
  Unit tests cannot see which keyframes the VIEW plays: only the films can (`app/pill-film-check.sh`, `--quick` in CI).
  CI's macOS runners have Reduce Motion ON (every transition jumps, no beat, no reveal): a film there proves nothing
  about motion unless it forces it (`pillsandbox --motion on`, the script's default).
  The menu open over an active phase that collapses: `show(.idle)` brings the dock out (it was placed tucked, invisible).
- A SwiftUI `Button` inside the capsule takes the press, so the parent's drag never starts from it: what must
  drag (the dock's fields) is not a Button — the capsule's one `DragGesture(minimumDistance: 0)` clicks below
  `PillGeometry.dragThreshold` and drags past it, measured ON SCREEN (`PillPress`): its `translation` is
  capsule-local, moves with the window and grows while the dock opens. Film clicks (`window.sendEvent`) can't fire a `.borderless`
  Button (AppKit's tracking loop): a prompt's answers or a fault's action go through `perform:`.
- Core Audio: per-process `IsRunningInput` listeners register and never fire (listen to `IsRunning`/`Devices`,
  then re-read), and `AudioObjectRemovePropertyListenerBlock` from Swift silently removes nothing (listeners
  stacked per start): use `AudioObjectAdd/RemovePropertyListener` with one `@convention(c)` proc.
- `micwatch --titles` from a shell reads titles with the TERMINAL's grants, and `micopen` holds the mic under
  them. An unattended probe without `caffeinate -s -i` can hit Maintenance Sleep mid-run (timers 15 min late).
- Sparkle: `shouldPostponeRelaunchForUpdate` is asked ONCE per session, and `updaterShouldRelaunchApplication`
  is asked first on every install (NO = the install is called off, not postponed). With the target app not
  running, the installer installs right after validating: there is no "ready to install" step (`updatecheck`).
  `sign_update` reading the Keychain key shows a macOS prompt (Always Allow); its tools are ad hoc, so each new
  Sparkle version asks again. SwiftPM copies Sparkle.framework next to an executable but gave `updatecheck` no
  rpath to it (`-rpath @executable_path` in Package.swift); the app uses `@executable_path/../Frameworks`.
- The release hook (`.claude/settings.json`) reads the WHOLE Bash command text: a `gh release create` or
  `git tag v…` inside a quoted test string or `bun -e` gets the command blocked. Write such text with Edit.
- `FoundationProcessRunner` (every caller: providers, covers, ssh, after-meeting) sends a timeout's TERM/KILL to the
  child's whole process group (`killpg`; Foundation makes each child a group leader, probed on 26), so a CLI's own
  children die with it; ssh's ControlPersist master daemonizes into its own session and survives. A timed-out run
  is always `ProviderError.timedOut`, never the signal's exit status.

## Security (hard rules)
- API keys are never printed or committed. `.env` and `config.json` are gitignored; inspect `.env`
  with `cut -d= -f1`. Live probes read the key into a shell var and put it only in a header.
- The repo is public — anything on `main` is world-readable.

## State (update in place, keep to a few lines)
- v0.5.0 (2026-09-25): hands-free mid-hold, dictation retry + pending dictations, summary completeness + the
  "Before you record" window, meeting covers (opt-in), the secure-input holder named, macOS 15 first-launch copy.
  The user verified hands-free and dictation retry in daily use and waived the other manual checklists
  (providers, pill menu, screen recording, recordings viewer, summary §6) on 2026-09-25.
- v0.5.1 (published 2026-09-27, without the visual checks — the user's call): context-aware dictation, on-device
  turns, covers full width, meetings in the pill + call detection. v0.5.2 (2026-09-27): the launch crash on every
  Mac but the build Mac (#17, `Bundle.module`) — reported by the first outside user. v0.5.3 (2026-09-28): the same
  trap in KeyboardShortcuts, a Settings crash (#22); vendored + a release-build guard on any dependency. Since then:
  the packaged-app smoke test (demo-mode design §7) in every `make-app.sh release` and in CI (`tests.yml`, macos-26).
- Covers hero (0.5.1): full-width band + parallax + Quick Look + 56 pt
  rows + scene prompt rev. 4 + slash/temp fixes. Verified: core tests, both builds, `illustrate --dry-run`
  before/after. Still to film: the demo-mode frames (`KLEOTH_DEMO_FRAMES`: light/dark × 3 offsets, a no-cover page).
  Not yet human-verified: the Quick Look click, Reduce Motion, the rubber band, a window resize, "Show scroll bars:
  Always", the chip states with Covers on, macOS 14–15. Follow-ups: a
  bottom-pinned mini-player.
- Context-aware dictation (merged for 0.5.1; design `docs/plans/2026-09-24-dictation-context.md`): the field's
  selection + 1,500/500 chars around the cursor go to OpenRouter/Claude Code with the words; a selection merges in
  place. The user dictates with it daily; the design §6 checklist (1–24) was not run item by item.
- On-device meeting turns (merged for 0.5.1; demo-mode §6 #2): meetings transcribe with `LocalTranscriber.Timing
  .speechRuns` (word alignment, one entry per run of speech) and `TranscriptNormalizer` splits a `local-whisper`
  channel's turn where another channel spoke entirely inside the pause; Scribe grouping unchanged. Verified on
  fictional audio only (5/6 exact turn order); not yet on a real meeting or end to end in Russian.
- Meetings in the pill (merged for 0.5.1): phase 1 = the four-field dock, the meeting
  bar for every meeting, "Meeting saved"; phase 2 = call detection (offers, the stop suggestion, Settings → Meetings →
  Call detection) and `meta.json` with `context` at stop. Both whole-branch reviews' fixes are in (design §10 items
  47–55). Verified: core tests, both builds, code-read traces, a `micopen` calibration on a locked screen (listener
  trigger 0.05–0.21 s on take, ≤ 0.34 s on release; a bare binary resolves to no owner, so no offer). Not yet: the
  pill films, the calibration on an awake Mac, design §6 manual items 1–11 and the real-call list (§6 step 9), the
  Settings section by eye.
- Next: the visual checks 0.5.1 shipped without (pill films, covers demo frames, the user's look, real calls); issue
  #16 (a custom-command AI provider; Local server already takes any OpenAI-compatible URL). Designs (local until each branch lands):
  `docs/plans/2026-09-24-*.md`. Later: live help (spec + 24-task plan ready, deferred by the user), History as one
  timeline, onboarding. Dropped: trimming silence before Scribe.
- Positioning (2026-09-24): merged (PR #5); GitHub About/topics applied and social preview uploaded by hand
  2026-09-25. Demo GIFs: merged (PR #7). The landing page
  is live at **shck.dev/apps/kleoth** (`~/projects/shck.dev`).
- Demo films (2026-09-25, merged PR #7; no captions under the GIFs by choice): pill GIFs + meeting/viewer GIFs + screenshot, the last three from a
  `-KleothDemo` copy of the app (isolation verified: real data/defaults/Keychain/saved state unchanged). Found, not fixed
  (design `docs/plans/2026-09-24-demo-mode.md` §6): the Recordings empty state forces a ~900 pt History minimum height
  (fixed 2026-12-23).
- v0.5.4 (2026-11-16): the wide microphone fix + landscape covers. The second Mac (macOS 27.2, `shck@192.168.0.81`,
  updated by hand over SSH) lost a meeting's microphone to a 3-channel input. Verified: capture tests red without
  the fix and green with it, core tests, both builds. Not yet: a real recording on that Mac. Wanted next: a microphone
  option that follows the call app's input (`kAudioProcessPropertyDevices`, unprobed).
- v0.5.5 (2026-11-16): the in-app updater (PR #28). Sparkle 2.10.1, key generated
  2026-11-16 (login Keychain, back it up: RELEASING.md §9). Verified: core tests, both builds, capture tests,
  the release build + smoke test, `updater-e2e.sh` (refuses a tampered signature and a same-certificate
  rotated key before extraction, installs 9 → 10 over a copy). Review fixes (PR #28) in.
  Not yet: a real install updating itself (design §6 checklist), the popover notice by eye. 0.5.4 → 0.5.5 is
  the last manual install (both Macs).
- v0.5.6 (2026-11-17): transcription of a meeting with a header-only `mic.m4a` (0.5.4 fixed only the combine):
  `ChannelAudio.decodeToMono` and `LocalTranscriber` now treat an unreadable channel as silent. Verified on the
  real 2026-11-16 17:04 meeting with `localtranscribe`. The second Mac records its microphone again (two real
  meetings on 0.5.5). First release delivered through the updater.
- v0.5.7 (2026-11-18): the pill drags from anywhere and keeps its state while dragged; no empty active pill (PR #32,
  review fixes in). Verified on films and tests only. Not yet by eye: a real drag, a lost mouse-up, a call offer's
  and a fault's buttons, VoiceOver actions, Reduce Motion. The updater delivered 0.5.6 on the second Mac (the user).
  Planned work lives in `docs/ROADMAP.md` (next: a finished meeting pushed to the T3 Code thread on the dev VMs).
- v0.5.8 (2026-11-18): `meeting.m4a` was combined at the microphone's rate without resampling (a 16 kHz headset: three
  times too long, the other side slowed); the combine resamples, and a launch pass rebuilds old files (PR #34, review
  fixes in). Verified: tests, the repair on copies of real meetings. Not yet: the launch pass in the app, a listening test.
- v0.5.9 (2026-11-19, PR #36): the empty grey capsule after a meeting's stop was the DOCK peeking out
  50 ms into the sink, its fields left at opacity 0 (gotcha above). Verified on films + tests only; not by eye.
- v0.5.10 (2026-11-26, PRs #38–#40): cloud transcripts label You/Them per word from the lanes (was per Scribe cluster:
  remote speech under the user’s name); meetings send the personal dictionary to Scribe and to the summary; placeholder
  summaries ("...", "x") rejected. Verified: tests, read-only re-attribution of the stored library, live Scribe probes
  of keyterms + diarization. Not yet: a real meeting through the new attribution, a listening check; `relabel` was
  not run on `~/Kleoth` (the user’s call). The dictionary holds 47 terms on both Macs since 2026-11-26.
- v0.5.11 (2026-12-03, PR #42), Check that: built + tested; measured Scribe 1 min
  3–4 s / 5 min 10–11 s, t3 start 15–20 s / send 13 s, ssh reuse saves ≈ 2.7 s; one live two-press run through
  `livecheck` on invented audio. Review fixes in (control path length, per-message quote codes, one session per
  meeting, orphaned starts, waiting threads, request ids, lane end, per-hop speech, hotkey only during a meeting).
  Not yet: the hotkey, card and Settings by eye, a real meeting, Zoom/Meet sharing (design §7).
  First real use (same day): the seed made the agent refuse the lookups; rewritten in v0.5.12 (design
  §10); one live probe with the same question then answered from production and the project threads in 75 s.
- v0.5.14 (`feature/live-check-prepare`, 2026-12-04): Check that prepares the thread at the start and sends the
  whole meeting (design §11). Measured on invented audio: Scribe 150 s chunk 4.7–5.8 s, a 40–62 s remainder 1.9–3.6 s
  vs 10.6–11.9 s for the old 300 s window; one live throwaway thread: preparation 20.9 s, first press 12.3 s end to
  end. Review round (design §11.7): both switches opt-in, the press gate, ring-bound presses with gap causes, the
  read-only preparation, cancelled costs, touching-word back-off; the app's 360 s ring on 17 min of invented audio:
  seven chunks, no gap, 2,850 vs 2,853 words against one pass, no word lost or repeated at a cut; four failed chunks =
  a 245 s gap named as failed. Not yet: the app by eye, a real meeting with both on, ElevenLabs' billing of a
  cancelled call.
- v0.6.0 (`feature/personal-context`, 2026-12-06): "Kleoth knows you" step 1 = the calendar deeper (event facts in
  `meta.json`, in-progress/pinned matching, Up next, the access card) + opt-in personal context in summaries. Verified:
  core + CLI + capture tests (matcher and prompt builder red first), both builds, the release build's smoke test, the
  CLI on invented folders. Not yet: anything by eye (popover card, Up next, onboarding row, Settings sections,
  Preview), a real calendar (no access on the build Mac: ids/series keys across Google/Exchange/iCloud unprobed), a
  real summary with a block (design §6 checklist 1–15). Review round (design §7, same day): earlier meetings only when
  everyone here was in them, scrubbing, whole-line markers, hashed people files, pin limit, shared-calendar events stripped, one
  `EKEventStore` off main; items 1–6 red first.
- v0.6.0 (`feature/meetings-mcp`, 2026-12-06): `kleoth list/show/search/mcp`, History full-text search, the tool in
  the bundle + Settings → Meetings → Use in AI apps. Verified: tests, a scripted stdio client (both eras, every tool and
  error), counts/timings on the real library (190 meetings: cold 2.2 s, warm ≤ 0.12 s), `make-app.sh release` + smoke.
  Review round fixed the same day (design §10; cold build at 1,000: 1.38 → 0.29 GB resident); main (personal context)
  merged in.
  Not yet: a real AI app (Claude Code/Desktop, Cursor), a quarantined DMG install, History search by eye (design §9).
- v0.7.0 (`feature/after-meeting`, 2026-12-06, from `feature/meetings-mcp`): After a meeting (notes, Reminders,
  webhook, command) + `kleoth actions` + `kleoth://meeting/<id>`. Verified: core + CLI + capture tests (retry table,
  once-per-meeting, note overwrite, reminder idempotency, env, http-to-remote red by mutation), both builds, the release
  build's smoke test, the CLI headless on invented folders (exit 75 then done, env exact, note, a local webhook
  receiver checking the signature, the docs example). Not yet: anything by eye (Settings page, meeting page, History
  mark), EventKit and a real reminder (none made on the build Mac), the owner's send script, a real meeting, the
  Sparkle hold and the link in a running app (design §12). Review round (design §14, 19 findings) fixed: timeout race,
  cap before running, process-group kill + quit, output tail, CLI leaves no retry, scrubbed lines, Retry-After/UUID
  delivery/4 KB reply, full paths, cleared-in-app sticks, no addresses or calendar text out, Dismiss, run/write locks,
  undecodable = run, protected folders, Reminders fallback + adoption, deadlines, evicted notes. Verified by tests
  (red first, then every fix undone at once → red) and both builds; not yet: ReminderStore against EventKit, the quit
  path in the running app, the new surfaces by eye (design §12 items 9–11).
- v0.7.1 (`fix/quit-during-meeting`, 2026-12-07): a quit while a meeting records stops and saves it (lanes +
  `meta.json` at once, finish + combine within 5 s, both captures joined); lanes record as ADTS and a launch pass
  finishes quit/crash/kill leftovers (auto-transcribe then queues them). Verified: tests (core, CLI, capture: finished
  lane == direct write, cut ADTS vs cut `.m4a`, recovery plans), both builds, kill probes on synthetic lanes. Not
  yet: a real quit/logout or `kill -9` of the app, a real mic, a power cut, the quit dialog by eye (design §8).
  Review round (design §9, same day): host-owned markers, damage resync + kept source, a lane finished later rebuilds
  `meeting.m4a`, the hand-off once, no marker left without a lock, decided under the lock, a raised capture stop
  left to the launch, quit waits for a stop in flight, empty leftovers removed, Transcribe finishes a leftover, the
  0.7.0 message, explicit close + F_FULLFSYNC at stop (no periodic fsync). Red first by mutation (core 7, capture 6);
  the `RecordingController` parts by build and code read only (no app test target).
- v0.7.2 (`fix/lane-finish-silent-start`, 2026-12-07, after 0.7.1): lanes that open with silence finish (format +
  cookie from the ADTS header); no transcript from one side while the other is unfinished; the both-files rule
  (design §10). Verified: red-first lane tests, parser equivalence, the three real failing lanes finished on copies
  (macOS 26: the bug reproduced here too), all tests, both builds. Not yet: the second Mac's left meetings at its next
  launch, a listening check, the messages by eye.
- v0.8.0 (`feature/connect-ai`, 2026-12-08): no half-on switches + Overview, Settings → AI Apps, Your prompt, Your
  agent (design §2–6). Verified: tests (core 1,289 / CLI 23; mutations red), a scratch-`CODEX_HOME` Codex probe, CLI
  `--action prompt` against a stub local server (done / 503 → exit 75 / none), both builds, the release smoke test.
  Review round (design §14, 8 defects + footer wording) fixed the same day, red first by test and mutation.
  Not yet: anything by eye, a real `claude mcp add`, real Claude Desktop/Cursor configs, a real provider answer,
  `t3 thread start|send` without `--wait` on a real host. The owner's launchd send script still runs: switch-over
  steps in design §11 (the owner's to do).
- v0.8.1 (`fix/settings-unavailable`, 2026-12-09): an unreadable settings item is unavailable, never empty; writes
  refused until read; the read off main; Settings/popover say so with Allow Access; one reload path. Verified: core
  tests red first (31 tests, 42 issues on the old behaviour), both builds, capture tests, a throwaway-item probe
  (-25293). Review round (design §9, same day): `SettingsStore` in core (red first: 19 of 38 tests, 51 issues),
  state installed in `finish`, add-only migration, writes off main (probe: an update needs no authorization),
  meetings moved home, no retry after Deny or for -26275; re-review: a refused write is never counted as written,
  says "Your last change wasn't saved" with Try Again, and gets one more try at quit. Not yet: anything by eye, a real Deny then Allow after an
  update, a meeting moved home in the app (design §6, §8).
- v0.9.0 (`feature/cover-looks`, 2026-12-16): six content-driven looks picked at random + the rating row (design
  2026-12-16). Verified: tests (core 1419 / CLI 23 / capture 120; picker, name check, feedback store and
  prompts red by mutation), the release build's smoke test, thirteen Codex covers on copies of real meetings (every look;
  a "too dark, I like animals" comment moved the next scenes), the rating row and Settings → Covers as images
  (`KLEOTH_DEMO_SCRIPT=rating make-app-demos.sh`, no window on screen), its keys in a window never shown. Not yet: the
  running app, a click on a star, VoiceOver, OpenRouter and a local server with the new prompts (design §9). Found and
  fixed: `make-app-demos.sh` had not launched since 0.5.5 (no Sparkle.framework in the demo copy).
  Review round (design §11, 2026-12-17): the name check no longer blocks ordinary words or fails a cover (names taken
  out after the retry), finds people beside roles, in brackets and at a sentence's start; neighbours fenced; the two sets
  one family; comments never override the hard rules; rating state read/written off main; every scene call's cost kept;
  `--style` takes names; existing users told, not asked (the owner). Verified: core 1439 / CLI 23 / capture 120, red
  first, every mutation red (37, then 19 on the later name rules), the reviewer's probes, a local read of the owner's attendee/owner strings (nothing in the
  repo), two text-only scenes with fenced neighbours, the release smoke test. Second review (design §11.1, same day):
  the name check leans towards names (given names that are places, first names opening a sentence, lower case, compounds,
  roles before names, address particles, another script's address), a poster drops its "titled …" clause, the rating
  row is `CoverRatingCache` (per-cover, generations, background refresh), wording says only participants are checked.
  Verified: core 1453 / CLI 23 / capture 120, red first, 35 more mutations all red, both probe files (all but the
  lettered-AI/MAX probe, which contradicts the rule), the 12 scratch covers of real meetings: no hit. Final review
  (§11.2): a list named after a product is a list (any service word), lettering never becomes "someone". Verified: core
  1455, red first, 17 more mutations all red, all three probe files (but the one), the owner's 225 attendee entries
  read as before. Not yet: the cached rating row by eye.
- v0.10.0 (`feature/redesign-2-words`, 2026-12-23): redesign stage 2, states and words. Verified: core 1536 / CLI 24 /
  capture 123, both builds, the release smoke test, every state and Settings page as pictures. Not yet: a real failure after
  a restart, clicks on Try Again/✕/Remove, a failed start by shortcut, VoiceOver, the open panels.
- v0.11.0 (`feature/redesign-3-settings`, 2026-12-23): redesign stage 3, the new Settings. Verified: core 1597 / CLI 24 / capture 123,
  both builds, the release smoke test, the `settings` script (checks red first by undoing each), every page and sheet as
  pictures. Not yet: the running app by eye, a real permission click, VoiceOver, macOS 14–15.
- v0.12.0 (`feature/redesign-4-meeting-page`, 2026-12-24): redesign stage 4, the meeting page. Verified: core 1719 / CLI 25 / capture 124,
  both builds, the release smoke test, every state as pictures, the `page` script. Not yet: real clicks and keys in the running app, the
  sound with headphones that change, a real reminder, VoiceOver, Reduce Motion, macOS 14–15.
- v0.13.0 (`feature/redesign-5-cover`, 2026-12-24): redesign stage 5, the cover. Verified: core 1744 / CLI 25 / capture 124, both builds, the
  release smoke test, the `page` script (237 checks), every state as pictures, also in the old look. Not yet: a real trackpad and
  mouse, Quick Look, VoiceOver, Reduce Motion switched on in macOS, full screen, macOS 14–15.
- v0.14.0 (`feature/redesign-6-window`, 2026-12-24): redesign stage 6, the window. Verified: core 1797 / CLI 25 / capture 124, both builds,
  the release smoke test, the `window`, `settings` and `pages` scripts, `page` 232 of 236 (screen locked), every state as pictures. Not yet:
  `page` in full on an unlocked screen, a real mouse and trackpad, the running app by eye, VoiceOver,
  macOS 14–15, full screen, a real calendar's series.
- v0.15.0 (`feature/redesign-7-find`, 2026-12-26): redesign stage 7, Find. Verified: core 1859 / CLI 25 / capture 124, both builds, the
  release smoke test, the `window` and `find` scripts, every state as pictures. `page` on an unlocked screen: 245 of 247; the two are
  the toolbar buttons' glass staying light over dark, and a bare window without our code does it too. Not yet: real keys and a mouse in
  the running app, VoiceOver, full screen, macOS 14–15, a real library.
- v0.16.0 (`feature/redesign-8-menu-bar`, 2026-12-26): redesign stage 8, the menu bar and the call page. Verified: core 1919 / CLI 25 /
  capture 125, both builds, the release smoke test, the `menu` (141 checks), `call` (78), `window` (228) and `find` (136) scripts, every
  state as pictures. `page` on an unlocked screen: 243 ok, none failed; 4 comparisons of the buttons' glass not made, because macOS didn't
  change a bare window's glass either. Not yet: a real call and calendar, Dictate from the menu into another app, the icon and the levels
  by eye, VoiceOver, full screen, macOS 14–15.
- README and public texts made plain, pictures of the 0.16.0 look (`docs/readme-plain`, 2026-12-27); `docs/cli.md` is new (command line, MCP).
  By hand after the merge: `bun marketing/sync.ts apply` (About, topics) and the social preview upload.
- v0.16.1 (`fix/dictation-headset-start`, PR #68, 2026-12-27): dictation opens the microphone without `AVAudioEngine`, so a headset another app
  holds no longer costs 3 s on macOS 27. Verified: core 1919 / CLI 25 / app package 158, the release smoke test. Not yet: macOS 27 with
  another app holding the headset, a real key press.
- v0.16.2 (`fix/recording-headset-start`, PR #69, 2026-12-28): meetings and screen recordings without `AVAudioEngine`, both lanes on one time line,
  two dictation gaps. Verified: core 1920 / CLI 25 / app package 185, the release smoke test, 3 s of the built-in microphone. Not yet: a Bluetooth
  headset, macOS 27, a real call, the system tap's time stamps, a device change on real hardware. After the first real meeting read
  `/usr/bin/log show --last 1d --predicate 'category == "MeetingLanes"'` ("behind" near 0 and 0 bad stamps = lined up).
- v0.16.3 (`fix/list-row-height`, PR #70, 2026-12-28): the meetings list no longer cuts off a row's last line. Verified: core 1920 / CLI 25 / app
  package 185, the release smoke test, the `window` (240 checks), `find` and `page` scripts. Not yet: the fixed app on macOS 27 by eye,
  macOS 14–15, full screen.
- Open threads: `.scratch/video-recording-thread/` (shipped; depth checks only). `docs/CODE-REVIEW.md`
  stays local/uncommitted by request.
