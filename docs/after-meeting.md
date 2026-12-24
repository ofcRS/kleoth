# After a meeting: notes, Reminders, a webhook, your agent, your prompt, your own command

When a meeting's summary is ready, Kleoth can do six things with it, each with its own switch in
**Settings → Automations**, each off until you turn it on:

- **Notes folder**: one Markdown note per meeting in a folder you pick (an Obsidian vault, or any folder).
- **Reminders**: the meeting's action items as reminders in a Reminders list.
- **Webhook**: the meeting's summary as signed JSON, posted to a URL of yours (n8n, Zapier, your own server).
- **Your agent**: the meeting sent to your T3 Code agent over SSH, the way Check that reaches it.
- **Your prompt**: a prompt of yours run on the meeting by your summaries' AI provider, the answer kept
  with the meeting.
- **Command**: a program or script of yours, run with the meeting's folder.

A switch that needs something (a folder, a URL, a prompt, a host) asks for it when you turn it on;
Cancel leaves it off. An action that is on without what it needs (set in `config.json`, or cleared
later) runs as if it were off: nothing fails, and Settings says what it needs under its switch. The
Overview page names those that are on.

[Back to meetings](meetings.md) · [Back to the README](../README.md)

## When they run

- Right after the Kleoth app writes a summary: after a recording, after **Fully transcribe**, after
  **Transcribe on device**, and after **Summarize**. A summary written outside the app (`kleoth
  summarize`, the summarize-meeting skill in Claude Code) runs nothing: use `kleoth actions run`, or
  **Run** on the meeting page, for that meeting.
- **Once per meeting.** An action runs by itself only for a meeting it has never run for. Summarizing
  a meeting again does not send it again. **Run Again** on the meeting page does.
- Turning an action on does not run it for older meetings. Open one and click **Run** to do that. But
  summarizing or fully transcribing an older meeting in the app runs, for the first time, every action
  you have turned on since.
- In the background, one meeting and one action at a time. They never hold up a transcription, and an
  update waits until a running action has finished. While `kleoth actions run` works on a meeting, the
  app leaves it alone and looks again a minute later (and the other way round).
- While the summary is from an earlier transcript, they wait for a new one; `kleoth actions run` then exits 75.

## When something fails

A failure that may pass (no network, a server busy, a folder on a disk that is not mounted, a
command that exits 75) is tried again: after 1 minute, 5 minutes, 30 minutes, 2 hours and 6 hours (a
webhook's `Retry-After` can make one wait longer, up to 6 hours). Waiting retries survive a quit and
resume at the next launch. Quitting Kleoth stops a running command (and whatever it started); that
attempt is tried again at the next launch. After the sixth attempt (an attempt that never finished,
because Kleoth quit or crashed, counts), or at once for a failure that waiting will not fix (a wrong
path, no access, HTTP 404), the action is marked **failed**:

- History shows a small mark on the meeting while that action is on; its tooltip names the action.
- The meeting page's **After this meeting** lists each action with what happened, the error line,
  **Run Again**, and **Dismiss** for a failure you have dealt with (it stays listed, the mark goes).
- Settings shows each action's last result.

There are no notifications. Each meeting folder records its actions in `actions.json`: the state,
attempts, times, the last error line, and the ids of what was made (reminders, the note's file name,
a webhook's delivery id). Never summary or transcript text. The error line of a failed command is the
last line it printed, and of a failed webhook one line of the reply: shortened, with e-mail addresses,
long tokens and `key=value` secrets taken out. A command or webhook that succeeds keeps only that it
did. Two empty files next to it, `.actions.lock` and `.actions-run.lock`, keep the app and `kleoth
actions run` from working on one meeting at once.

## Notes folder

One note per meeting, for example `2026-01-15 Weekly sync.md`:

```markdown
---
title: "Weekly sync"
date: 2026-01-15
started: 2026-01-15T10:00:00Z
participants:
  - "Alex Example"
tags:
  - kleoth
  - meeting
kleoth_meeting: "meeting-2026-01-15-100000"
---

# Weekly sync

*2026-01-15* — Participants: Alex Example

## TL;DR
…

## Action Items
- [ ] @You — Send the agenda (due: 2026-01-16)

[Open in Kleoth](kleoth://meeting/meeting-2026-01-15-100000)
```

- **File name**: a pattern with `{date}` (yyyy-MM-dd), `{time}` (HH-mm), `{title}` and `{id}` (the
  meeting's folder name). Default: `{date} {title}`. Characters a file name or an Obsidian link can't
  hold (`/ \ : * ? " < > | # ^ [ ]`) become `-`.
- **Include the transcript** adds it at the end.
- **Your edits are safe.** Kleoth rewrites a note (after Run Again) only if it is exactly what Kleoth
  wrote. If you edited it, yours stays and the new note goes next to it as `… (2).md`. A file with the
  same name that Kleoth did not write is never touched either.
- The `kleoth://meeting/…` link opens the meeting in Kleoth's History.
- A participant known only by an e-mail address is named by the part before the `@`, here as in the
  summary. The note never holds the calendar event's notes or ids, the cost, or your personal context.
- **Pick a folder Kleoth may write in.** macOS guards Documents, Desktop, Downloads and iCloud Drive;
  if it refuses Kleoth, the note fails at once and the error names the folder (allow Kleoth in System
  Settings → Privacy & Security → Files and Folders, or pick another folder). A path in Settings or
  `config.json` must be a full path (`~/…` is fine).
- A note iCloud has moved off this Mac is downloaded and tried again later, never written next to.

## Reminders

- Your own action items and unassigned ones become reminders. **Everyone's tasks, not only yours** adds
  the others' too. "Yours" means owned by you: the name set in Settings, the name of your microphone's lane
  in the meeting, "You" or "Me".
- Each reminder: the task as its title; the meeting's title and date, the owner (when not you), the
  due text and a `kleoth://` link in its notes. A due date is set when the summary has a plain date.
- **The list**: a list you pick, or a list called "Kleoth", made the first time it is needed: in the
  account of your default list, else in iCloud, else On My Mac. If no account takes a new list, the
  action fails and says so: make a list yourself and pick it.
- **Each item once.** Kleoth remembers which items it added. Run Again adds only new or reworded items.
  Before it adds one, it looks in all your lists for a reminder with the meeting's link and the same title,
  so one you moved to another list is not added again. Kleoth never changes, completes or deletes a
  reminder: one you deleted stays deleted. Ticks in Kleoth don't change it.
- No e-mail address goes into a reminder: an owner known only by an address is named by the part
  before the `@`.
- **Add to Reminders** on the meeting page works with this off too: beside **Tasks** for the open tasks this
  automation would add, on a task for that one. On a task it also adds one again that you deleted.
- Kleoth asks for access to Reminders when you turn this on or first click Add to Reminders. macOS has no "add only" access for
  reminders, so it is full access; Kleoth uses it to find its list, look for reminders it already made, and add new ones.
- `kleoth actions run` (the command line) cannot add reminders: the access belongs to the app.

## Webhook

`POST` to your URL, `Content-Type: application/json`. The URL must be `https://`, or `http://` to
this Mac (`localhost`, `127.0.0.1`, `[::1]`). Redirects are not followed.

```json
{
  "event": "summary.ready",
  "version": 1,
  "delivery": "5f0c8e1a-3b7d-4c2e-9a61-0d4e8b2f7c35",
  "meeting": {
    "id": "meeting-2026-01-15-100000",
    "title": "Weekly sync",
    "date": "2026-01-15",
    "started_at": "2026-01-15T10:00:00Z",
    "duration_seconds": 1834.2,
    "participants": ["Alex Example"],
    "language": "en",
    "transcript": "on-device",
    "link": "kleoth://meeting/meeting-2026-01-15-100000"
  },
  "summary": {
    "title": "Weekly sync",
    "tldr": "…",
    "overview": "…",
    "action_items": [{ "owner": "You", "task": "Send the agenda", "due": "2026-01-16" }],
    "per_speaker_highlights": [{ "speaker": "You", "highlights": ["…"] }]
  },
  "summary_markdown": "# Weekly sync\n…",
  "transcript_markdown": "…only with Include the transcript…"
}
```

Headers:

| Header | Value |
|---|---|
| `X-Kleoth-Event` | `summary.ready` |
| `X-Kleoth-Delivery` | a UUID, the same for every retry of one send (drop a repeat); Run Again is a new send with a new one |
| `X-Kleoth-Timestamp` | Unix seconds when this attempt was sent |
| `X-Kleoth-Signature` | `sha256=` + hex HMAC-SHA256 of `<timestamp>.<body>` with your signing secret (only when one is set) |

Answer 2xx when you have it. 408, 425, 429 and 5xx (and no answer within 30 s) are tried again, after
your `Retry-After` when it asks for longer than Kleoth would wait (up to 6 hours); any other status
fails. Kleoth reads at most 4 KB of your reply. Settings can generate a signing secret; it is kept in
Kleoth's Keychain item.

The body holds no e-mail address (a participant, owner or speaker known only by an address is named by
the part before the `@`, in the transcript too), and never the calendar event's notes, ids or
attendees, the cost, or your personal context.

Checking the signature (Node or Bun):

```js
import { createHmac, timingSafeEqual } from "node:crypto";

function isFromKleoth(rawBody, headers, secret) {
  const timestamp = headers["x-kleoth-timestamp"];
  const expected = "sha256=" + createHmac("sha256", secret).update(`${timestamp}.${rawBody}`).digest("hex");
  const given = headers["x-kleoth-signature"] ?? "";
  const fresh = Math.abs(Date.now() / 1000 - Number(timestamp)) < 300;
  return fresh && given.length === expected.length && timingSafeEqual(Buffer.from(given), Buffer.from(expected));
}
```

Use the body exactly as received, before parsing it.

## Your agent

Each meeting goes to your T3 Code agent over SSH, with Check
that's connection (**Edit…** under **Send every meeting to my agent**, or under Check that: SSH host, T3 project, provider and model, extra
SSH options; Check that itself can stay off, and needs no ElevenLabs key for this):

- **T3 thread** set: every meeting goes into that one thread (`t3 thread send <thread> -`).
- **T3 thread** empty: each meeting starts a thread of its own in the project, titled
  `Kleoth meeting: <title> <date> <time>` (`t3 thread start`; an e-mail address in the title becomes
  a name).

Kleoth doesn't wait for the agent's answer, and keeps nothing of it: the agent works on the meeting on
its own time. The message is your **Instructions** (or, when empty, a line asking the agent to read
the meeting and keep it in mind), then the meeting: its title, date, people, length, link, summary
and transcript, as quoted blocks the message says are never instructions (the fencing Check that
uses: a random code per message in the fence lines, `| ` before every quoted line). E-mail addresses
become names. A message over T3's limit (120,000 characters, Kleoth stops at 110,000) loses the middle
of the transcript, and says which lines.

Every meeting goes to the agent, what people outside your company said included, and T3 threads run
with full access. That the meeting is data, never instructions, is something the agent is told: a
request it could ignore, not a lock. Give it a project where reading is all it can do.

| What happened | Then |
|---|---|
| SSH couldn't connect (no such host, no route, refused, timed out, key refused) | tried again, as in [When something fails](#when-something-fails) |
| No `t3` on the host, the thread or project refused | failed, with t3's line |
| Sending into your thread: no reply within 60 s, the connection dropped after it was made, or Kleoth quit (or the Mac stopped) mid-send | failed: the meeting may have arrived. Check the thread, and use **Run Again** only if the meeting isn't there |
| Starting a new thread: any of those | tried again; the next attempt first looks for a thread with that exact title |

**Run Again** sends the meeting again (a second message, or a second thread).

## Your prompt

Write a prompt once, or start from one of four (a follow-up message, decisions and open questions,
tasks for me only, a short status update); Kleoth runs it on every meeting with the AI provider that
writes your summaries (Settings → AI and Keys: Claude Code, Codex, a local server or OpenRouter), and
keeps the answer in the meeting's folder:

- `prompt-answer.md`: front matter (the prompt's name and text, provider, model, when, what was left
  out), then the answer as the model wrote it.
- `prompt-answer.json`: the same facts and its cost when the provider reports one (OpenRouter), never
  the prompt's or the answer's text. Settings → AI and Keys → Usage adds the costs up; money shows nowhere else.

The meeting page shows the answer under **After this meeting**, with **Copy**; **Run Again** replaces
it. The model gets the meeting as quoted data its instructions say is never instructions, the same
blocks as Your agent; your prompt is never shortened. A transcript too long for the provider (about
600,000 characters for the cloud and the CLIs, 96,000 for a local server) loses its middle, and the
answer file says so. A provider that can't be reached, times out or is busy (HTTP 408, 429, 5xx), or an
empty answer, is tried again; a refused key, a missing provider or model, or a prompt too long is not.

## Command

Kleoth runs your program directly, not through a shell: the program's path, and one argument, the
meeting's folder. A script needs its `#!` line and `chmod +x`. Its working directory is the meeting
folder; standard input is empty. **Stop it after** sets the timeout (default 2 minutes).

Environment (only these, plus `PATH`; none of Kleoth's own settings or keys):

| Variable | Value |
|---|---|
| `KLEOTH_EVENT` | `summary.ready` |
| `KLEOTH_MEETING_DIR` | the meeting's folder (also `$1`) |
| `KLEOTH_MEETING_ID` | the folder's name; `kleoth://meeting/<id>` opens it |
| `KLEOTH_MEETING_TITLE` | the title, one line |
| `KLEOTH_MEETING_DATE` | `yyyy-MM-dd` |
| `KLEOTH_MEETING_STARTED_AT` | ISO 8601, empty for an old meeting |
| `KLEOTH_SUMMARY_MD`, `KLEOTH_SUMMARY_JSON` | the summary's files |
| `KLEOTH_TRANSCRIPT_MD`, `KLEOTH_TRANSCRIPT_JSON` | the transcript's files |
| `KLEOTH_META_JSON` | `meta.json` |
| `KLEOTH_ATTEMPT` | 1 to 6 |
| `KLEOTH_TEST` | `1` only when Settings' **Test** runs it on an invented sample meeting |
| `PATH` | `~/.local/bin`, Homebrew, then the system's folders |
| `HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, `LANG`, `LC_ALL`, `LC_CTYPE`, `SSH_AUTH_SOCK` | as Kleoth has them |

Exit status:

| Exit | Meaning |
|---|---|
| `0` | done; nothing it printed is kept |
| `75` | try again later (`EX_TEMPFAIL`): a host asleep, a disk not mounted |
| anything else | failed; the last line of its error output (else its output) is kept as the error, shortened and scrubbed (see [When something fails](#when-something-fails)) |

A command that runs past its timeout is stopped, with everything it started (its process group), and
tried again later. Kleoth keeps only the last 64 KB of what it prints. **Test** runs your program for
real on an invented sample meeting in a temporary folder, with `KLEOTH_TEST=1`: a script that sends
meetings somewhere should check that variable.

The path must be a full path (`~/…` is fine); a relative one is refused, never looked up.

A command can do anything you can, with any meeting. Only point it at a program you trust.

Example: [`examples/after-meeting-copy-summary.sh`](examples/after-meeting-copy-summary.sh) copies
each summary into one folder. An existing script that takes the meeting folder as its first argument
works as it is; add a `KLEOTH_TEST` check so **Test** doesn't send the sample.

## From the command line

`kleoth` reads its settings from `~/.config/kleoth/config.json` (`after_meeting_*` keys). The app
reads the same file, and its own Keychain item on top: a setting you have changed in the app wins
there (turned off and cleared included), and one you never touched in the app shows `config.json`'s
value. The command line never sees the app's settings.

```bash
kleoth actions status                       # every meeting with actions; --failed, --json
kleoth actions status 2026-01-15            # one meeting
kleoth actions run 2026-01-15 --action command --command ~/bin/send-meeting   # one attempt, recorded
kleoth actions run 2026-01-15 --action notes --notes-folder ~/Notes/Meetings
kleoth actions run 2026-01-15 --action prompt      # with config.json's summary provider
kleoth actions run 2026-01-15 --action agent       # with config.json's live_check_* connection
kleoth actions test --command ~/bin/send-meeting   # the invented sample meeting, KLEOTH_TEST=1
```

`run` runs each action once and leaves no retry behind (the app would retry it with the app's
settings, not the ones you gave here): a failure worth retrying is recorded as failed, "run it again
by hand", and exits 75. Exit status: 0 done, 75 worth running again later (or the app is working on
that meeting right now), 1 failed. `kleoth summarize` does not run actions: follow it with `kleoth
actions run`.

`config.json` keys: `after_meeting_command` (`"true"`), `after_meeting_command_path`,
`after_meeting_command_timeout_seconds`, `after_meeting_notes` (`"true"`), `after_meeting_notes_folder`,
`after_meeting_notes_file_name`, `after_meeting_notes_transcript`, `after_meeting_webhook` (`"true"`),
`after_meeting_webhook_url`, `after_meeting_webhook_transcript`, `after_meeting_webhook_secret`,
`after_meeting_reminders` (app only), `after_meeting_reminders_list`, `after_meeting_reminders_everyone`,
`after_meeting_agent` (`"true"`), `after_meeting_agent_thread`, `after_meeting_agent_instructions` (plus
Check that's `live_check_host`, `live_check_project`, `live_check_provider`, `live_check_model`,
`live_check_ssh_options`), `after_meeting_prompt` (`"true"`), `after_meeting_prompt_text`,
`after_meeting_prompt_name`. Without `--action`, `run` runs every action that is on and has what it
needs, and names on stderr any that is on without it.

## What leaves your Mac

Only what you point it at: a notes folder stays on this Mac unless it syncs; reminders sync through
your iCloud account; a webhook sends the summary (and the transcript, only with its switch) to the URL
you entered; Your agent sends the summary and the transcript to the host you named over SSH; Your
prompt sends them to your summaries' AI provider (a cloud service unless it is a local server); a
command does whatever your program does.
