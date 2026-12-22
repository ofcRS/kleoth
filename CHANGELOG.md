# Changelog

All notable changes to Kleoth are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- Windows and controls use the current macOS look on macOS 26 and 27.

### Fixed

- The History window can be made shorter when nothing is selected.

## [0.9.0] — 2026-12-17

### Changed

- **Covers now send product, project, customer and brand names to the image engine.** Kleoth checks each scene for the names of the meeting's participants and takes out any it finds. If you have covers turned on, this applies from this version on, without asking again: to show what a meeting was about, the scene that goes to the image engine (OpenAI through Codex, or OpenRouter; a local server keeps it on your Mac) can name the meeting's products, projects, customers, companies and brands, and three of the looks can draw one into the picture. Before, it was free of names. To keep names on your Mac, set Settings → Meetings → Covers to a local server, or to Off. When the check finds a participant's name, Kleoth asks for the scene once more, then takes out any name still in it before anything is drawn. Only the meeting's participants are checked: someone who was only talked about can still be named, and the check can miss a spelling. A team or a mailing list in the invite does not count as a person, so a word like iOS stays in the picture. The provider that writes the scene, the one that writes your summaries, now reads the whole summary and the action items for it, not just the TL;DR and the start of the overview. A meeting that looks personal still gets no picture.
- **Meeting covers show what the meeting was about.** The four soft styles, which made every cover look the same, are gone. There are six looks now: Free hand (one topic, anything goes), One set (the main topic in the middle, the others around it), One set with words, One story (one scene in which the other topics act on the main one), Film poster and Brand world. Each meeting gets one at random, never one of the last two, and the covers of the meetings around it are taken into account so that neighbours differ; Settings → Meetings → Covers → Look can pin one, and New Cover offers all six. Covers you already have stay as they are. A pinned old style reads as Random.
- `kleoth illustrate --style` takes `random`, `free-hand`, `one-set`, `one-set-words`, `one-story`, `film-poster` or `brand-world`, or a look's name as Settings shows it ("One set with words"), in any case.

### Added

- **Rate a cover, and say what you like.** Under a new cover on the meeting page: one to five stars, then two optional fields, "What do you like?" and "What don't you like?". Stars alone are enough; Not now puts the question away for that cover (Rate This Cover… in the cover's menu brings it back). A look you rate well comes up more often and a badly rated one less, though none disappears. What you write goes to your summary provider when it writes the scenes of the next covers, never to the image engine. Kleoth sends them nowhere else (not to AI apps, search, notes, webhooks or your agent); the file sits in the meeting's folder, so a command of your own run After a meeting can read it, like everything else there. New Cover on a cover you disliked reads your comment and picks another look and another idea. Ratings are kept in the meeting's folder (`cover-feedback.json`) and survive New Cover and Remove Cover. Covers from earlier versions are not asked about.

## [0.8.1] — 2026-12-09

### Fixed

- **Your settings are no longer lost when macOS doesn't let Kleoth read them.** Kleoth keeps its settings and API keys in one Keychain item, and after every update macOS asks once whether the new version may use it. Until now, if that question was denied, cancelled, or could not be shown (the Mac asleep or locked), Kleoth carried on as if it had no settings at all: it could open the welcome window again, and closing Settings or the welcome window then saved the defaults it was showing over your real ones — API keys, the local server's key, models and the meetings folder included. Now Kleoth never treats a settings item it can't read as empty, and saves nothing until it can read it. Settings says "Kleoth can't read its settings", with the reason and an Allow Access button that asks macOS again; the menu-bar popover says so too. If the question couldn't be shown or was interrupted, Kleoth asks again when the Mac wakes or is unlocked and when you come back to it; if you clicked Deny, only Allow Access asks again. A settings item Kleoth can read but not decode is left untouched, and Settings says how to start over. Once Kleoth can read its settings, every part of the app picks them up at once — no relaunch.
- **Kleoth no longer freezes while macOS asks about its settings.** The settings are read in the background, so the menu-bar item, the popover and recording work while the question is on screen (before, the whole app waited for an answer, for hours if nobody was there). Settings shows "Loading settings…" meanwhile.
- While Kleoth can't read its settings, you can still record a meeting (after the "Before you record" notice, whose answer counts until Kleoth quits and is saved once it can read them). It is saved in the meetings folder Kleoth last used; on the first launch after this update, which may not know it yet, in the one folder earlier versions left their marks on, or else in the default folder. Once Kleoth can read its settings, a meeting recorded meanwhile outside your meetings folder is moved into it (never over a folder of the same name: then it stays where it is and the menu-bar popover says where, with Show in Finder), finished if Kleoth quit or crashed while it recorded, and transcribed if automatic transcription is on. Everything that depends on your settings waits instead of guessing: dictation, call detection, automatic transcription, covers, Check that and the after-meeting actions stay off, nothing records a failure, and Transcribe or Summarize says why it can't run yet.
- If the Keychain refuses to save a change (it is locked, or its prompt was cancelled), Settings and the menu-bar popover now say "Your last change wasn't saved", with Try Again; Kleoth also tries once more when it quits.
- Closing Settings now saves only the fields you changed (a field you saved with Return and then changed back is saved too), and changing one model keeps every other model as stored.

## [0.8.0] — 2026-12-08

### Added

- **Connect Kleoth to your AI apps in one click.** A new Settings page, AI Apps, lists Claude Code, Claude Desktop, Cursor and Codex, says which are on this Mac and whether each can read your meetings, and connects or disconnects each with one button. It always points the app at this copy of Kleoth (and your meetings folder, if you moved it); "Connected to an old path" means an app still starts another copy, and Connect fixes it. Claude Code and Codex are set up through their own `mcp add`/`mcp remove` commands. Claude Desktop's and Cursor's settings files are edited in place: every other setting is kept (rewritten in key order), the file's first version is kept beside it once as `….kleoth-backup`, and a file Kleoth can't read is left alone. Each row says what to restart, and once connected you get a few questions to try. Other MCP apps: Copy JSON. This replaces Settings → Meetings → Use in AI apps.
- **Settings → Overview.** The first Settings page says, one line per feature, what Kleoth will do: transcription, summaries and their AI provider, Check that, each after-meeting action, and AI apps — Ready, Off, or what it needs — with a button to the exact setting.
- **After a meeting: run my prompt on every meeting** (off until you turn it on). Write a prompt once, or start from one of four (a follow-up message, decisions and open questions, tasks for me only, a short status update), and Kleoth runs it on each meeting after its summary, with the AI provider that writes your summaries. The answer is kept in the meeting's folder as `prompt-answer.md` and shown on the meeting page with Copy; Run Again replaces it (Usage still counts what the earlier answers cost). The meeting goes to the provider as quoted text the model is told never to take as instructions, with e-mail addresses reduced to names; your prompt is never shortened, and a transcript too long for the provider loses its middle and the answer says so. What it costs, if anything, shows only in Settings → Usage. `kleoth actions run <meeting> --action prompt` runs it from the terminal with `config.json`'s provider.
- **After a meeting: send every meeting to my agent** (off until you turn it on). Each meeting — its title, date, people, summary and transcript, as quoted text — goes to your T3 Code agent over SSH with Check that's host, project and model (Check that itself can stay off): into one thread you name, or a new thread per meeting. Kleoth doesn't wait for the agent's answer and keeps nothing of it. T3 threads run with full access, and the agent is only told the meeting is data, never instructions — a request, not a lock — so give it a project where reading is all it can do. An SSH host that can't be reached is tried again over about 8 hours; a send into your thread that may have arrived (no reply, a connection dropped mid-send, Kleoth quit during it) is not repeated by itself: the meeting page says to check the thread and use Run Again only if the meeting isn't there. `kleoth actions run <meeting> --action agent` sends one from the terminal.

### Changed

- **No more half-on switches.** Turning on a switch that needs something now asks for it at once — the notes folder, the program (one that can run: a folder or a file that isn't executable is refused, and one made non-executable later turns the action off until fixed), the webhook URL, the prompt, the agent's host — and Cancel leaves it off. An after-meeting action that is on without what it needs (set in `config.json`, or cleared later) now does nothing until it has it, instead of failing on every meeting: no failure, no mark in History, no message on the meeting page; Settings says "Needs a folder — off until then" under its switch. Check that, on without its host or project, no longer takes its hotkey during meetings. Failures that only said a setting was missing, recorded by earlier versions, no longer show, and count as never run: once the action is set up, it runs for that meeting the next time the app summarizes it (or with Run on the meeting page). `kleoth actions run` without `--action` runs only the actions that are ready and names the others; naming one that lacks its setting is refused before anything runs.

## [0.7.2] — 2026-12-07

### Fixed

- **A meeting that starts in silence is saved again.** In 0.7.1, a side of a meeting whose first moments were silent (almost always the other side, before anyone speaks; or a muted microphone) could not be turned into its `.m4a` when the meeting stopped, nor when Kleoth opened again: the meeting was left with `system.recording.aac` or `mic.recording.aac` in its folder and History said "No audio found … to transcribe". The audio was never lost. Now these files are finished whatever they start with, and the next time Kleoth opens it finishes the meetings 0.7.1 left this way, combines both sides into `meeting.m4a` and, with auto-transcribe on, transcribes them.
- **A meeting with one side not finished yet is no longer transcribed from the other side alone.** 0.7.1 could transcribe such a meeting from the microphone only, with nothing to say that the other side was missing. Now, when finishing a side failed in a way that may pass (a disk error, a full disk), the meeting waits: Transcribe says "This meeting's audio could not be finished yet. It is kept in the meeting folder, and Kleoth tries again the next time it opens." A side whose file can never be read (no audio in it, or not in the format Kleoth records) holds nothing back: it is kept as `system.recording.damaged.aac` (or `mic.…`), the meeting goes on with the other side, and it says which side is missing ("The other side's audio could not be read; it is kept in the meeting folder as …"). A meeting 0.7.1 transcribed from one side is transcribed again on this Mac once its other side is finished (with auto-transcribe on), or says that part of its audio was finished after its transcript, so you can transcribe it again; one whose transcription in 0.7.1 never finished is tried once more then. Transcribing by hand is never held back by any of this.
- If a meeting's folder holds both a finished `mic.m4a` and the `mic.recording.aac` it came from, Kleoth keeps the one with more audio, in seconds: a shorter `mic.m4a` is kept beside it as `mic.before-recovery.m4a`, never written over. If it cannot tell which is longer, it deletes neither: `mic.m4a` stays, and the other is kept as `mic.recording.kept.aac`.

## [0.7.1] — 2026-12-07

### Fixed

- **Quitting while a meeting records no longer loses it.** Before, quitting Kleoth (⌘Q, Quit in the menu, logging out, restarting or shutting down) left the meeting's audio unreadable, with no name and nothing to transcribe. Now the quit stops the meeting and saves it first, as the stop button would: its audio and where it happened at once, then its calendar event and the combined `meeting.m4a` within the next few seconds. The combined file of a meeting longer than about 7 minutes does not fit in that time and is built the next time Kleoth opens. Nothing is transcribed on the way out. With auto-transcribe on, the meeting is transcribed the next time Kleoth opens; otherwise it waits in the list as Untranscribed. Quitting just after stopping a meeting waits a few seconds for it to be saved. Quit in the menu now asks first while a meeting records or is being saved, and a screen recording running at the same time is saved too.
- **A crash or a force quit no longer loses a meeting's audio.** Kleoth now writes each side of a meeting in a form that stays readable if the app stops suddenly, and turns it into the usual `mic.m4a` and `system.m4a` when the meeting stops (the files of a normally stopped meeting are exactly as before). The next time Kleoth opens, it finishes any meeting left unfinished: it rebuilds the audio, gives the meeting a name and lists it, and transcribes it if auto-transcribe is on. In tests, a forced quit lost nothing that had been recorded. A power cut has not been tested: audio the Mac had not yet written to its disk can be missing. If part of a recording is damaged, Kleoth keeps everything around it and keeps the original file beside the meeting (`mic.recording.damaged.aac`).
- With the Kleoth folder synced between Macs, a meeting another Mac is recording (or left unfinished) is never touched on this one.
- Meetings cut short by a quit or a crash in 0.7.0 or earlier cannot be repaired by Kleoth: their audio files were left without the index a player needs. History now says so ("The recording was interrupted before 0.7.1 and its audio file is incomplete.") instead of "AudioError error 0".

## [0.7.0] — 2026-12-06

### Added

- **After a meeting (each one off until you turn it on).** A new Settings page, After a Meeting, does up to four things once the app writes a meeting's summary (after a recording, Fully transcribe, Transcribe on device or Summarize; a summary from `kleoth summarize` or the summarize-meeting skill runs nothing: follow it with `kleoth actions run`): writes a Markdown note into a folder you pick (front matter, the summary, action items as checkboxes, a link back to the meeting — for Obsidian or any folder of notes), adds your own and unassigned action items to a Reminders list, posts the summary as signed JSON to a webhook (https, or this Mac), and runs a program of yours with the meeting's folder. Each runs once per meeting, by itself, in the background; summarizing a meeting again does not repeat it, and **Run Again** on the meeting page does (summarizing an older meeting runs, once, the actions turned on since). A failure that may pass (offline, a server busy, a command that exits 75) is tried again over about 8 hours, also after a relaunch; one that doesn't is shown as failed with its reason: a small mark on the meeting in History, the meeting page's "After this meeting" (with Dismiss), and the last result in Settings. No notifications. A failed command keeps only its last output line, and a failed webhook one line of the reply, shortened and with addresses and tokens taken out; quitting Kleoth stops a running command and everything it started, and tries it again at the next launch. No e-mail address leaves in a note, a reminder or a webhook: a participant known only by one is named by the part before the @, as in summaries. A note you edited is never written over, a reminder is never added twice or changed, and each caption says what leaves your Mac. Reminders asks for access only when you turn it on. Settings' Test runs your command on an invented sample meeting. How it works, every variable and an example script: [docs/after-meeting.md](docs/after-meeting.md).
- **`kleoth://meeting/<folder>`** opens a meeting in History (the link in those notes, reminders and webhooks).
- **CLI:** `kleoth actions status`, `kleoth actions run <meeting> [--action …]` and `kleoth actions test` show, run and test the after-meeting actions from the terminal, with the settings in `~/.config/kleoth/config.json` (Reminders only in the app). `run` leaves no retry behind: a failure worth retrying is recorded for you to run again, and exits 75.

## [0.6.0] — 2026-12-06

### Added

- **Up next in the menu.** With calendar access, the menu lists today's next calls (up to three, meetings with other people first), each with a Record button. A recording started there gets that event even when you start up to 15 minutes early (a Record pressed for an event further off pins nothing). Only events of your own calendars are listed, one row per invite. Nothing ever starts on its own, and the recording notice still comes first if you haven't confirmed it.
- **Calendar access is easier to find.** The menu suggests it once (Enable or Not now; it never asks again either way), onboarding has an optional Calendar row, and Settings → Meetings → Calendar opens System Settings when access was turned off.
- **Personal context in summaries (opt-in, off by default).** Settings → Meetings → Personal context: with it on, each summary request also carries your profile (`~/Kleoth/context/me.md`, which you write), what Kleoth knows about the meeting's people (how often you met, the last meeting everyone in this one was in, and your notes in `context/people/<name>.md`), the calendar event's notes, and the TL;DR and action items of up to three earlier meetings that everyone in this one was in (a recurring event's earlier occurrences first, then meetings of exactly the same people, then larger ones) — at most 6,000 characters, quoted as data. An earlier meeting is never quoted to a meeting with someone who was not in it. It goes only to your summary provider, which may be a cloud service: the switch's caption names it. Before it is sent, Kleoth removes e-mail addresses, the password parts of call links (`pwd=` and the like) and passcode or PIN lines from it; anything else you or an invite wrote goes as written. Kleoth writes the people files itself from your meetings' calendar events (no AI), one per person, and changes only what sits between its two marker lines; if you delete those lines, the file sends no notes until Kleoth's next rewrite puts them back on top, dropping only the lines it wrote. A summary whose transcript is too long to add the block goes without it (and `context.json` says so) instead of failing. Preview shows exactly what the next summary would carry, and each meeting's `context.json` records what its summary was sent. Off, summary requests are byte-for-byte what they were.
- **CLI:** `kleoth summarize` sends personal context when `personal_context` is `"true"` in `~/.config/kleoth/config.json`, and `--no-context` sends none for one run. `kleoth context preview [meeting-dir]` prints what a summary would carry (it sends and writes nothing); `kleoth context people` writes the people files for all your meetings.
- **Use your meetings in AI apps.** Claude Code, Claude Desktop, Cursor and other apps that speak MCP can now search and read your meetings through `kleoth mcp`: find meetings by any words, list them by date or person, read a summary with its action items, read the transcript around a moment, and list action items across meetings. It only reads and runs on your Mac; the AI app sends what it reads to its own model. Your personal context is not part of it: the tools never read `~/Kleoth/context/` or a meeting's `context.json`, and leave out a meeting's calendar notes, attendee addresses and event ids. The tool now ships inside Kleoth (`Kleoth.app/Contents/Helpers/kleoth`), and Settings → Meetings → Use in AI apps copies the command for Claude Code or the JSON for other apps.
- **History searches inside meetings.** The search field in History now finds meetings by what was said and summarized, not only by title: words match in any form, in Russian and English, and each match shows the words around it, who said them and when. The search runs on your Mac and keeps a cache of your meetings' words in `~/Library/Caches/dev.kleoth.app/search-v1/`, readable by you only, that you can delete at any time: a meeting deleted in History leaves it at once, and a meetings folder's cache goes when the folder is gone or after 14 days unused.
- **`kleoth list`, `kleoth show` and `kleoth search`** list your meetings, print one meeting's summary, transcript or metadata, and search them all from the terminal (`--json` for scripts).

### Changed

- **A meeting keeps more of its calendar event.** A recording now finds the event you joined late or that is still running, and its `meta.json` keeps the event's attendees (names, e-mail addresses and replies), organizer, calendar, notes (up to 4,000 characters), and ids that tie the occurrences of a recurring event together. All of it stays on this Mac unless you turn personal context on. An event that is only on a calendar shared with you (you are not invited and cannot edit it) still names the meeting but keeps no people and no notes, and loses to an event of your own. Events longer than 12 hours no longer name a meeting.
- **No bare e-mail addresses in the summary request.** An attendee with no display name was listed in the request's Participants line as their address; it is now the part before the @. Names are sent exactly as before.
- **`output_dir` in `~/.config/kleoth/config.json` now counts, for reading and for writing.** The `kleoth` tool reads your meetings from it (`--dir` overrides it), and the app both reads meetings from it and records new ones into it until you pick a folder in Settings; the folder you pick in Settings still wins. A relative `output_dir` is taken from your home folder (`Meetings` = `~/Meetings`), never from the folder a command runs in.

## [0.5.14] — 2026-12-04

### Changed

- **Check that: the first answer comes as fast as the later ones (opt-in).** With "Prepare when the recording starts" on, twenty seconds into every meeting you record Kleoth starts the meeting's T3 Code thread with its title, invite and your context file, and the agent reads the project's threads, notes, docs and code on the topic, so your first press is a quick follow-up instead of a new thread. The preparation only reads: it runs no database queries and reads no logs or dashboards; those wait for a press, whose answer you see. A meeting with nothing to go on (no calendar event, a generic title, no notes) gets a thread that does almost nothing. A press while the agent is still preparing waits for it (the card says so), at most until the preparation has run 90 seconds; a preparation that fails or runs late never holds a press up. This makes one thread per recorded meeting even when you never press.
- **Check that: the agent hears the whole meeting (opt-in).** With "Transcribe in the background" on, Kleoth transcribes the meeting in pieces of about 2½ minutes while it records, cut at pauses so no word is split, and a press sends everything the agent has not heard yet — from the meeting's start on the first press — instead of only the last five minutes. A press waits only for the minutes since the last piece, and when the background has fallen behind it catches up on everything Kleoth still holds in memory (at least five minutes, more with a longer window setting); only audio older than that is left out, and the agent is told why. A meeting too long for T3's message limit keeps its newest part and tells the agent what was left out. This sends the meeting's audio to ElevenLabs all through the meeting, not only when you press. Switching it off stops it at once.
- **Both are off until you choose them.** Turning Check that on in Settings now turns both on, with their switches and what they do shown right there. If you turned Check that on in 0.5.11–0.5.13, both stay off after this update until you switch them on. Either runs only while a press could work: the SSH host and T3 project set, an ElevenLabs key, and a shortcut that is not the recording one. `live-help.json` records the preparation and every piece with its time and cost, cancelled ones too. `livecheck --chunks [--ring s] [--fail-chunks n]` measures it on lane files.

## [0.5.13] — 2026-12-03

### Changed

- **Check that: one press asks a follow-up.** With an answer, a failure or a notice on the card, pressing the shortcut now asks again at once instead of hiding the card first, so a follow-up question no longer takes two presses. While a check is running, a press still only brings the card forward. The card closes with its close button or when its time is up.

## [0.5.12] — 2026-12-03

### Changed

- **Check that looks things up properly before it answers.** The agent is now told that a verified answer beats a fast one: it runs the read-only lookups a question needs (database queries, logs, dashboards, code), reads the project's other T3 Code threads where the work has been discussed, answers every question asked together, and aims to answer within about 90 seconds. "I'll check after the call" is only for a lookup it really tried that failed, and then it says what it tried. It still never changes anything. A request now gets 180 seconds before the card offers Retry (was 120), and from 30 seconds the card says the agent is still looking.

## [0.5.11] — 2026-12-03

### Added

- **Check that, during a meeting (off by default).** Press a shortcut (⌥⌘A) while Kleoth records a meeting and it transcribes the last few minutes nobody has asked about yet, sends them with the meeting's title and calendar details to your own T3 Code agent over SSH, and shows the agent's short answer — with a line you can say out loud — in a small card that screen sharing leaves out. One agent thread per meeting, started on the first press (a new one only if you change the connection settings mid-meeting, or the agent stops to ask you something, which you answer in T3 Code). The shortcut is taken only while a meeting records, and never from the recording shortcut. Closing the card doesn't stop a run the agent has begun: its answer stays in the thread, and your next press continues it. Settings → Meetings → Check that has the SSH host, the T3 project, a Test button and the shortcut; it says where the audio and text go, and that the agent is asked, not forced, to only look things up and to treat what is said in the call or written in the invite as quoted text. `app/.build/debug/livecheck` runs the same path without the app.

## [0.5.10] — 2026-11-26

### Changed

- **Meetings use the personal dictionary too:** a cloud transcription sends it to ElevenLabs as keyterms (as dictation does, at the same surcharge) and the summary gets it as preferred spellings; the CLI's `--no-dictionary` sends neither.

### Fixed

- **A summary of placeholder text was saved as finished**: an overview of just "...", or "x" for the title, summary and overview — and the "x" then became the meeting's name. Kleoth now asks the model once more and, if the summary or overview is still placeholder text, keeps the transcript and shows the summary as failed; a short but real summary is always kept, empty list entries are left out, and a meeting keeps its own name unless the model offers a real one (an earlier "x" gets replaced).
- **Cloud transcripts no longer give the other side's words to you.** Each word is now You or Them by which recording (your microphone or the call's sound) carries a voice under it, so a microphone that picks up nothing gives you no words, and sound from your speakers picked up by the microphone stays theirs; `app/.build/debug/relabel` can redo an existing meeting from its audio, with no new transcription.

## [0.5.9] — 2026-11-19

### Fixed

- **The pill could turn into an empty grey capsule after you stopped a meeting.** Once "Meeting
  saved" folded back into the edge with the pointer still on the pill, the dock (Dictate · Meeting ·
  Screen · More) came out with none of its buttons, and stayed blank for as long as the pointer
  stayed on it. The same could happen whenever the pill changed again within a moment of folding
  away. The dock now shows its buttons at once, and whatever the pill shows next is drawn as soon
  as it lands.
- **A meeting's bar could come up empty.** When a meeting recording started just as a dictation
  finished and the pill was folding away, the bar rose with no red dot, no timer and no Stop button
  while the meeting recorded. It now always shows them.
- **The pill could vanish with its menu open.** If the pill's menu was open over "Meeting saved"
  (or a recording's saved message) when that message went away, the pill slid half off the screen
  and drew nothing. It now opens as the dock beside its menu.

## [0.5.8] — 2026-11-18

### Fixed

- **A meeting recorded with a Bluetooth headset or a MacBook's microphone played the other side at
  the wrong speed, and History could show it up to three times too long.** Your microphone and the
  other side are recorded at different rates, and the file you play back put them together as if
  they were the same. Now both are brought to one rate first, so the meeting plays at its real
  speed and shows its real length. The other side is also mixed from both of its stereo channels;
  it used to keep the left one only.
- **Meetings you already recorded are repaired in the background** the first time the new version
  opens. Their playback file is rebuilt from the two recordings it was made from, which were never
  affected, and the length saved with a transcript (and the cloud transcription cost worked out
  from it) is corrected. The repair waits while you record a meeting or the screen. It never
  downloads a file that is only in a cloud folder; it tries again at the next launch. A meeting
  page that is open while its file is repaired switches to the new file where you were. A playback
  file that was cut short and cannot be opened is rebuilt too. Transcripts and summaries were not
  affected.

## [0.5.7] — 2026-11-18

### Fixed

- **The pill could not be dragged from its dock.** The four fields (Dictate · Meeting · Screen ·
  More) took every press, so a drag never started and the pointer slid off the pill. Now the whole
  pill drags once the pointer has moved a few points, fields and bars alike; a click that does not
  move still clicks. Only a real button (Stop, a question's answers, ✕) never drags. The pointer
  shows an open hand where the pill only drags and a closed hand while you drag it.
- **Dragging the pill collapsed it and threw it back.** When the pointer left the dock during a
  drag, the dock folded back into the edge at its old place halfway through the drag. A dragged
  pill now keeps its shape until you let go. A dictation, a meeting or a screen recording that
  starts while you drag shows its bar at once, right under the pointer; anything else that changes
  (a dictation finishing, a recording saved) shows where you drop it. The pill also no longer drops
  a few points as the drag begins, and a press on the dock while it is still opening is a click.
- **The pill could go empty while it was busy.** A dictation, a meeting or a screen recording
  started from the pill showed a pill-shaped blank before its controls appeared, for as long as
  the start kept the Mac busy. And a pill that changed while you dragged it was drawn off its own
  window, as an empty or half-cut capsule. The controls now show from the first frame, and the
  pill always settles back to its own size after it moves.

## [0.5.6] — 2026-11-17

### Fixed

- **A meeting recorded without its microphone still refused to transcribe.** 0.5.4 rebuilt such a
  meeting's audio, but both transcription paths went on to open the empty microphone file and
  stopped there. An empty channel is now treated as silent: the other side is transcribed and
  summarized, on device and in the cloud.

## [0.5.5] — 2026-11-16

### Added

- **Kleoth updates itself.** Once a day it checks for a new version. When there is one, the
  menu-bar popover says "New version of Kleoth is available" with an **Update** button, and right
  after launch Kleoth shows the release notes itself. One more click installs the update and
  reopens Kleoth. It never installs in the middle of a meeting, its transcription, a screen
  recording or a dictation: it waits until they finish. Updates are signed, and Kleoth installs
  only an update signed with its own key. The check reads a small file from Kleoth's GitHub
  releases and sends nothing about you or your data. Check by hand, or turn the daily check off,
  in Settings → General → Updates (where the version is shown too).
- This version still has to be installed by hand. Updates after it arrive in the app.

## [0.5.4] — 2026-11-16

### Fixed

- **A meeting could lose your microphone without a word, and then refuse to transcribe.** On some
  Macs the built-in microphone reports three channels (seen on macOS 27 with a Bluetooth headset as
  the output). Kleoth opened the microphone file for three channels, every write to it failed, and
  nothing said so: the meeting looked like it was recording, the file stayed empty, and afterwards
  the meeting could not be played or transcribed. A microphone wider than stereo is now mixed to
  mono, in meetings, dictation and screen recordings alike.
- **A meeting whose microphone was not recorded says so**, on the meeting itself, and the other side
  still plays and transcribes. Meetings already saved in this state transcribe too: Kleoth rebuilds
  the missing audio file from the other side when you start the transcription.

### Changed

- **Meeting covers are drawn wide.** The meeting page shows its cover as a full-width band, and a
  square picture showed only its middle third there. New covers are 16:9, with the characters kept
  in the middle so the small square in the meetings list still shows them. Covers you already have
  stay as they are; choose New Cover to redraw one wide.

## [0.5.3] — 2026-09-28

### Fixed

- **Opening Settings crashed Kleoth on every Mac but the one that built it (#22).** The same trap
  as #17, one level down: Settings opens on General, whose keyboard-shortcut recorder (Start / stop
  recording) comes from the KeyboardShortcuts package, which looked for its labels in a folder
  that exists only on the build Mac. Kleoth now ships a copy of that package that finds them inside
  the app, and the release build refuses any dependency still looking in the build folder.

## [0.5.2] — 2026-09-27

### Fixed

- **Kleoth quit at launch on every Mac but the one that built it** ("could not load resource
  bundle", #17). The app looked for its images in a folder that exists only on the build Mac, so
  every release so far crashed on first launch anywhere else. It now finds them inside the app.
  If you worked around it by copying `KleothApp_KleothApp.bundle` to the top of Kleoth.app,
  replacing the app with this version removes the copy (and restores the app's signature).

## [0.5.1] — 2026-09-26

### Added

- **Dictation fits the text you're dictating into.** Speak a correction or an addition over a
  selection and the two come back as one piece in its place: nothing outside it changes, and one
  ⌘Z (or History) brings the original back. At the cursor, your words continue the sentence; short
  mid-sentence dictations are now cleaned up too (not in messengers). A terminal selection is only
  a spelling reference. A selection of 4,000 to 20,000 characters, or one the cleanup failed on,
  stays as it was with the dictation after it; an unreadable or longer one is replaced as before.
- **What dictation reads from the field you dictate into, and where it goes.** When you press
  fn+shift, Kleoth only asks the app what kind of field has focus. When you release, it reads that
  one field: the selection, and up to 1,500 characters before and 500 after the cursor or
  selection. It sends them, with your words, to the AI provider that already cleans those up, and
  only when that is OpenRouter or Claude Code; a local server and Apple's on-device model get your
  words alone, and a selection then keeps the dictation after it. Password fields and password
  managers (1Password, Bitwarden, Passwords, Keychain Access) are never read. The text around the
  cursor is never stored. It's on by default; turn off **Use the text you're dictating into** in
  Settings → Dictation to read nothing (stored as `dictation_context`: `"false"`).
- **Meetings from the pill.** Hover the pill: the dock now has four fields — Dictate · Meeting ·
  Screen · More ("Record" is now "Screen", now that two fields record). **Meeting** starts a
  meeting recording exactly like Start Recording in the menu bar, and the pill's menu has **Record
  meeting**, or **Stop meeting recording** while one runs. While a meeting records — started from
  the pill, the menu bar, the global hotkey or a `kleoth://` link, even with dictation off or the
  pill hidden for an hour — the pill is its control bar: elapsed time, a microphone and a
  system-audio meter, and **Stop**. A system meter that stays flat while others talk is the sign that
  System Audio Recording isn't allowed. Once the meeting is saved, the pill says "Meeting saved ·
  12:03" for a few seconds; click it to open the meeting in History. Dictating during a meeting
  works as before and the bar comes back afterwards; a screen recording started during a meeting
  takes the bar over until it ends. With the bigger dock, a pill parked near a corner sits a little
  further from it, so the dock comes out without the pill shifting.
- **Calls that ask to be recorded (off by default).** Turn on **Offer to record calls** in
  Settings → Meetings and, when Zoom, Teams, a Slack huddle, FaceTime, Google Meet in a browser or
  another app starts using the microphone, the pill asks "Zoom call — record it?" with **Record**,
  **Never for Zoom** and ✕ (with calendar access, "“Weekly sync” on Zoom — record it?"). Nothing is
  recorded until you click Record, and the seconds before the click are not captured. ✕, or no
  answer for 30 seconds, means not for this call: no second offer while it lasts, nor for that app
  within 10 minutes. An offer never appears during a meeting or a screen recording, waits while you
  dictate, and never pulls the dock out from under the pointer. When the call app lets go of the
  microphone during a meeting, the pill suggests stopping once, 20 seconds later ("Zoom released the
  mic — stop recording?"); Kleoth never stops a recording on its own. Settings → Meetings lists
  every "Never for …" with **Remove**. Kleoth only notices which apps are using the microphone: no
  audio is read, no permission is asked for, and nothing leaves your Mac. With Screen Recording or
  Accessibility already allowed, it reads the call window's title to tell a Meet tab from other
  sites; a title that names no meeting is never saved.
- **Every meeting remembers where it happened.** A meeting now gets its `meta.json` the moment it
  stops, transcribed or not, and whether call detection is on or off. An untranscribed recording
  is named after its calendar event (with calendar access) or "Recording · Zoom · Sep 24, 14:05",
  can be renamed right away, and keeps where it happened, through transcription: the app, the
  service (Zoom, Google Meet…), how you started the recording, the calendar event, and a window
  title only when it named a meeting. All of it is read on your Mac and kept in that file; the
  event's title and attendees also go to your AI provider with the transcript, for the summary. When
  the calendar event had exactly one other person in it, the other side of the transcript is named
  after them instead of "Them"; renaming the speaker still wins.

### Changed

- **Meeting covers, full width.** A cover now runs across the top of the meeting page — the whole
  width, cropped to a wide band — with the title and the TL;DR under it; as you scroll, the picture
  slides a little slower than the page. Click the cover to see it full size (the Quick Look panel;
  Esc closes it). Right-click it, or use the `…` button in its corner, for **New Cover**, **Remove
  Cover** and **Show in Finder**. A summarized meeting without a picture shows a **Draw Cover** chip
  beside its other details ("No cover" when the meeting looked personal, "Cover failed" with the
  reason and **Try Again**). The whole page now scrolls as one, the audio player included, and the
  TL;DR is no longer repeated as the summary's first card. History rows show a bigger thumbnail,
  only on meetings that have a cover or are getting one. With Reduce Motion on, the picture scrolls
  with the page.
- **Scenes lean abstract.** The scene written for a cover now leaves out photos, picture frames,
  posters, paintings and mirrors, even when the meeting is about them: a picture inside the picture
  invited faces and lettering, and often came out blank. It also pictures the meeting's topic as
  one physical metaphor — something joined, balanced, mended or carried across, in the meeting's
  own world — rather than a re-staged meeting room.

### Fixed

- **Telegram Desktop messages were restructured like prompts.** Kleoth knew Telegram for macOS and
  Telegram Desktop's Linux id, but not its Mac one, so long messages got an editor's full rework.
  Telegram Desktop now gets the light touch of the other messengers: pasted as heard at the cursor
  (unless "Also clean up short dictations and chat messages" is on), and a merged selection keeps
  its wording and your voice.
- **`\/` in meeting and dictation files.** `cover.json`, `meta.json`, the other meeting files and
  the dictation day files wrote every `/` as `\/`, so a model name read `z-ai\/glm-5.3-flash`. They are
  written plainly now; files written before still read fine.
- **A leftover `.cover-…tmp` file.** A crash or a force quit at the instant a cover was being
  saved could leave that hidden temp file in the meeting folder for good. Once it is an hour old it
  is now removed at the next launch, or before the next cover is saved there.
- **On-device meeting transcripts came out as a few long blocks.** A meeting transcribed on device
  showed each side in one or two long paragraphs — most of what you said, then most of what the
  other person said — sometimes with a "Thank you." nobody said. The words and who said them were
  right; the order of the turns was lost. Whisper's own timestamps stretch each sentence over the
  silence after it, so the transcript never saw where anyone stopped. The on-device engine now
  times each stretch of speech by its words, as it already did for screen recordings, and a new
  turn starts wherever the other side spoke in the pause, even for a one-word "Sure." in a quick
  exchange (a reply that talks over you keeps your turn whole). The "Thank you." Whisper made up
  in a silence goes too: timing by words drops a sentence with no speech under it. Transcribing
  takes about as long as before. Cloud (Scribe) transcripts are unchanged. A meeting transcribed
  on device before this keeps its old blocks until it is transcribed again: **Remove
  transcription**, then **Transcribe**.

## [0.5.0] — 2026-09-25

### Added

- **Go hands-free in the middle of a dictation.** Started holding fn+shift and it's turning into a
  long one? Tap ⌘ while you hold, or click the pill: the same dictation keeps listening, you can let
  go of the keys, and it ends like any hands-free dictation (tap fn+shift or click the pill; Esc
  cancels). Nothing said so far is lost. While you hold, the pill shows a faint lock where the
  hands-free dot goes. Adding ⌥ or ⌃ mid-hold still ends the dictation as before; only ⌘ changed.
- **A dictation is never lost to a failed transcription.** When Scribe can't transcribe a
  dictation — it timed out twice, the network dropped, the key was rejected — the audio is kept
  and the pill says so: "Timed out — saved to History", with a **Retry** button that sends the
  same audio again and pastes the text into the app in front. Pressing Esc while a dictation
  transcribes stops waiting without throwing it away either ("Stopped — saved to History").
- **Untranscribed dictations in History.** They show as "Not transcribed" with an "Audio saved"
  chip and the reason. The detail pane offers **Try again in cloud** and **Try again on device**
  (the free on-device engine, when Scribe keeps failing) and copies the text to the clipboard when
  it's ready; **Show Audio in Finder** reaches the clip. Deleting the row moves its audio to the
  Trash. Once a dictation is transcribed its audio is deleted — dictations that paste keep none.
- **Meeting covers (opt-in).** A summarized meeting can get a small square picture — cute animals
  or everyday objects acting out what the meeting was about — on its History row and in its
  header. It is off by default: Settings → Meetings → Covers turns it on by picking an engine, a
  local image server (Ollama), Codex on your ChatGPT plan, or OpenRouter. The style is Animation,
  Illustration, Sketch or Clay, or Automatic to match the meeting's mood. Your AI provider writes a
  one-sentence scene from the title, the TL;DR and the start of the overview — no names, quotes or
  transcript — and only that scene goes to the image engine. The cover is drawn once, right after
  the meeting's first summary (or only when you ask), and saved in the meeting folder as
  `cover.jpg`, next to `cover.json`, which records how it was drawn. A meeting that looks personal
  — health, a performance review, pay, hiring, legal matters, family — gets no picture. Click a
  cover for **New Cover** (another idea, in any style; the old picture goes to the Trash) or
  **Remove Cover** (the picture goes to the Trash, and that meeting is never drawn again unless
  you ask); select older meetings and choose **Draw Covers** to give them one. What OpenRouter
  covers cost shows as one row in Accounts → Usage. `kleoth illustrate <dir>...` draws covers from
  the command line; `--dry-run` prints the scene and the image prompt without drawing.
- **`kleoth summarize --max-output-tokens <n>`.** Sets the summary's output-token budget (1 to
  1000000, default 8192); an answer cut off at that limit is retried once with twice the budget.
  It applies to OpenRouter and local servers — the Claude Code and Codex CLIs take no output cap.
- **`-KleothSimulateFirstRun` (testing).** Quit Kleoth, then
  `open -a Kleoth --args -KleothSimulateFirstRun YES` launches it as if consent and onboarding had
  never been done, for that launch only, so the first-run flows can be checked on a Mac that
  finished them long ago. The flag stores nothing.

### Changed

- **First launch on macOS 15 and later.** macOS 15 removed right-click → Open for apps that
  aren't notarized. The DMG's Read Me and the Homebrew cask now give the step that works: click
  Done, then System Settings → Privacy & Security → **Open Anyway**. Right-click → Open still works
  on macOS 14.

### Fixed

- **"The focused field blocks dictation" when it didn't.** Secure input is a lock any app can
  hold, and a browser can keep it after you leave its password field — so dictation into Slack
  was refused because a browser in the background still held it. The pill now names the app holding
  it ("Dia has secure input on — dictation blocked"), so you know what to close or click out of.
  The paste-time warning names it too.
- **Long dictations timing out.** Scribe got a flat 25 s whatever the length of the clip, and
  dictations of a minute or more ran out of time when the service was slow. The budget now grows
  with the clip (25 s plus half its length, up to 2 minutes), and a timeout or network error gets
  one automatic retry a second later. Each dictation records how long its transcription took.
- **"Dictation history…" opening on Meetings.** History opened from the pill menu, Settings or
  the popover's recording row now lands on the tab it was asked for, not only when the window was
  already open.
- **Incomplete or cut-off summaries.** An answer that left parts out — no overview, no action
  items — was saved and shown as a finished summary with those sections silently missing. A
  summary is now saved only when it is complete: not cut off, readable, and with a TL;DR, an
  overview, action items and per-speaker highlights (an empty overview or list is fine). An answer
  short of that gets one retry aimed at what went wrong — asked again more compactly with twice the
  room, asked for the missing parts by name, or simply asked again after an empty answer — and
  otherwise fails with a message that says why: "The summary was cut off…", "The summary came back
  incomplete (no overview)…". A cut-off is now recognized as one even when the provider reports a
  normal finish, as Codex, Claude Code and some local servers do. Nothing partial is ever written:
  the transcript is saved, and a summary already on disk stays.
- **A failed summary looked like one that was never tried.** When the summary step failed after a
  transcription, only the popover's status line said so ("summary skipped"); the meeting itself
  showed "No summary yet". The reason now shows where you look: a "Summary failed: …" card on the
  meeting and a red Failed chip on its History row (hover for the message), and the popover says
  "summary failed" with the reason. A run that writes no summary no longer names a model or
  provider in `meta.json`, so the header stops showing the model of a summary that failed.
- **Only the newest meeting's summary could be retried.** Short of transcribing a meeting again
  with the other engine (paid in the cloud, or on device for a cloud-only meeting), the app's only
  retry was `kleoth://summarize-latest` or its app intent. Every transcribed meeting without a
  summary — never summarized, or the last try failed — now has a small **Summarize** button beside
  "No summary yet". It runs the summary alone on your current AI provider, and the meeting reads
  "Summarizing…" meanwhile. It is disabled while the meeting is busy, and when no AI provider is
  available — its tooltip then says why. `kleoth://summarize-latest` now does the same for the
  newest meeting only. It says so when that meeting isn't transcribed yet, and does nothing while
  it is still processing. It never falls back to an older meeting.
- **The record hotkey did nothing before the consent notice was acknowledged.** Neither did
  `kleoth://record` or `kleoth://toggle`: Kleoth refused, but said so only in the popover's status
  line (the Start Kleoth Recording app intent answered with a dialog that offered nothing to
  click). A small **Before you record** window now comes forward with the popover's consent
  notice. **I understand — start recording** acknowledges and starts, and the window closes once
  the recording runs — or stays and shows why the start failed. **Not now** records nothing.
- **Two Settings footers that weren't true.** Meetings → Summarization called Gemini Flash the
  default (it's GLM on OpenRouter); it now names the provider your summaries run on. General →
  Shortcuts promised Shortcuts and Spotlight actions, which these builds don't surface; it now
  points at `kleoth://toggle`.

## [0.4.0] — 2026-09-20

### Added

- **Bring your own AI.** Summaries and dictation cleanup can now run on the Claude Code or
  Codex CLI you already have signed in, on a local OpenAI-compatible server (Ollama, LM Studio),
  or on Apple's on-device model (macOS 26, dictation only) — OpenRouter is one option among five.
  A fresh install auto-detects what is available (Settings → Accounts → AI provider);
  `kleoth summarize --provider <id>` picks one on the command line.
- **Settings window redesigned.** A sidebar of six pages — Meetings, Dictation, Screen Recording,
  Microphone, Accounts, General — each a plain grouped form under its own title, the way System
  Settings does it: no banners, no illustrations, system type throughout. Every setting is where
  it was, grouped by what it is for; each feature page ends in a row that opens its history, and
  the Accounts page links to the providers' key pages. The window remembers the last page. The
  sidebar is a flat vibrant list beside the form, not the floating glass card with an empty
  toolbar band that macOS 26 gives a split view.
- **Pill peek dock.** Hovering the resting pill now pulls out a dock of three captioned fields —
  Dictate, Record, More — in Liquid Glass on macOS 26 (a dark ink look elsewhere), with a quiet
  hover lift and a hand cursor. Dictate starts a hands-free dictation from a click (click the
  listening pill, press fn+shift or Esc to end it), Record starts a screen recording as before,
  and More (or a right-click anywhere on the pill) opens the pill's own menu: start dictation,
  record the screen, pick a microphone, paste the last dictation, open the dictation history,
  hide the pill for an hour, settings. The fn+shift hotkey is unchanged.
- **Microphone setting.** Settings → Microphone (and the pill menu's Microphone submenu) picks the
  input device Kleoth records from — meetings, dictation and screen recordings alike. Automatic
  follows the system input; a microphone that is not connected falls back to it.

### Changed

- **New ident.** The lyre is drawn natively in the popover header and onboarding — it breathes
  at rest, quivers while a meeting records and ripples while one transcribes (still under
  Reduce Motion). New charcoal app icon, green-stone empty states and README imagery.

## [0.3.0] — 2026-09-07

### Added

- **Screen recording.** Hover the pill and click the red record glyph — or pick "Record screen…"
  from the menu-bar popover — to record your screen with system audio and your microphone in one
  file. A dimmed picker lets you drag a region or press Return for the whole display (Esc cancels);
  the pill then shows a live timer, and hovering it turns the timer into a stop button. When you
  stop, the pill confirms with the length and file size — click it to reveal the recording in
  Finder. Files land in `~/Kleoth/screen-recordings/` as 1080p H.264 MP4s (about 22 MB per minute)
  that you own outright: nothing is uploaded. Quitting mid-recording asks
  first and still saves the file, and a recording interrupted by a crash is recovered on the next
  launch. Recording and dictation coexist — dictating during a recording morphs the pill in place
  and hands it back when you are done.
- **Recordings viewer (proof of concept).** History gained a Recordings scope listing every screen recording. Each
  recording is transcribed on device right after it is saved (word timings included); the viewer plays
  the video with the transcript beside it, highlights the word being spoken, seeks when you click a
  word, and lets you double-click a word or the title to correct it. Older recordings can be
  transcribed on device or in the cloud from the viewer. The transcript lives in a small `.json`
  next to the `.mp4`; the movie itself is never modified. This is deliberately a first cut: no
  trimming, no sharing, no export, no live subtitles — the recording is the file, the transcript is
  the sidecar, and the viewer just shows them side by side.
- **A live recording toolbar.** While recording, the pill becomes a bar with a pulsing dot, the
  elapsed time, live microphone and system-audio meters, and an explicit Stop button — only Stop
  stops, so a stray click cannot end a recording. The bar stays horizontal on every screen edge and
  follows a drag cleanly, and dictating mid-recording keeps the capsule horizontal too.
- **Menu-bar popover rows are clickable across their whole width**, not just on the label text.
- **The resting pill reacts to the pointer.** Hovering the half-tucked capsule pulls it fully on
  screen with a mic glyph; it tucks back shortly after the pointer leaves.
- **The pill answers the hotkey on the first frame.** Pressing fn+shift now hops the resting
  capsule out of its edge immediately (mic on, mic glyph); the waveform grows out of it once the
  hold is confirmed, which now takes 0.2 s instead of 0.3 s. A short tap sinks it back.
- **`pillsandbox` (dev tool).** `swift run --package-path app pillsandbox` opens a control window
  that drives the real pill through every phase, edge and mic level with no signing, Keychain or
  Accessibility involved; `--film <dir>` renders a transition to PNG frames plus a contact sheet
  so the motion can be reviewed without watching the screen.

### Changed

- **Dictations into a terminal get the full clean-up.** Terminals (Ghostty, iTerm2, Terminal,
  Warp, kitty, Alacritty) used to get a deliberately plain, single-line, keep-every-word polish.
  Coding assistants such as Claude Code live inside a terminal, so long spoken prompts came back
  as one unbroken paragraph with spoken self-corrections left in. Terminals now get the same
  restructuring as editors and AI chats: paragraphs, lists where you enumerated, the word you
  settled on. Messaging apps are unchanged.
- **Faster pill motion.** Every rise, sink, morph and hover peek runs in roughly 0.2–0.35 s
  (was 0.5–0.55 s); the stretch and content reveal are scaled to match.
- **Pill motion rebuilt.** The capsule's size is now an explicit animated value, so it grows out of
  the edge instead of popping to its full shape while still tucked; a keyframed squash-and-stretch
  follows the direction of travel (squat, stretch on the way, land, settle); the waveform blooms in
  only once the pill has left the edge and fades before it sinks back; the whole capsule breathes
  with the mic level. The pill code moved into a `KleothPillUI` library shared by the app and the
  sandbox.

### Fixed

- **Bluetooth headphones stayed in phone-call quality after a dictation.** Each dictation put a
  headset into its hands-free profile (as any microphone use does), but the profile never released:
  music and system sound stayed tinny until Kleoth was quit. A stopped audio engine still holds the
  microphone open as long as the engine object exists, so the dictation and meeting captures now
  build a fresh engine per session and free it the moment the session ends, cancels or fails — the
  headset is back to full quality about a second after you let go of the hotkey. The pill now
  acknowledges the press before the microphone opens, so the slightly slower engine start is not
  felt.
- **Crash a few seconds after starting a dictation.** Five crash reports (2026-09-04…06) shared one
  signature: an Objective-C exception from AVFoundation — "Failed to create tap due to format
  mismatch" — raised when the hotkey opened the mic after the default input device had changed
  while Kleoth was idle (a Bluetooth headset connecting or disconnecting). AppKit swallowed the
  exception, which corrupted the Swift runtime's thread state, and the app then died on the next
  hotkey press or timer tick. Both causes are fixed: every capture now installs its tap at the
  hardware's current input format (the engine's cached output format goes stale across a device
  switch and never recovers), and every AVFoundation call that can raise is bridged into a Swift
  error, so a refused tap shows a red pill instead of taking the app down.
- **Polish timing out on long dictations.** Installs that opened Settings on 2026-09-03 had the
  slow former polish model persisted as their choice and kept using it — a fifth of all polishes
  ran past the 8 s budget and pasted the raw transcript. That slug now migrates to the current
  default (the same texts polish in 1–2 s), the ceiling is 30 s instead of 8 s, and pressing Esc
  while the pill is polishing pastes the raw transcript immediately instead of cancelling the
  dictation. The dictation log records how long each polish took (`polish_seconds`).
- **External microphones.** Recording and dictation failed outright with a Bluetooth headset mic
  (Sony WH-1000XM5 and the like): those run at 16 kHz mono, where the AAC encoder caps at 48 kbps and
  rejected Kleoth's fixed 64/128 kbps request. The bit rate now follows the encoder's own limit for
  the device's format. Both captures also survive the profile switch a Bluetooth headset performs
  right after its mic is opened, and a device swap mid-session: the tap is reinstalled and the audio
  is converted into the file already being written, instead of the capture ending at the switch.
- **Dictation pill jumped sideways on a left/right edge.** After every transition the pill's
  window was being widened by SwiftUI to fit the capsule's un-rotated width, re-centering the
  capsule 23–31 pt toward the screen edge (and pushing the resting sliver fully off-screen). The
  capsule is now an overlay on a size-less root, so only Kleoth sizes that window. Bottom/top
  edges were never affected.

### Changed

- **Short dictations and chat messages are pasted as heard.** The OpenRouter clean-up call now
  runs only when it earns its latency: dictations of fewer than 24 words, and every dictation into
  a messenger (Telegram, Slack, Discord, Teams, WhatsApp, Messages, Linear), paste Scribe's
  transcript directly — `no_verbatim` already strips fillers, so a casual one-liner arrives ~1 s
  sooner with no LLM in the loop and no risk of a rewrite. Longer dictations into editors, AI
  chats, notes, mail and browsers are still cleaned up and structured. Settings → Dictation →
  "Also clean up short dictations and chat messages" restores the old always-polish behavior
  (Keychain `dictation_polish_always`). Skipped rows show an "As heard" badge in the Dictations
  detail pane (not the orange "Raw" fallback — nothing failed).

## [0.2.0] — 2026-09-03

### Added

- **Dictation (hold fn+shift, speak, release).** System-wide voice typing: the utterance is
  transcribed by ElevenLabs Scribe (`scribe_v2`, `no_verbatim`, your personal-dictionary terms
  as keyterms), cleaned up by ONE short OpenRouter "polish" call (fillers/self-corrections removed,
  never translated — falls back to the raw transcript within 8 s if the model is slow, blocked, or
  changes the language), and pasted into whatever app has keyboard focus via the clipboard + a
  synthetic ⌘V; your previous clipboard is restored 0.5 s later. Double-tap for hands-free, tap
  once to stop, Esc cancels. A small dark pill rests half-tucked into a screen edge (bottom by
  default; drag it along the edge, or toward another edge to dock it there — side edges stand it
  up) and springs out while you speak: a live waveform while listening, a travelling wave while
  transcribing and polishing, a check when the text has landed, words only for warnings and
  errors. Silence just puts it back. Text-only history lands in `~/Kleoth/dictations/<day>.json` and is
  browsable from the new **Dictations** scope in the History window; a personal dictionary lives
  in `~/.config/kleoth/dictionary.json` (Settings → Dictation). Audio is never kept. Opt-in
  (Settings → Dictation) and requires the **Accessibility** permission (for the hotkey and the
  paste); `dictate` is a headless CLI probe for the pipeline.
- **Polish adapts to where you're typing.** In composition surfaces — AI chats (Claude, ChatGPT,
  Cursor…), editors, notes, documents, mail, browsers — the polish step restructures spoken
  brainstorming into the text you would have typed: ideas reordered, fragments merged, spoken
  lists rendered as lists, the word you settled on kept, thinking-out-loud dropped, every point
  preserved and nothing invented. Messaging apps get a light touch that keeps your sentence order
  and voice. The spoken language is always kept, including Russian sentences with English
  technical terms.

- **Choose the engine per meeting.** An untranscribed recording's detail pane now offers
  both **Transcribe** (free, on-device) and **Transcribe in cloud** (ElevenLabs Scribe, your
  key) side by side.
- **Per-tier transcript variants.** Re-transcribing a meeting with the other engine keeps the
  previous transcript + summary as a variant instead of overwriting it — switch between the
  On-device and Cloud versions from the tier badge in the meeting detail view.
- **Folder sizes.** Meeting rows, the detail view, and multi-selection now show each meeting's
  size on disk, and Settings totals your `~/Kleoth` footprint.
- **Remove Transcription.** Revert a meeting to its saved audio — the transcript, summary, and
  any variants move to the Trash (recoverable) while the recording, title, and speaker names
  stay, ready to re-transcribe. Available from the History context menu (multi-select works)
  and the detail toolbar.
- **Failed runs now explain themselves where you're looking.** When a transcription or
  summarization fails (e.g. an ElevenLabs payment/quota issue), the meeting keeps a visible
  record of it: a dismissible error card in the meeting detail view and a red "Failed" chip on
  its History row (hover for the message). Previously the error appeared only in the menu-bar
  popover's status line, so from the History window a failed cloud transcription just silently
  reverted to *Untranscribed*. Retrying, dismissing, or trashing the meeting clears it.

### Changed

- **Default summary model is now `z-ai/glm-5.3-flash`** (was the retired
  `google/gemini-3-flash-preview`). The dictation polish model defaults to
  `google/gemini-3.5-flash-lite` (median ~0.9 s per dictation in live measurements, vs 3–4 s on
  GLM) and falls through to `z-ai/glm-5.3-flash` when the primary is unreachable. A stored
  retired slug is migrated in memory on every launch and rewritten in the Keychain the first time
  Settings opens. Why not Gemini: accounts whose OpenRouter privacy settings enforce Zero Data
  Retention find every `google/*` model blocked (404 `zdr-violation-by-account`), while GLM works
  under both the no-train and ZDR guardrails. `google/gemini-3.8-flash` remains selectable in the
  picker — relax the guardrail at openrouter.ai/settings/privacy to use it.
- Cloud transcription (Scribe) requests for dictation send `no_verbatim=true` (fillers dropped
  server-side); meeting transcription is unchanged.
- **Transcription after recording is now opt-in.** Stopping a recording saves the audio and
  lists it as *Untranscribed*; transcription starts only when you choose an engine on the
  meeting (or turn on "Transcribe automatically after recording" in Settings). This applies to
  existing installs too — flip the new toggle to restore the old always-transcribe behavior.

### Fixed

- **Playback now plays both sides in both ears.** The built-in player live-downmixes the
  2-channel meeting file (your mic on the left, the other side on the right), so you no longer
  hear yourself only in the left ear. The file on disk keeps its channel layout.
- Over-amplified microphone peaks are now clamped during loudness normalization, preventing
  hard clipping in future recordings' combined audio.
- Summaries are no longer silently truncated: completions cut off at the output
  cap (`finish_reason == "length"`) are retried with a larger budget and a
  truncated result is surfaced as a failure rather than shipped half-empty.
- The onboarding "Start your first recording" button no longer no-ops after
  "Skip setup" — it routes to the permissions step so consent is acknowledged.

### Removed

- **Slack integration.** The Slack webhook export is gone — the `kleoth slack`
  CLI subcommand, the Settings webhook field, the "Post to Slack" Shortcut /
  App Intent, the `kleoth://slack-latest` URL verb, and the detail view's "Copy
  for Slack" action (replaced by a Slack-free **Copy Summary** that copies the
  rendered Markdown).

## [0.1.0] — 2026-06-06

First public release. A local-first, bot-free macOS meeting recorder.

### Added

- **On-device transcription by default.** Records your microphone and the other participants'
  system audio locally and transcribes on the Apple Neural Engine via WhisperKit — free, offline,
  and private. The model (~600 MB) downloads once on first use, then nothing leaves your machine.
- **Automatic multilingual transcription.** The spoken language is auto-detected per meeting
  (English, Russian, and many more); summaries are written in that same language. The language can
  also be pinned in Settings.
- **Exact "You vs. Them" separation.** Mic and system audio are captured as separate channels, so
  speaker attribution is precise without diarization guesswork.
- **Menu-bar app.** A lightweight `MenuBarExtra` agent: start/stop recording, browse your meeting
  history, read transcripts and summaries, and rename speakers — all from the menu bar.
- **Finder-like meeting management.** In the History window: double-click a meeting to rename it
  inline, ⌘-click / ⇧-click to select several, and delete with ⌫ or the context menu — deletions
  go to the Trash (recoverable), and a Show in Finder action jumps to the meeting folder.
- **First-run onboarding.** A guided welcome flow (with a welcome chime) walks you through naming
  yourself, granting microphone and system-audio permissions, and downloading the model.
- **Optional cloud transcription.** A per-meeting one-click "Fully transcribe" action sends a
  meeting to ElevenLabs Scribe (using your own key) for state-of-the-art accuracy, at 1× cost via a
  mono mixdown with channel-energy speaker attribution.
- **Optional AI summaries.** Generates a TL;DR, an overview, action items, and per-speaker
  highlights via OpenRouter (any model; default `google/gemini-3-flash-preview`), using your own
  key. A title is generated for untitled meetings.
- **Background processing.** Stopping a recording returns instantly — the meeting moves into your
  list and transcribes in the background while you start the next one. Jobs run one at a time.
- **Files you own.** Every meeting is a self-contained folder in `~/Kleoth` with the audio,
  `transcript.md`, `summary.md`, and JSON. No database, no lock-in.
- **`kleoth` CLI.** `transcribe`, `summarize`, `rename`, `render`, and `slack` subcommands for the
  same pipeline outside the app.
- **Integrations.** A Raycast extension (toggle/start/stop recording, search meetings, latest
  summary), App Intents for Shortcuts, a `kleoth://` URL scheme, and a configurable global hotkey.
  Optional calendar access names a meeting from the event you're in.
- **Slack export.** Render and post a meeting summary (title + TL;DR + top action items) to a Slack
  webhook.
- **Settings & usage.** Manage optional API keys (stored in the Keychain), the summary model, and
  the transcription language; a Usage section reports provider-side credit/quota.
- **Distribution.** A signed DMG build pipeline (`app/make-dmg.sh`) with a drag-to-Applications
  layout, prints a SHA-256, and is wired for Developer ID signing + notarization once enrolled.

### Known limitations

- Builds are **self-signed, not yet notarized** — first launch needs right-click → Open (Apple
  Developer Program enrollment pending).
- App Intents may not auto-surface in Spotlight/Shortcuts (SwiftPM doesn't run Apple's intents
  metadata extractor); the URL scheme and hotkey work regardless.
- No Whisper model-size picker yet; the default model is used.

[0.2.0]: ../../releases/tag/v0.2.0
[0.1.0]: ../../releases/tag/v0.1.0
