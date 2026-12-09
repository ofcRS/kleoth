# Settings that can't be read are never lost — design

Status: built on `fix/settings-unavailable` (2026-12-09, from `main` at 0.8.0), ships as 0.8.1. KleothCore's pure
decisions are tested red first (§7); every app-side change is verified by build and code read only (the app package
has no test target), plus one headless Keychain probe on a throwaway item (§7.3). Not yet run in the app (§8).

## 1 The bug

Every app setting and credential lives in ONE generic-password item (service `dev.kleoth`, account `settings`, a
JSON object of strings), read once per launch into a cache.

- Kleoth is signed with a self-signed certificate: no Team ID. The legacy file keychain then binds the item's ACL
  and partition list to the exact build that last read it (its cdhash), so the first read after EVERY update shows
  macOS's "allow access" prompt.
- `Keychain.get` turned any read error into "no value". A prompt that was denied (-128), cancelled, interrupted by
  sleep (-60008), refused without UI (-25308, -25293) read as an empty item: the app ran on `config.json` and
  defaults, with no sign anything was wrong.
- The read ran on the main thread, at the first `RecordingController` init. Unanswered, the prompt held the whole
  app: one Mac sat frozen for 11 hours.
- An empty item looks like a fresh install: no consent, no `onboarding_completed`, so the welcome window opened,
  and its `finalize()` saved (`onboarding_completed`, and the name it showed).
- `refreshConfiguration()` had no callers: nothing ever read the item again in that launch.
- `SettingsView.commitAll()` ran on every close and wrote every free-text field from memory: the keys were
  replaced by `config.json`'s (or deleted when it had none), `local_server_key` deleted, `default_model`,
  `local_server_url`, `output_dir` and `dictation_model` overwritten with what the window showed.
- `updateProviderModel` and `updateCoverModel` wrote their whole map from memory: one model changed, every other
  stored one replaced.

The writes then went through: once the user answered a later prompt, or on a launch whose read worked, the
item held the defaults.

## 2 Decisions

### 2.1 A read has three outcomes (§A)

`SettingsReadOutcome.classify(status:data:)` (KleothCore):

- `loaded(values)`: `errSecSuccess` with a JSON object of strings.
- `missing`: `errSecItemNotFound` only, a true first run (or an install from before the one item: the legacy
  migration runs).
- `unavailable(status)`: everything else, including a success whose data doesn't decode (`errSecDecode`): an item
  that exists but can't be read is never replaced.

The legacy migration (`SettingsLegacyMigration.plan`) runs only on `missing`. Any legacy item that can't be read
makes the whole read unavailable: nothing is written, nothing is deleted. The new item is ADDED, never updated
(`SecItemAdd` only; review §9 item 5): "missing" can be stale by then, and an update would replace an item that
appeared meanwhile. A duplicate (`errSecDuplicateItem`) is read again and its values used (the legacy items stay);
any other add failure leaves the read unavailable, never an empty map. Legacy items are deleted only after the add.

The state machine lives in KleothCore: `SettingsStore` over a `SettingsKeychain` protocol (copy/add/update/delete,
statuses as `Int32`), tested over a fake (`SettingsStoreTests`). The app's `Keychain` is the thin adapter: the
`SecItem*` calls (none on a demo launch), the write queue and the log.

`Keychain.get` answers from the cache only and never touches the Keychain. While the settings are not available
it answers nil, and every caller that DECIDES anything asks `Keychain.isAvailable` first (§2.4, §2.5).

### 2.2 One gated write path (§B)

`Keychain.set`, `delete` and `update` (read-modify-write of one key under the lock) all go through
`SettingsStore`'s one private `change`, which refuses unless `SettingsWriteGate.allows(availability)`: available
only. Refused = nothing written, the cache unchanged, `false`/`nil` returned, and an error logged with the status.
Every `update…` setter in the controllers writes FIRST and changes memory only when the write was accepted.

An accepted change is in the cache at once and written to the item on a serial queue
(`dev.kleoth.settings-write`, review §9 item 6), never on the caller's thread: each write writes the latest
values (a generation counter skips a write a later one already carried), so order is kept and a write the Keychain
refused is carried by the next one. A refused write is never counted as written (re-review, §9 item 9): the store
stays `isBehind` and reports `writeFailed`; `SettingsAccess.writeFailure` then shows "Your last change wasn't saved
(<cause>)." (`SettingsKeychainStatus.writeFailureMessage`) above every Settings page and in the popover, with Try
Again (`SettingsStore.writePending`: one more write if the item is behind); the first write that gets through
reports `writeRecovered` and the message goes. `set` keeps returning true for an accepted change (the gate's
meaning is unchanged: refused = the settings were not read). The quit runs `writePending` behind the queued writes
and waits at most 2 s in all (`Keychain.flushWrites`, `applicationWillTerminate`); still behind = logged. A demo launch is available at once, from `DemoMode.keychainSeed`, and its writes stay in memory; it
never calls `SecItem*` (each of the three raw functions refuses in demo mode as a backstop).

### 2.3 The read never blocks main (§F)

`SettingsAccess` (main actor, `.shared`, `@Published availability` = `loading` → `available` /
`unavailable(status)`, `isReading`):

- `KleothMain.main()` calls `start()` before `KleothApp.main()`, never on a demo launch. The read runs on its own
  serial queue (`Keychain.read()`, blocking for as long as the prompt waits). The read INSTALLS NOTHING: its
  outcome comes back with `DispatchQueue.main.async { MainActor.assumeIsolated … }` and `SettingsAccess.finish`
  installs it (`Keychain.install`: cache + state) on the main thread right before `SettingsReload.apply()` (review
  §9 item 3): no gate passes while the controllers still hold the withheld settings. No lock is held while it waits,
  so every `get` on main answers at once.
- The UI comes up in a loading state: Settings shows "Loading settings…" with "click Always Allow"; the popover
  shows nothing extra (the prompt itself is on screen).
- Launch work that needs the user's settings waits for the outcome through `whenAvailable` (run now if already
  available, else right after the reload): `DictationController.startIfEnabled` (its sweeps read the dictations
  folder), `ScreenRecordingController.startIfNeeded` (the leftover sweep; the permission read runs at once),
  `CoverController.sweepTemporaryFilesAtLaunch`, `RecordingController.repairCombinedAudioAtLaunch` (and the
  unfinished-meeting recovery it starts, whose hand-off follows `auto_transcribe`), and
  `AfterMeetingController.start` (the scan and the retry clock). Call detection, Check that and Sparkle start at
  once: their withheld settings are off.
- The terminate paths are unchanged: `MainActor.assumeIsolated`, never a Task hop.

Controllers may be created before or after the read lands (`@StateObject` order is SwiftUI's): each reads
`AppConfig.settings()` in its init, which answers the withheld settings until the read lands, and the reload
(§2.6) brings every one that exists up to date. A controller created later reads the loaded values directly.

### 2.4 While unavailable (§B)

`AppConfig.settings()` = `Settings.load()` (config.json) passed through `withholdingStoredOptIns(outputDir:)`:

- the meetings folder = the one the settings named the last time they were read (UserDefaults
  `dev.kleoth.settings.lastOutputDir`, written by `SettingsAccess.finish` on every read that gets through, whichever
  controllers exist yet, and on every folder change; never in demo mode). With none recorded (the first 0.8.1
  launch is the update's prompting launch): `SettingsFolderFallback` — the one existing folder named by 0.8.0's
  marks (the keys of `dev.kleoth.meetingAudioRepair`, the parents of `dev.kleoth.unfinishedMeetingHandOff`
  entries, the search caches' `library.json` roots), only when they name exactly one; else config.json's or the
  default, and the meeting is moved home after the read (§2.5);
- off: `autoTranscribe`, `dictationEnabled`, `meetingDetection`, `personalContext`; defaults (= off): covers, Check
  that, after-meeting actions. The stored item may say off, and it wins: nothing automatic runs on a guess.

`AppConfig.credentials()` = `Credentials.resolve()` (config.json / `.env`) with no overlay; nothing that spends
runs on them (below). The provider-pick seed migration (`ai_provider` = OpenRouter for old installs) runs only on
settings that were read: a nil from an unreadable item is not "never set".

What that means feature by feature:

- Dictation: off, no hotkey (it may be on in the item; the reload turns it on). A pending dictation's Try again
  returns "Kleoth can't read its settings yet…" and writes nothing to its row.
- Call detection: no offers. The mic monitor still runs during a meeting for its `context`.
- Automatic transcription after a stop: withheld for a meeting STARTED while unavailable (even if the read lands
  while it records); it is handed on once it is in the meetings folder (§2.5).
- Transcribe (cloud, on device, a saved meeting, an imported file) and Summarize: refused with
  `RecordingController.settingsUnreadableMessage`, pinned on the meeting in memory (`meetingErrors`, never on
  disk), cleared by the reload. A transcript in the wrong language, a summary from a provider the user never picked
  or "You" instead of their name would all be lasting.
- Covers: Off (no surface, no draw, no remove). After-meeting actions: none ready (`AfterMeetingSetup.readyActions`
  is empty, so no entry, no failure, no History mark, the Overview says Off); Run Again refuses. Check that: off,
  no hotkey.
- A screen recording records (input device from config.json or Automatic) into the last-seen folder; its
  transcription, automatic or asked for, waits for the read (the row shows it busy) instead of writing "Add an
  ElevenLabs API key" into its sidecar.
- Provider status: not probed (the pick and keys are unknown); the reload refreshes it.

### 2.5 Consent, onboarding, recording (§B, §D)

`SettingsFirstRun.decide` returns nil unless the settings are available: consent, onboarding and the user's name
are decided only from a read that got through, once per launch (`RecordingController.applyFirstRunFacts`).

- Recording stays possible. `consentAcknowledged` starts false, so `start()` shows "Before you record" (or the
  popover card), as for a first run; the notice adds that the answer counts until Kleoth quits. Acknowledging
  sets it for the launch, in memory; the write would be refused, so none is attempted.
- Once the settings load: consent = stored "true" (not simulating) OR acknowledged this launch; if acknowledged and
  the item lacks it, "true" is saved then (`savesConsent`).
- The meeting's `meta.json` records the launch's consent, as always. The meeting lands in the last-seen folder
  (§2.4).
- A meeting started while unavailable is listed at its START (UserDefaults `dev.kleoth.settings.recordedWhileUnreadable`,
  standardized paths, kept across launches; so a quit or a crash is covered). Once the settings are read
  (`settingsReloaded`, before the launch work that waited, so its recovery pass sees a moved leftover; or after the
  stop when the read landed while it recorded), each is planned (`SettingsRelocation.plan`): gone = forgotten;
  recording, being stopped, processed or recovered = waits; already in the meetings folder = handed on; else moved
  with ONE `renamex_np(…, RENAME_EXCL)`: never over anything (a plain rename replaces an empty folder), never
  across volumes, never creating the meetings folder. Moved or home: a leftover (`.recording` marker) goes through
  `recoverUnfinishedMeeting` (which hands it on once, as its stop would have); a saved one is transcribed if
  `auto_transcribe` is on and it has no transcript. Not moved (name taken, another disk, an error): it stays where
  it is, stays listed, and the popover shows "A meeting is outside your meetings folder" with where it is, Show in
  Finder and Dismiss (`meetingsLeftOutside`); the next launch tries again.
- Onboarding never opens from an unavailable read. When the read lands after the menu-bar label mounted, an
  `onChange(of: needsOnboarding)` opens it (once per launch). `finalize()` saves nothing while unavailable; the
  setters refuse anyway.
- `-KleothSimulateFirstRun YES` still reads both facts as not done (`simulating`), and still lives in
  `RecordingController`; its welcome window now waits for the read, so the name it shows is the stored one.

Nothing is lost: a meeting recorded while unavailable ends up in the user's folder, or the popover says where it
is; at worst it waits as Untranscribed.

### 2.6 Retry and one reload path (§B, §C)

`SettingsReadRetry.shouldRead`: never while a read is in flight or once available; `launch` only from `loading`
with no earlier attempt; never for an item that can't be decoded (-26275: reading again changes nothing,
`SettingsKeychainStatus.canAskAgain`); after Deny (-128, the user's own answer) ONLY `button` (Allow Access…);
for every other failure also `wake` (`NSWorkspace.didWakeNotification`, and `com.apple.screenIsUnlocked`: a Mac
that wakes locked refuses the prompt until unlocked) and `becameActive` at least 30 s after the last attempt ended
(the prompt closing makes Kleoth active again). Once available, the settings stay read for the launch.

The read that gets through is installed, records the meetings folder (§2.4), calls `SettingsReload.apply()` once,
then drains `whenAvailable`:

- `RecordingController.settingsReloaded()`: `refreshConfiguration` (settings + credentials), first-run facts,
  clears the refusals it pinned, records the last-seen folder, reloads the meeting list, re-watches a changed
  folder, refreshes the providers, brings home the meetings recorded meanwhile (§2.5).
- `DictationController.settingsReloaded()`: model, polish, context, input device, the log store's folder, and the
  hotkey on or off.
- `MeetingDetectionController.settingsReloaded()`: switch, ignore list, the detector's environment, the monitor.
- `ScreenRecordingController.settingsReloaded()`: the list, then the transcriptions that waited.
- `CoverController.settingsChanged()`, `LiveCheckController.reload()` (hotkey; it also refreshes Your agent's
  connection), `AfterMeetingController.reload()` (settings; the scan once started).
- Views: Settings' `onChange(of: access.isAvailable)` refills the form from the reloaded controllers; the popover
  and the consent notice observe `SettingsAccess`; `UpdaterController` reads `needsOnboarding` live.

Nothing else in the app caches a setting: every other reader calls `AppConfig.settings()` per use.

### 2.7 Settings writes only what changed (§E)

- Settings shows `SettingsUnavailableView` instead of the sidebar and form until the settings are available:
  loading, or "Kleoth can't read its settings" with `SettingsKeychainStatus.describe(status)`, Allow Access… (off
  while a read runs) and "Nothing is changed until Kleoth can read them". An item that can't be decoded gets its
  own words and no button: Kleoth leaves it as it is; to start over, delete it in Keychain Access and reopen Kleoth.
- `loadFromController()` records `loadedValues: SettingsFormValues` after filling the form (and after its model
  migrations, which are explicit writes); nil while unavailable.
- `commitAll()` writes only `SettingsFormValues.changedFields(loaded:current:)`: none when nothing was loaded,
  exact comparison (a cleared key is a change). Provider and cover models and the dictionary already compared.
- A field saved on its own (Return in the key, folder and local-server fields; Choose…) becomes that field's
  baseline (`SettingsFormValues.submitted`, review §9 item 2): edited back to the opening value afterwards, it is
  written on close.
- The pickers' `onChange` writers (language, auto-transcribe, OpenRouter model, microphone, polish model) write only
  a value the controller doesn't hold: the form's own load fires them too.
- `updateProviderModel`/`updateCoverModel` use `Keychain.update` with `modelsJSON(stored:nothingStored:…)`: the
  one entry is merged into the map the item holds NOW, under the lock; with nothing stored, the base is
  config.json's map (what the app showed). Memory takes the merged map.
- `MeetingDetectionController.persistIgnored` puts the read list back when its write is refused.

### 2.8 Log (§G)

Subsystem `dev.kleoth`, category `Settings`: `settings read: start (<trigger>)`, `settings read: loaded, N keys`,
`settings read: unavailable, OSStatus S`, `settings read: missing, created, N legacy keys migrated` (or the
legacy/new-item failure with its status, or "found when adding it; read again"), `settings write refused: …, OSStatus
S`, `settings write failed: OSStatus S`, `settings write: still waiting at quit`. Outcomes, counts and statuses
only: never a key name's value, never content. `recorded while unreadable: <meeting folder name> moved | not moved,
… | queued for transcription | is gone` (folder names only, the recording controller's category). Paths that hold
the meetings folder are never `.public` (the dictation log store's rebind is `.private`; a screen recording waiting
for the settings logs its file name).

### 2.9 CLI and demo (§H)

The CLI reads and writes `config.json` only and never this item: unchanged. A demo launch (`-KleothDemo`) never
starts `SettingsAccess`, is available from its seed, and makes no `SecItem*` call.

## 3 Error matrix

| OSStatus | Meaning | Outcome | What the user sees |
|---|---|---|---|
| 0 | read, JSON object | loaded | Nothing new; every controller reloads once. |
| 0 | read, data not a JSON object of strings | unavailable(-26275) | Its own words, no Allow Access, no retry: the item is never overwritten; to start over, delete it in Keychain Access. |
| -25300 `errSecItemNotFound` | no item | missing → legacy migration | First run: an item is created (legacy values folded in), onboarding as before. |
| -25300, a legacy item unreadable | | unavailable(that status) | As below; nothing created or deleted. |
| -25300, the new item can't be added | | unavailable(that status) | As below. |
| -25300, then -25299 `errSecDuplicateItem` on the add | the item appeared meanwhile | read again: its outcome | Never updated over; the legacy items stay. |
| -128 `userCanceled` | Deny / Cancel | unavailable | "The macOS prompt was cancelled or denied." Only Allow Access… asks again (no wake, unlock or activation retry). |
| -25308 `errSecInteractionNotAllowed` | no UI possible (asleep, locked, no session) | unavailable | "macOS couldn't show its prompt (the Mac was asleep or locked)." Retried on wake/unlock. |
| -25293 `errSecAuthFailed` | refused (seen in §7.3 for a reader of another cdhash with no UI) | unavailable | "macOS refused access." |
| -60008 `errAuthorizationInternal` | prompt interrupted (sleep under it) | unavailable | "The macOS prompt was interrupted." Retried on wake. |
| anything else | | unavailable | "Keychain error S." |

In every unavailable row: Settings shows the state, not a form; the popover shows the same notice and button;
every write is refused; automatic features are off; recording works after the consent notice.

## 4 Alternatives weighed

- **Treat a failure as missing but block writes.** Rejected: onboarding and consent still decided from nothing,
  and automatic features would run on config.json's values (a cover drawn, an action failing as "not set").
- **Keep reading on main, with a timeout.** `SecItemCopyMatching` has none; the prompt is modal to the call.
- **Data protection keychain (`kSecUseDataProtectionKeychain`).** Needs a keychain-access-groups entitlement,
  i.e. a Team ID; the self-signed tier has none.
- **Retry on every activation.** A denied prompt would come straight back on the next click; 30 s quiet instead.
- **Re-read the item for every `get`.** Every read can prompt; one read per launch stays.

## 5 Edges

- The read lands before any controller exists (fast Keychain): `SettingsReload` finds no `.shared` and does nothing;
  each controller then reads the loaded values in its init. `whenAvailable` runs its work at once. The last-seen
  folder is still recorded: `finish` writes it, not a controller (review §9 item 1).
- The state is installed on the main thread in `finish`, in the same turn as the reload: there is no moment where
  `Keychain.isAvailable` is true while the controllers hold the withheld settings (review §9 item 3).
- The user's folder differs from the one used meanwhile (the first 0.8.1 launch with no single folder in 0.8.0's
  marks, or config.json's changed): the meeting is moved home after the read (§2.5). Screen recordings and the
  dictation log written meanwhile stay in that folder's `screen-recordings/` and `dictations/`: not moved (a
  recording is not a meeting; merging day logs is its own job). Known limit.
- A write the Keychain refuses while available (a locked keychain, a cancelled unlock prompt, a disk error): logged
  with the status; memory keeps the value; Settings and the popover say the change wasn't saved, with Try Again; the
  next write, Try Again or the quit's last try carries it (§2.2). Still refused at the quit: lost from the item
  (logged).
- A meeting moved home keeps its in-memory notes (errors and lane notes are re-keyed to the new path).
- Settings open when the read lands: the form appears filled from the reloaded controllers; `commitAll` compares to
  those values.

## 6 Manual checklist

1. Install 0.8.1 over 0.8.0, launch, click **Deny** on the prompt. The popover shows "Kleoth can't read its
   settings" with Allow Access…; the app stays responsive; no welcome window opens.
2. Open Settings: the unavailable view, no form. Close Settings. `/usr/bin/log show --predicate 'subsystem ==
   "dev.kleoth" AND category == "Settings"' --last 5m` shows the denied read and no write. Nothing was written
   (step 6 shows every value intact).
3. Record a meeting from the popover: "Before you record" (with the launch-only note), then it records; stop. The
   meeting is in the usual folder, Untranscribed; Transcribe says the settings can't be read yet.
4. Dictation's hotkey does nothing; no call offer; no cover; no after-meeting action ran (no `actions.json`).
5. Leave the prompt unanswered and lock the Mac / sleep it; wake and unlock: the prompt comes back (wake retry).
6. Click Allow Access… → **Always Allow**. Everything reloads without a relaunch: Settings fills with the real keys,
   models, folder; dictation's hotkey works; the meeting from step 3 transcribes if auto-transcribe is on;
   consent is not asked again next launch.
7. Relaunch: no prompt, no notice.
8. `-KleothSimulateFirstRun YES`: the welcome window opens after the read; Done saves.
9. Change one provider model in Settings; `ai_models` keeps every other provider's model.
10. A demo launch (`app/smoke-test.sh`): no prompt, Settings pages as before.
11. After a Deny: sleep, wake and unlock, click Kleoth: no prompt; Allow Access… brings it.
12. With `config.json`'s `output_dir` pointing at another folder, no last-seen key (`defaults delete dev.kleoth.app
    dev.kleoth.settings.lastOutputDir`) and 0.8.0's marks naming two folders: Deny, record, Allow: the meeting moves
    into the real folder and transcribes if auto-transcribe is on. Again with a folder of the same name already in
    the real folder: the popover says where the meeting is; Show in Finder; Dismiss.
13. In Settings, change the OpenRouter key and press Return, change it back to the old one, close: the old one is
    stored.

## 7 Verified

### 7.1 Red first (KleothCore, `Tests/KleothCoreTests/SettingsAccessTests.swift`)

31 tests in 8 suites: the OSStatus mapping (`SettingsReadOutcome`), the legacy migration plan, the write gate, the
retry rules, the first-run decision, the withheld settings, the Settings form diff, the model-map merge. Run against
the old behaviour first (every failure = missing, a legacy failure = found values, the gate always open, no retry
but launch, first-run facts from an unread item, nothing withheld, every field written, the map from memory): 42
issues, all 8 suites red. Then green.

### 7.2 Build and code read only

Everything in `app/`: `Keychain`, `SettingsAccess` + `SettingsReload`, `AppConfig`, the controllers' reloads and
gates, `AppDelegate`'s `whenAvailable`, the views. `swift build --package-path app`, `swift test --package-path app`
and the release build's smoke test (a demo launch: Settings pages as before).

### 7.3 Headless Keychain probe

Two separately compiled binaries (different cdhashes) on a throwaway item under another service
(`dev.kleoth.probe-…`, deleted after), the reader with `SecKeychainSetUserInteractionAllowed(false)`, on this Mac
(macOS 26): missing item → -25300; the creating binary → 0; the other binary → **-25293** (not -25308): the ACL
refuses a build it doesn't trust when no UI may be shown. Every non-zero status but -25300 maps to unavailable, so
both are covered. The real `dev.kleoth`/`settings` item was never read, written or deleted.

### 7.4 Review round (§9)

Re-review (§9 items 9–10): `aFailedWriteIsNotCountedAsWritten` (two changes, the first update fails with -61, the
queue run: both values stored) kills the mutation "count a failed write as written" — on the previous code and on
the final one (3 tests fail), where `aFailedWriteIsCarriedByTheNext` let it live.
`writePendingWritesWhatAFailedWriteLeftBehind` and `aFailureAndItsRecoveryAreReported` against a stub (`isBehind`
false, `writePending` without a write, no recovery event): 2 red, 4 issues; then green. `writeFailureMessage` was written with its test, not red
first.

Red first: `SettingsStoreTests` (18) and `SettingsFoldersTests` (14) against stubs of the old behaviour (a read
that installs, no gate in the write, a migration that updates then adds, synchronous writes, a plain `rename`, no
fallback folder), with the retry suite (Deny, undecodable): 38 tests, 19 red, 51 issues. The
submitted-baseline tests against the old baseline: 2 red. Then green. Mutation: dropping the whole guard in
`SettingsStore.change` fails `everyWriteIsRefusedUntilARead` (3 cases) and `aReadInstallsNothingByItself` — before,
deleting the gate call in `Keychain.write` failed nothing.

### 7.5 Write probe (review §9 item 6)

The same two-binary setup, a throwaway service (`dev.kleoth.probe-settings-write`, deleted after), both with
`SecKeychainSetUserInteractionAllowed(false)`, macOS 26: the creator's `SecItemUpdate` → 0 in 0.07 s; the OTHER
binary (a cdhash the item does not trust, whose read gets -25293) → `SecItemUpdate` **0 in 0.01 s**: an update
needs no authorization, so it does not prompt; after it the creator's read got -25293 (the update rebound the item
to the writer). `SecItemAdd` over it → -25299; `SecItemDelete` from the other binary → -25244
(`errSecInvalidOwnerEdit`). So the reviewer's case (a write after a one-time Allow) does not prompt. Writes moved
off main anyway: a locked login keychain asks for its password on any access, a write included — not probed (it
would lock the user's keychain). The real `dev.kleoth`/`settings` item was never read, written or deleted.

## 8 Not yet

The app by eye: the loading and unavailable views, the popover notice, the consent note, a real Deny on an update
and Allow after it (§6 1–13), the wake/unlock retry and its absence after Deny, the reload with Settings open, a
meeting moved home and one left outside, the undecodable view (needs a broken item: never the real one). The
relocation, the fallback folder and the stop's hand-off are built and code-read only (no app test target); their
pure parts are tested.

## 9 Review round (2026-12-09, PR #56)

1. **Meetings could land in a folder the user isn't looking at** (MEDIUM): the last-seen folder was written only
   by `RecordingController`, and on the first 0.8.1 launch there was none. Fixed: `finish` writes it on every read
   that gets through; `SettingsFolderFallback` derives 0.8.0's folder when its marks name one; a meeting started
   while unavailable is listed and moved home after the read (never over anything), then recovered or transcribed;
   one that can't be moved is shown in the popover (§2.4, §2.5). CHANGELOG corrected.
2. **`commitAll` against the opening values** (LOW): a field saved with Return and edited back was not written.
   Fixed: `SettingsFormValues.submitted` (§2.7).
3. **Two "available" moments** (LOW): the state flipped on the read's queue before the reload on main. Fixed: the
   read returns its outcome; `finish` installs it right before the reload (§2.3).
4. **Paths in the log** (LOW): a screen recording's path and the dictation log folder were `.public`. Fixed: file
   name / `.private` (§2.8).
5. **Migration by update-then-add** (LOW): could replace an item that appeared after "missing". Fixed: add only;
   a duplicate is read again (§2.1).
6. **Writes on main** (LOW): probed (§7.5): an update does not prompt. Moved to a serial queue anyway, order kept,
   flushed at quit (§2.2).
7. **UX** (LOW): (a) -26275 gets its own words and no Allow Access; (b) after Deny only the button reads again
   (§2.6, §2.7, §3).
8. **No tests for the app-side guarantees**: the state machine is KleothCore's `SettingsStore` over a fake Keychain
   (read mapping, no install by a read, the gate inside every write, writes queued in order, the add-only migration
   and its order); `Keychain.swift` is the adapter (§2.1, §7.4).

Re-review at `70f9a5f` (ready to merge, two items):

9. **A failed write was silent** (LOW regression of item 6): `set` returned true before the queued write, and a
   refused write was only logged. Fixed: the quit writes once more when the item is behind; Settings and the
   popover say "Your last change wasn't saved (…)." with Try Again until a write gets through (§2.2, §5).
10. **Mutation S7 survived** ("count a failed write as written"): new tests with `ManualWriteQueue` kill it (§7.4).
