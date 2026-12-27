# Roadmap and notes

Ideas and planned work that are not in progress yet. Newest decisions first. What already shipped is
in `CHANGELOG.md`; the state of work in flight is in `CLAUDE.md` → State.

## Next

- **After a meeting** (2026-12-06, built on `feature/after-meeting`, `docs/plans/2026-12-06-after-meeting.md`):
  the delivery part of the item below, generic and opt-in — a note in a notes folder, action items to
  Reminders, a signed webhook, and a command run with the meeting folder (`$1`), each once per meeting,
  retried with backoff (also across launches), failures marked in History; `kleoth actions`. Waiting on:
  the Settings page and the meeting page by eye, the Reminders prompt and a real reminder, a real
  meeting through each action (design §12).
- **A meeting goes to the agent thread when it is finished.** After the summary is written, Kleoth
  hands the transcript and the summary to a receiver, so the task tracker updates itself instead of
  by hand. The receivers are the development virtual machines (one per Mac), each running T3 Code
  with a "meeting" thread; `t3 thread send <thread> -` takes a message on stdin. The delivery is now
  After a meeting's command (the owner's existing send script, `$1` = the folder, a `KLEOTH_TEST`
  guard for Test), which replaces the launchd poll and adds retries and a visible failure. Still open:
  an in-app T3 push (thread per machine, which Mac sends where) reusing "Check that"'s
  `LiveCheckRemote`, `T3Agent` and shared ssh connection, if the command is not enough.
- **`kleoth mcp`.** A stdio MCP server over the meetings on disk (list, read a transcript, read a
  summary). Built on `feature/meetings-mcp` (2026-12-06, `docs/plans/2026-12-06-meetings-mcp.md`), with
  on-device full-text search; waiting on a run from a real AI app.

## Later

- **A self-hosted cloud.** The front end on the user's own virtual machine, everything routed and
  scraped through the back end; used to synchronize between devices, and more. Not a priority
  (2026-11-18). Design first: what syncs (meetings only, or dictations, settings and audio too), one
  user or several, how the Macs authenticate.
- **A microphone option that follows the call app's input** (`kAudioProcessPropertyDevices`,
  unprobed), for a headset that connects badly.
- **A Notification Center notice for an update.** Today the notice is in the app only; this needs a
  new permission prompt.
- **Meetings and screen recordings still open the microphone with `AVAudioEngine`:** on macOS 27, with a
  Bluetooth headset another app holds, the start blocks the app for 3 s and the microphone's first 3 s are
  lost; in a meeting the microphone's side is then 3 s early against the other side. Move `MicCapture` and
  `MicrophoneSource` to `InputUnit`, as dictation (2026-12-27).
- **A 96 kHz / 88.2 kHz USB microphone leaves an empty `mic.m4a`:** the AAC encoder opens a file above
  48 kHz and then refuses every write (-66567, probed). Resample the microphone lane to 48 kHz first.
- Back up the "Kleoth Self-Signed" certificate (the update key is in 1Password since 2026-11-17).
- Push the Homebrew tap.
