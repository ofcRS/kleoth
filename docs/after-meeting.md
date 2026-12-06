# After a meeting: notes, Reminders, a webhook, your own command

When a meeting's summary is ready, Kleoth can do four things with it, each with its own switch in
**Settings → After a Meeting**, each off until you turn it on:

- **Notes folder**: one Markdown note per meeting in a folder you pick (an Obsidian vault, or any folder).
- **Reminders**: the meeting's action items as reminders in a Reminders list.
- **Webhook**: the meeting's summary as signed JSON, posted to a URL of yours (n8n, Zapier, your own server).
- **Command**: a program or script of yours, run with the meeting's folder.

[Back to meetings](meetings.md) · [Back to the README](../README.md)

## When they run

- Right after a summary is written, on every path: after a recording, after **Fully transcribe**,
  after **Transcribe on device**, and after **Summarize**.
- **Once per meeting.** An action runs by itself only for a meeting it has never run for. Summarizing
  a meeting again does not send it again. **Run Again** on the meeting page does.
- Turning an action on does not run it for older meetings. Open one and click **Run** to do that.
- In the background, one meeting and one action at a time. They never hold up a transcription, and an
  update waits until a running action has finished.

## When something fails

A failure that may pass (no network, a server busy, a folder on a disk that is not mounted, a
command that exits 75) is tried again: after 1 minute, 5 minutes, 30 minutes, 2 hours and 6 hours.
Waiting retries survive a quit and resume at the next launch. After the sixth attempt, or at once
for a failure that waiting will not fix (a wrong path, no access, HTTP 404), the action is marked
**failed**:

- History shows a small mark on the meeting; its tooltip names the action.
- The meeting page's **After this meeting** lists each action with what happened, the error line, and
  **Run Again**.
- Settings shows each action's last result.

There are no notifications. Each meeting folder records its actions in `actions.json`: the state,
attempts, times, the last error line, and the ids of what was made (reminders, the note's file name).
Never summary or transcript text.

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

## Reminders

- Your own action items and unassigned ones become reminders. **Everyone's action items** adds the
  others' too. "Yours" means owned by you: the name set in Settings, the name of your microphone's lane
  in the meeting, "You" or "Me".
- Each reminder: the task as its title; the meeting's title and date, the owner (when not you), the
  due text and a `kleoth://` link in its notes. A due date is set when the summary has a plain date.
- **The list**: a list you pick, or a list called "Kleoth", made the first time it is needed.
- **Each item once.** Kleoth remembers which items it added. Run Again adds only new or reworded items.
  Kleoth never changes, completes or deletes a reminder: one you deleted stays deleted.
- Kleoth asks for access to Reminders when you turn this on. macOS has no "add only" access for
  reminders, so it is full access; Kleoth uses it to find its list and add reminders.
- `kleoth actions run` (the command line) cannot add reminders: the access belongs to the app.

## Webhook

`POST` to your URL, `Content-Type: application/json`. The URL must be `https://`, or `http://` to
this Mac (`localhost`, `127.0.0.1`, `[::1]`). Redirects are not followed.

```json
{
  "event": "summary.ready",
  "version": 1,
  "delivery": "meeting-2026-01-15-100000.1768471200",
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
| `X-Kleoth-Delivery` | the same for every retry of one send: drop a repeat |
| `X-Kleoth-Timestamp` | Unix seconds when this attempt was sent |
| `X-Kleoth-Signature` | `sha256=` + hex HMAC-SHA256 of `<timestamp>.<body>` with your signing secret (only when one is set) |

Answer 2xx when you have it. 408, 425, 429 and 5xx (and no answer within 30 s) are tried again; any
other status fails. Settings can generate a signing secret; it is kept in Kleoth's Keychain item.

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
| `0` | done; the last line it printed shows as the result |
| `75` | try again later (`EX_TEMPFAIL`): a host asleep, a disk not mounted |
| anything else | failed; the last line of its error output (else its output) shows as the error |

A command that runs past its timeout is stopped and tried again later. **Test** runs your program for
real on an invented sample meeting in a temporary folder, with `KLEOTH_TEST=1`: a script that sends
meetings somewhere should check that variable.

A command can do anything you can, with any meeting. Only point it at a program you trust.

Example: [`examples/after-meeting-copy-summary.sh`](examples/after-meeting-copy-summary.sh) copies
each summary into one folder. An existing script that takes the meeting folder as its first argument
works as it is; add a `KLEOTH_TEST` check so **Test** doesn't send the sample.

## From the command line

`kleoth` reads the same settings from `~/.config/kleoth/config.json` (`after_meeting_*` keys; the app
keeps its own in its Keychain item).

```bash
kleoth actions status                       # every meeting with actions; --failed, --json
kleoth actions status 2026-01-15            # one meeting
kleoth actions run 2026-01-15 --action command --command ~/bin/send-meeting   # one attempt, recorded
kleoth actions run 2026-01-15 --action notes --notes-folder ~/Notes/Meetings
kleoth actions test --command ~/bin/send-meeting   # the invented sample meeting, KLEOTH_TEST=1
```

`run` exits 0 when done, 75 when an attempt is to be retried, 1 when one failed. It runs once and
does not wait to retry; the app retries a waiting action when that action is on there.

`config.json` keys: `after_meeting_command` (`"true"`), `after_meeting_command_path`,
`after_meeting_command_timeout_seconds`, `after_meeting_notes` (`"true"`), `after_meeting_notes_folder`,
`after_meeting_notes_file_name`, `after_meeting_notes_transcript`, `after_meeting_webhook` (`"true"`),
`after_meeting_webhook_url`, `after_meeting_webhook_transcript`, `after_meeting_webhook_secret`,
`after_meeting_reminders` (app only), `after_meeting_reminders_list`, `after_meeting_reminders_everyone`.

## What leaves your Mac

Only what you point it at: a notes folder stays on this Mac unless it syncs; reminders sync through
your iCloud account; a webhook sends the summary (and the transcript, only with its switch) to the URL
you entered; a command does whatever your program does.
