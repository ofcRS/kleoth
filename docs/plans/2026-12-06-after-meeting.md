# After a meeting: run a command, Reminders, a notes folder, a webhook — design

Status: built on `feature/after-meeting` (2026-12-06, cut from `feature/meetings-mcp`), unreleased; the review
round's fixes are in (§14). Not yet used by eye or in a real meeting (§12).

## 1 The ask

Kleoth does nothing with a finished meeting. The owner's own pipeline is a script that launchd polls every
2 minutes; it gave up on a meeting after five ssh timeouts and nothing showed it (2026-12-04). Outside users
have no way to send a meeting anywhere. Build "After a meeting": one small, generic, local-first mechanism and
four actions, every one OPT-IN.

Binding decisions (2026-12-06):

1. **One mechanism in KleothCore** (`AfterMeeting/`), pure where it decides: what to run (`AfterMeetingPlan`),
   when to retry (`AfterMeetingRetry`), what each action does with a meeting (`AfterMeetingCommand`,
   `AfterMeetingReminders`, `AfterMeetingNote`, `AfterMeetingWebhook`). `AfterMeetingEngine` runs one action
   once and records the outcome; the app (`AfterMeetingController`) queues and schedules; the CLI runs it headless.
2. **The trigger is a summary the app writes**: the pipeline after a recording or an import, "Fully
   transcribe", "Transcribe on device" (a rerun), and Summarize (`RecordingController.summarize`). These are the
   four `CoverController.summaryWritten` call sites; the new hook sits beside each. `kleoth summarize` and the
   summarize-meeting skill trigger nothing (`kleoth actions run` does, by hand; §14 item 14).
3. **Once per meeting per action.** An action runs automatically only for a meeting that has no record of it
   yet. A re-summarize runs nothing again; "Run again" on the meeting page (or `kleoth actions run`) does,
   by hand. Turning an action on does not run it on older meetings (the page offers "Run" for those).
4. **Outcomes on disk, in the meeting folder** (`actions.json`), never content: a failure survives a quit, and
   a pending retry resumes at the next launch.
5. **Visible, never noisy.** History marks a meeting whose action FAILED; the meeting page lists its actions
   with state, error line and Run again; Settings shows each action's last result. No notification, no
   pill, no popover line.
6. **Off the pipeline.** Actions run on the controller's own serial chain (the covers idiom), one meeting at a
   time, one action at a time; they never mark a meeting as processing and never wait for or delay a
   transcription. Sparkle's relaunch is held while one runs (`UpdatePolicy.Activity.afterMeetingActions`).
7. **Four actions** (§4–§7): run a command (the generic hook), action items to Apple Reminders, a note in a
   notes folder (Obsidian or any Markdown vault), a signed webhook. Each its own switch, each off by default
   (absent key = off: an update opts nobody in).
8. The in-app push to T3 Code is NOT part of this: the command hook runs the owner's existing send script
   (`$1` = the meeting folder). Check that's T3 code is untouched.

## 2 Contract

- **When.** Right after a summary is saved, for each action that is on and has no entry in this meeting's
  `actions.json`, an entry is written (`pending`, attempts 0, `trigger: automatic`) and the meeting is queued.
  The entry is written BEFORE anything runs, so a quit in between resumes it at the next launch.
- **Order.** One meeting at a time, in the order they were queued; within a meeting: notes, reminders,
  webhook, command (fast and local first; a command may take up to its timeout).
- **Run again** (meeting page, `kleoth actions run`): a new round for that action: `pending`, attempts 0,
  error cleared; the action's own idempotency data is kept (created reminders, the note it wrote). Needs a
  `summary.json`; without one the round fails at once ("This meeting has no summary yet.").
- **Launch** (`AppDelegate`, never a demo launch) and any After a Meeting setting change: every meeting folder's
  `actions.json` is read off the main actor; `pending` entries of actions that are on are scheduled at their
  `next_attempt_at` (or now), `failed` ones feed History's mark. A pending entry of an action that is off waits
  ("Off in Settings" on the page) and runs when it is turned on again.
- **Each attempt** first increments `attempts` and sets `last_attempt_at` on disk, then runs, then records the
  outcome. A crash mid-run therefore counts as an attempt, so a crash loop ends at the cap too.
- **At least once.** A crash after a command finished or a webhook was answered, before the outcome is written,
  runs it again at the next launch; so does Run again. Scripts and receivers should accept a meeting twice; the
  webhook carries a delivery id that is the same for every attempt of one round (§7).
- **Deleted meeting.** Its folder is gone, so is its record; a queued job for it does nothing.

## 3 `actions.json`

In the meeting folder, written atomically, one key per action that ever ran there. Snake_case keys, no
acronyms, ISO 8601 dates. Never transcript or summary text; the action's own result line (a failed command's
last output line or a failed webhook's reply line, scrubbed and bounded: §14 item 6; an HTTP status) and the
note's file name are the only free text.

```json
{
  "version": 1,
  "actions": {
    "command": {
      "state": "failed",
      "trigger": "automatic",
      "attempts": 6,
      "queued_at": "2026-12-06T14:02:11Z",
      "last_attempt_at": "2026-12-06T22:40:03Z",
      "finished_at": "2026-12-06T22:40:05Z",
      "last_error": "Exit 75: ssh: connect to host … Operation timed out (gave up after 6 attempts)"
    },
    "reminders": {
      "state": "done", "trigger": "automatic", "attempts": 1,
      "queued_at": "…", "last_attempt_at": "…", "finished_at": "…",
      "detail": "2 reminders added to “Kleoth”",
      "reminders": [ { "item_key": "3f0c…16 hex", "reminder_id": "x-apple-reminder://…" } ]
    },
    "notes": {
      "state": "done", "…": "…",
      "detail": "Wrote 2026-12-06 Weekly sync.md",
      "note_file": "2026-12-06 Weekly sync.md",
      "note_hash": "sha256 hex of the bytes Kleoth wrote"
    },
    "webhook": { "state": "pending", "attempts": 2, "next_attempt_at": "…", "last_error": "HTTP 503",
                 "delivery_id": "a UUID per round" }
  }
}
```

`state`: `pending` (queued, running, or waiting for a retry: `next_attempt_at`), `done`, `failed`. Running is
memory only. `item_key` = the first 16 hex of SHA-256 over the task text lower-cased with whitespace collapsed:
a hash, not the text. A write replaces only its own action's entry: other actions' entries, unknown action ids
and unknown top-level keys are kept (a newer Kleoth's actions survive an older one's write; unknown fields
INSIDE an entry are not). An entry that does not decode counts as RUN (no automatic start), is kept verbatim on
every other write, and shows as failed; a Run Again replaces it, carrying its reminders and note fields (§14
item 13). A file that does not parse is treated as empty. `dismissed_at` marks a failure the user dismissed.
Every read-modify-write runs under `flock` on `.actions.lock`; an attempt holds `.actions-run.lock` (§14 item 12).

## 4 Retry table

| After attempt | Outcome | Next |
|---|---|---|
| any | done | `done`, `finished_at`, `detail` |
| any | permanent failure | `failed` at once, `last_error` |
| 1 | transient | `pending`, next attempt in 1 min |
| 2 | transient | in 5 min |
| 3 | transient | in 30 min |
| 4 | transient | in 2 h |
| 5 | transient | in 6 h |
| 6 | transient | `failed`: "… (gave up after 6 attempts)" |

Six attempts over about 8 h 36 min: the owner's five ssh timeouts in ten minutes would now be survived. Times
are wall-clock (`next_attempt_at`), checked every 30 s while anything waits, so a Mac that slept past a retry
runs it on wake; at launch an overdue one runs at once. Run again resets the count.

## 5 Action A — Run a command (`command`)

Keys: `after_meeting_command` (`"true"` opt-in), `after_meeting_command_path`, `after_meeting_command_timeout_seconds`
(default 120, 5…3600).

- **Executed directly** (`Process`, no shell): the program at the path (a `~` is expanded; it must be an
  absolute path to an executable regular file, a link to one is fine), argument 1 = the meeting folder's
  absolute path. Nothing about the meeting is ever put into a command line by Kleoth. A script needs its `#!`
  line and `chmod +x`. Standard input is empty (closed). The working directory is the meeting folder.
- **Environment** — built from scratch, nothing else of Kleoth's (no API keys, no settings):

  | Variable | Value |
  |---|---|
  | `KLEOTH_EVENT` | `summary.ready` |
  | `KLEOTH_MEETING_DIR` | the meeting folder (also `$1`) |
  | `KLEOTH_MEETING_ID` | the folder name (stable; `kleoth://meeting/<id>` opens it) |
  | `KLEOTH_MEETING_TITLE` | the title, one line |
  | `KLEOTH_MEETING_DATE` | `yyyy-MM-dd` |
  | `KLEOTH_MEETING_STARTED_AT` | ISO 8601, or empty for an old meeting |
  | `KLEOTH_SUMMARY_MD`, `KLEOTH_SUMMARY_JSON`, `KLEOTH_TRANSCRIPT_MD`, `KLEOTH_TRANSCRIPT_JSON`, `KLEOTH_META_JSON` | absolute paths in the folder (the summary and meta always exist; a transcript file can be missing in an imported folder) |
  | `KLEOTH_ATTEMPT` | 1…6 within the round |
  | `KLEOTH_TEST` | `1` only for Settings' Test (and `kleoth actions test`) on the invented sample |
  | `PATH` | `$HOME/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin` |
  | `HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, `LANG`, `LC_ALL`, `LC_CTYPE`, `SSH_AUTH_SOCK` | passed through when set |

  Values are cleaned of control characters (an environment value cannot hold a NUL, and a title is one line).
- **Exit status**: `0` = done (detail `Exit 0`: nothing it printed is kept, §14 item 6); `75` (`EX_TEMPFAIL`) =
  transient, retried per §4; anything else (including death by a signal, which `Process` reports as the
  signal's number) = failed. A timeout terminates its process group (SIGTERM, SIGKILL 2 s later: its children
  too, §14 item 3) and counts as transient. A missing or non-executable program, or a relative path, fails at
  once. The error line = the last non-empty line of stderr, else stdout, scrubbed, prefixed `Exit N: `, ≤ 160
  characters. Output is kept to its last 64 KB per pipe.
- **Test**: writes an invented sample meeting (`AfterMeetingSample`: "Sample meeting (Kleoth test)", two
  invented people, two action items, six transcript lines) into a fresh temporary folder, runs the command on
  it with `KLEOTH_TEST=1` and the configured timeout, shows the outcome line, and deletes the folder. It runs
  the real program: a script that sends meetings somewhere should skip a test run (`[ -n "$KLEOTH_TEST" ] &&
  exit 0`) or send it — the caption says so.
- **Example**: `docs/examples/after-meeting-copy-summary.sh` (copies the summary into a folder, generic),
  documented in `docs/after-meeting.md` with every variable and exit code.

## 6 Action B — Action items to Apple Reminders (`reminders`)

Keys: `after_meeting_reminders` (`"true"` opt-in), `after_meeting_reminders_list` (a list's identifier; empty =
a list called "Kleoth", created when first needed), `after_meeting_reminders_everyone` (`"true"` = every
action item; default: the user's own and unassigned ones).

- **Which items**: owner (trimmed, case-insensitive) is the user — `speakers.json`'s `speaker_0` name, the
  Settings name (`user_name`), "You" or "Me" — or nobody (`unassigned`, empty, or what `SummaryContent` calls
  no owner). Duplicates by key are one reminder.
- **Reminder**: title = the task (one line, ≤ 250 chars); notes = "<meeting title> · <yyyy-MM-dd>", the owner
  when it is not the user, "Due: <due>" when the summary has a due text, and the `kleoth://meeting/<id>` link;
  `url` = the same link; a due date only when `due` is a plain `yyyy-MM-dd` (a date, no time). Nothing else.
- **Idempotent**: each created reminder's id is recorded under its `item_key`. A run creates reminders only for
  keys not recorded yet, saved as it goes, so a run that fails at item 3 keeps items 1–2 and the retry adds only
  3. Kleoth never edits, completes or deletes a reminder: one the user completed or deleted is not made again;
  after a re-summarize, Run again adds only the new or reworded tasks and leaves the old reminders alone.
- **The list**: the picked list by identifier; gone → failed ("The Reminders list picked in Settings is gone:
  pick another."). Default: a writable reminder list titled "Kleoth", else a new one in the source of the
  default reminders list. No items for the user → done ("No action items for you"), no list made.
- **Access**: `requestFullAccessToReminders` (macOS 14) — Reminders has no write-only level (only events do;
  TN3152), so full access is the least that works, and it is also what lets Kleoth find its list.
  `NSRemindersFullAccessUsageDescription` in Info.plist. Asked only when the user turns the switch on (the
  switch stays off if access is refused, with the way to System Settings); never in demo mode; a run without
  access fails at once ("Kleoth has no access to Reminders…"). Every EventKit call runs on `ReminderStore`'s own
  serial queue with one long-lived `EKEventStore` (the `CalendarStore` idiom), never on the main thread.
- **Errors**: a save that fails is transient (iCloud, a busy store); access and a gone list are permanent.
- The decisions are pure (`AfterMeetingReminders`, behind `RemindersBackend`) and tested with a fake store;
  EventKit itself is not exercised by tests and no real reminder was made on the build Mac (§11).

## 7 Action C — A note in a notes folder (`notes`)

Keys: `after_meeting_notes` (`"true"` opt-in), `after_meeting_notes_folder`, `after_meeting_notes_file_name`
(default `{date} {title}`; tokens `{date}` yyyy-MM-dd, `{time}` HH-mm, `{title}`, `{id}`),
`after_meeting_notes_transcript` (`"true"` adds the transcript).

- **Format** (the old Raycast "Save Latest to Obsidian" copied `summary.md` whole; this keeps that body and adds
  front matter):

  ```markdown
  ---
  title: "Weekly sync"
  date: 2026-12-06
  started: 2026-12-06T14:02:11+01:00
  participants:
    - "Alex Example"
  tags:
    - kleoth
    - meeting
  kleoth_meeting: "meeting-2026-12-06-140211"
  ---

  # Weekly sync
  …MarkdownRenderer's summary: TL;DR, Summary, Action Items as `- [ ] @owner — task`, highlights…
  ## Transcript            (only with the option)

  [Open in Kleoth](kleoth://meeting/meeting-2026-12-06-140211)
  ```

  YAML strings are double-quoted with `\` and `"` escaped and control characters dropped.
- **File name**: the pattern filled in, then made one safe path component: a run of `/ \ : * ? " < > | # ^ [ ]`
  (separators, what Windows and cloud sync refuse, what breaks an Obsidian link) becomes `-`, or ` - ` when a
  space touches it ("Roadmap: Q1 / Q2" → "Roadmap - Q1 - Q2"), and nothing at either end; control characters
  go, whitespace collapses, leading dots and spaces go, at most 150 characters; empty → the meeting id; `.md`
  added. The result is checked to sit directly in the folder. A title can never reach
  another folder.
- **Never over a file Kleoth did not write unchanged**: the record keeps the note's file name and the SHA-256
  of what was written. A rerun rewrites that file only while its bytes still hash the same (the name stays,
  even after a rename, so links to it keep working). A note the user edited is kept and the new one is written
  next to it as `… (2).md` (detail says so); the record then follows the new file. A name taken by anything
  else (another meeting's note, a file of the user's, a link) gets the next free ` (n)` up to 99, else the
  action fails. New files are created with `O_EXCL` (`.withoutOverwriting`), a rewrite goes through a temporary
  file and `rename`.
- **Errors**: no folder set, or the name cannot be made → failed; the folder missing (an unmounted disk, iCloud
  not synced yet) → transient; another write error → failed.

## 8 Action D — Webhook (`webhook`)

Small enough to fit: one POST, the same retry rules. Keys: `after_meeting_webhook` (`"true"` opt-in),
`after_meeting_webhook_url`, `after_meeting_webhook_transcript` (`"true"` adds the transcript), and the secret
`after_meeting_webhook_secret` (the app's Keychain item; `config.json` for the CLI, like the API keys).

- **URL**: `https://`, or `http://` to `localhost`, `127.0.0.1` or `[::1]` only (a local n8n). Anything else
  fails at once. Redirects are not followed (a 3xx fails: it could carry the body somewhere else).
- **Body** (`application/json`, sorted keys):
  `{"event":"summary.ready","version":1,"delivery":"<id>","meeting":{"id","title","date","started_at","duration_seconds","participants","language","transcript":"on-device|cloud","link"},"summary":{"title","tldr","overview","action_items":[{"owner","task","due"}],"per_speaker_highlights":[{"speaker","highlights"}]},"summary_markdown":"…","transcript_markdown":"…"}`
  — `transcript_markdown` only with the option; `summary_markdown` is the summary without the transcript; the
  duration comes from the audio file. No audio, no cost, no calendar ids, notes or addresses.
- **Headers**: `X-Kleoth-Event: summary.ready`, `X-Kleoth-Delivery: <UUID>` (made with the round, `delivery_id`
  in `actions.json`: the same for every attempt of a round, so receivers can drop a repeat; new for Run Again), `X-Kleoth-Timestamp: <Unix s>`, and with a
  secret `X-Kleoth-Signature: sha256=<hex HMAC-SHA256(secret, "<timestamp>.<body>")>`. Settings can generate a
  random 32-byte secret.
- **Outcome**: 2xx = done ("HTTP 204"); 408, 425, 429, 5xx, a timeout (30 s) or a network error = transient;
  any other status = failed ("HTTP 404"). `Retry-After` can lengthen a retry's wait up to the table's last step;
  the reply is read to 4 KB at most and a failure keeps one scrubbed line of it (≤ 80 characters). Its own ephemeral session that never waits for connectivity (the
  default transport would hang with no server: CLAUDE.md gotcha).

## 9 Surfaces

- **History**: a small caption-size mark (`exclamationmark.arrow.circlepath`, the failure tint, no pill) on a
  meeting row whose actions include a `failed` one; its tooltip names which.
- **Meeting page**: "After this meeting" under the player when the meeting has a summary and any action is on or
  ever ran: one row per action — name, state ("Done · 14:02 — 2 reminders added", "Failed — <line>", "Trying
  again at 14:35 (attempt 2 of 6)", "Running…", "Not run", "Off in Settings") and Run / Run again. Collapsed
  to one line when everything is done; open when anything failed, waits or runs.
- **Settings → After a Meeting** (a page of its own, under Meetings): one section per action with its switch,
  fields, a caption that says what leaves the Mac, and the last result across all meetings ("Last: Failed ·
  6 Dec 22:40 · Weekly sync — Exit 75: …"). No illustration. Captions:
  - Notes folder: nothing leaves the Mac unless that folder syncs (iCloud Drive, Obsidian Sync).
  - Reminders: reminders sync through your iCloud account like any other.
  - Webhook: the summary (and the transcript, if on) goes to that URL.
  - Command: a command can do anything you can — read every meeting, send it anywhere. Test runs it for real.
- **`kleoth://meeting/<id>`** (new verb): opens History on that meeting (`openInHistory`); the id must be a
  plain folder name under the meetings folder. Used by reminders, notes and webhooks.
- **CLI**: `kleoth actions status [<meeting>] [--json]`, `kleoth actions run <meeting> [--action id]
  [--command path] [--timeout s]` (a round by hand, one attempt, recorded like Run again; Reminders refused:
  they need the app's access), `kleoth actions test --command path` (the sample meeting).

## 10 Error matrix

| Situation | Action | Result |
|---|---|---|
| Program missing / not executable / a folder / not absolute | command | failed, naming which |
| Exit 0 / 75 / other / signal | command | done / retry / failed / failed |
| Timeout | command | retry; killed (SIGTERM, then SIGKILL) |
| No summary.json | any | failed: "This meeting has no summary yet." |
| No Reminders access | reminders | failed (permanent) |
| Picked list gone | reminders | failed |
| Save error mid-list | reminders | retry; the ones made are kept |
| No items for the user | reminders | done, no list made |
| Folder not set | notes | failed |
| Folder missing | notes | retry |
| Name taken / user edited | notes | written as `… (n).md`, done |
| 99 names taken | notes | failed |
| URL not https/localhost | webhook | failed |
| 2xx / 3xx / 408,425,429,5xx / other 4xx | webhook | done / failed / retry / failed |
| Network down, timeout | webhook | retry |
| Action switched off while pending | any | stays pending, "Off in Settings", resumes when on |
| Quit mid-run | any | counted attempt; resumes at launch |
| Meeting deleted | any | nothing runs, nothing shown |
| Demo launch | all | never runs, never asks for access, writes nothing |

## 11 Privacy

- Every action is off until the user turns it on; nothing runs for older meetings unless asked.
- What leaves the Mac is what the user pointed it at: a notes folder (local), Reminders (their iCloud), a URL
  (summary, transcript only with its switch), a command (anything the user's program does).
- `actions.json` holds states, times, ids, hashes, the note's file name and the action's own result line —
  never summary or transcript text. The log (`AfterMeeting` category) names action ids, states and folder
  names; error lines go `.private`.
- The command gets a clean environment: no API keys, no Kleoth settings. Meeting values only as variables
  and one argument (the folder path), never inside a shell string.
- The webhook secret lives in the Keychain item (app) or `config.json` (CLI); it is never printed, logged or
  written to `actions.json`.
- Tests and docs use invented meetings only.

## 12 Manual checklist (not yet run)

1. Settings → After a Meeting: each switch, field and caption reads right, light and dark; the page fits.
2. Notes: pick a vault folder; summarize a meeting; the note appears with front matter; edit it; Run again →
   `… (2).md`, the edited one untouched; rename the meeting, Run again → same file name rewritten.
3. Reminders: turn on → the system prompt; deny → the switch stays off with the way to System Settings; allow →
   "Kleoth" list appears on the first run; Run again adds nothing; reword an item, Run again adds one; the
   `kleoth://` link in the reminder opens History on the meeting.
4. Webhook: a local receiver (`nc -l 8787` or n8n) gets the body and headers; verify the signature with the
   doc's snippet; stop the receiver → "Trying again at …", start it → done.
5. Command: point it at the example script; Test shows the outcome; a script that exits 75 retries (watch
   `next_attempt_at`), one that exits 1 fails and History shows the mark; quit mid-wait, relaunch → resumes.
6. The owner's send script (`$1` = folder) works unchanged as the command (the owner runs this, not a build
   session); `KLEOTH_TEST` guard added to it for the Test button.
7. A Sparkle update offered while a command runs installs only after it finishes.
8. `kleoth actions status` / `run` / `test` on an invented folder.
9. Protected folders (§14): pick a notes folder in `~/Documents` (or iCloud Drive) on a Mac where Kleoth has no
   Files and Folders grant: either macOS asks, or the note fails at once naming the folder (never "isn't there",
   never retried for 8 hours); allow it in System Settings, Run again → written. The example script with `DEST`
   moved into Documents fails the same way ("Operation not permitted", exit 1); its default (`~/Kleoth Summaries`)
   works without any grant.
10. Quit Kleoth while a command (`sleep 600` in a script, with a child of its own) runs: both processes are gone
    after the quit, `actions.json` shows the round pending, the next launch runs it again; quit during Test → no
    `kleoth-after-meeting-test-*` folder left in `$TMPDIR`.
11. Reminders with an Exchange (or another account that refuses new lists) as the default: the Kleoth list is
    made in iCloud, else On My Mac.

## 13 Decisions

- **Re-summarize does not run actions again.** A re-summarize is often a fix (a better model, Scribe after
  on-device); sending a second copy everywhere by default would be noise. Run again is one click.
- **A failure is visible but quiet**: History's mark and the page; no notification (the brief: no spam).
- **Six attempts over ~8.6 h, then failed**: long enough for a VM or a Wi-Fi outage, short enough that a broken
  script is reported the same day.
- **Reminders: never edit or delete.** Once made, a reminder is the user's.
- **Notes: keep the first file name**; write next to an edited note instead of skipping, so a Run again always
  produces the current note.
- **Webhook kept**: about 150 lines in Core with tests; the same engine and retry table.
- **Settings page of its own**: Meetings is already eight sections long.
- **No JSON on stdin** for the command: the files are there and the variables name them; stdin stays empty.

## 14 Review round (2026-12-06)

An independent review found the branch not mergeable. Each finding, what changed, and its pin (tests in
`AfterMeetingReviewTests`, `ActionsCLITests`, `AfterMeetingSettingsTests`, and the real-process ones in
`AfterMeetingProcessTests`, one `.serialized` suite so their children don't starve the rest of the run on a slow
CI runner; red first for 1, 2, 4, 5, 7, 8, 10, 13, checked again by undoing each fix at once: every pinned test
failed, then passed with the fixes back).

1. **A timeout read as `Exit 15`** (MAJOR). When the child's exit won the race against the timeout task's throw,
   the run returned status 15 → permanent. `ProcessBox` now sets `timedOut` before `terminate()` and the runner
   throws `ProviderError.timedOut` whenever it is set, whoever wins. Pinned on real processes: 48 concurrent
   `sleep 30` runs, and a test-only race window that lets the exit land first (red before).
2. **No cap before running** (MAJOR). A round whose attempts never finished (a quit, a crash mid-run) ran forever.
   A pending round already at 6 attempts is now failed without running: "Stopped after N attempts that did not
   finish (did Kleoth quit or crash while it ran?)".
3. **A timeout or a quit left the command running.** The child is its own process-group leader (Foundation does
   it; probed on 26: pgid == pid); TERM and the 2 s KILL go to the group (`killpg`), so its children die too.
   `applicationWillTerminate` calls `AfterMeetingController.shutdown()` synchronously: `ProcessGroupRegistry.stopAll`
   (TERM, 0.5 s, KILL; no new run starts), the round stays pending (counted before it ran) for the next launch;
   a Test's sample folder is deleted then, and any left over at launch.
4. **Unbounded output.** `PipeCollector(limit:)` keeps draining and holds the last 64 KB per pipe
   (`AfterMeetingCommand.outputLimit`; every after-meeting run goes through `AfterMeetingCommand.runner`).
5. **`kleoth actions run` left a pending retry** the app would then run with ITS settings. The CLI runs with
   `retries: false`: a transient is recorded failed "(… run it again by hand)" and still exits 75. (Simpler than
   marking CLI rounds.)
6. **Program and receiver text in `actions.json` and Settings.** A success keeps only `Exit 0` / `HTTP 2xx`. A
   failure keeps one line: the last of stderr (else stdout) or of the first 4 KB of the reply, credentials
   (`token=…`, `Bearer …`), 32+ character runs and addresses removed (`PersonalContextPrompt.scrubbed`), ≤ 160
   characters for a command, ≤ 80 for a reply. Docs and both captions say so.
7. **Webhook.** `Retry-After` (seconds or an HTTP date) lengthens the table's wait, never past its last step
   (6 h). The reply is read through `CappedTransport` (`bytes(for:)`, stops at 4 KB and cancels). The delivery id
   is a UUID made with the round (`delivery_id` in `actions.json`): constant across its retries, new for Run Again
   (it was `<id>.<queued second>`: a Run Again in the same second reused it).
8. **"Must be a full path" never fired**: `URL(fileURLWithPath:)` resolved a relative path against the cwd. Both the
   command and the notes folder now validate the string after `~` expansion; a relative one is refused (Settings
   shows the problem too).
9. **Config layering.** `config.json` still shows through for a key the app never set (documented plainly in
   `docs/after-meeting.md`). A key the app set wins, `"false"` and a cleared field included: the Keychain item drops
   an empty string, so a cleared field is stored as `AfterMeetingSettings.clearedValue` (one space, read back empty).
10. **Bare e-mail addresses.** Everything that leaves the Mac or lands in a note goes through
    `AfterMeetingMeeting.shareable`: every address anywhere (participants, owners, speakers, summary and transcript
    text) → its local part, as summaries do (`Summarizer.participantName`), and metadata limited to title, date,
    start, participants, language and tier (no calendar notes, ids, attendees, cost or personal context). The
    webhook's `transcript_markdown` is rendered from that, not read from `transcript.md`. Reminders' title and
    notes too. Pinned by `personalContextStaysOnThisMac` (webhook body, note, reminder).
11. **A mark that couldn't be cleared.** History marks only failures of actions that are on
    (`failedActions(among:)`) and not dismissed; the meeting page has Dismiss (`dismissed_at`; the entry stays and
    nothing restarts; a new round clears it).
12. **Two processes on one meeting.** `.actions-run.lock` (`flock`, non-blocking) is held across an attempt: the
    other process gets `runningElsewhere` (the app looks again in 60 s, the CLI says so and exits 75, before
    making a round). Every read-modify-write of `actions.json` runs under `.actions.lock` (`flock`, blocking;
    separate files because the atomic write replaces the inode). The final write merges: a round started
    meanwhile is kept, with what this attempt made (reminders, note).
13. **An undecodable entry counted as absent** (a newer Kleoth's state): the automatic start would repeat it.
    "Has run" = the key is present; the entry is kept verbatim on every other write, shown as failed, and its
    reminders, note file and hash are carried into a Run Again (no duplicate reminders).
14. **"On every path"** was wrong: `kleoth summarize` and the summarize-meeting skill trigger nothing. The doc,
    CHANGELOG and the controller's comment say the app's paths and point at `kleoth actions run`.
15. **Protected folders.** `stat`/`access` EACCES/EPERM on the notes folder, and a write failing with them, is a
    permanent failure naming the folder and System Settings → Files and Folders (was "isn't there", retried for 8 h).
    The example script defaults to `~/Kleoth Summaries` and says why. §12 item 9.
16. **Reminders.** The Kleoth list goes to the default list's account, else iCloud, else On My Mac, else a clear
    failure. Before creating, `RemindersBackend.remindersMade(inList:link:)` finds reminders already carrying the
    meeting's link (completed ones too): one made whose record write failed is adopted, not made again; a failed
    record write now stops the round as transient instead of being ignored.
17. **Hangs.** The note write runs on a GCD thread under `withDeadline` (60 s); the Reminders round under
    `withDeadline` (120 s). Both give a transient.
18. **Old meetings.** Documented: re-summarizing or fully transcribing an old meeting in the app runs, for the first
    time, the actions turned on since.
19. **An unreadable previous note** (iCloud-evicted, locked) was treated as gone and a `(2)` written. Now transient:
    "Couldn't read …", and an evicted one (`.<name>.icloud` present) is asked to download first.

Not verified here (no real Reminders on the build Mac, no UI scripting of the running app): the source fallback
and the link search in `ReminderStore` against EventKit, the quit path in the real app, and every new surface by
eye (Dismiss, the problem lines, the captions). §12 items 9–11.
