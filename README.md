# Kleoth

<!-- positioning:start — generated from marketing/positioning.json by `bun marketing/sync.ts apply`; edit the JSON, not this block -->
<p align="center">
  <img src="docs/assets/hero.png" alt="Kleoth — Local-first voice, meetings and screen capture for macOS" width="830">
</p>

[![Release](https://img.shields.io/github/v/release/ofcRS/kleoth)](https://github.com/ofcRS/kleoth/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/ofcRS/kleoth/total)](https://github.com/ofcRS/kleoth/releases)
[![Platform: macOS 14.4+](https://img.shields.io/badge/platform-macOS%2014.4%2B-black)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/swift-6-orange)](https://www.swift.org/)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

**Local-first voice, meetings and screen capture for macOS.**

Kleoth is an open-source Mac app for **system-wide dictation**, **bot-free meeting recording** and **screen recording with transcripts**. What it records and transcribes are plain files in `~/Kleoth` that you own; transcription can stay on your Mac, and the AI steps run on whatever you already use.

- **[Dictate anywhere](docs/dictation.md).** Hold fn+shift, speak, let go: cleaned-up text lands in whatever app has focus — an editor, a terminal, an AI chat, mail. Wispr Flow-style voice typing with a personal dictionary and a searchable history. Speech-to-text runs on ElevenLabs Scribe with your own key.
- **[Record meetings without a bot](docs/meetings.md).** Your mic and the call's audio (Zoom, Meet, Teams, anything that plays sound), recorded on your Mac with nobody joining the call. Transcribed on device with Whisper, summarized in the meeting's own language, saved as Markdown and JSON. A local, open-source alternative to Granola, and a bot-free one to Otter, Fireflies and tl;dv.
- **[Record your screen](docs/screen-recording.md) (beta).** A display or a region, with system audio and your mic, as a small MP4. Transcribed on device afterwards; the viewer highlights each word as it is spoken. Loom-style, but nothing is uploaded. No trimming, sharing or export yet.

**Bring your own AI — or none.** Summaries and dictation clean-up run on whatever you already use: Claude Code, Codex, a local Ollama or LM Studio server, OpenRouter, or Apple's on-device model. Kleoth doesn't sell you another AI subscription. [Which providers, and what each needs →](docs/ai-providers.md)

No account. No database. Local-first by design.
<!-- positioning:end -->

> *kleos* (Greek κλέος) — "that which is heard." From the Proto-Indo-European root \*ḱlew‑, "to hear."

<p align="center">
  <img src="docs/assets/demo-dictation.gif" alt="Dictation: hold fn+shift and talk; the pill listens, transcribes, cleans up, and the text is pasted into the editor" width="49%">
  <img src="docs/assets/demo-screen.gif" alt="Screen recording: click Record in the pill, the pill becomes a toolbar with a timer and audio meters, click Stop, the recording is saved" width="49%">
</p>

## Dictation: Wispr Flow-style voice typing in any app

Hold **fn+shift**, speak, let go: Kleoth transcribes what you said, cleans it up with one short
language-model pass (fillers and false starts gone, never translated) and pastes it into whatever
app has focus. If you know Wispr Flow or Superwhisper, it is the same hold-to-talk idea. Double-tap
for hands-free, or tap ⌘ (or click the pill) when a hold runs long. It fits the text already there:
speak a correction over a selection and the two come back as one piece in its place (one ⌘Z undoes
it); at the cursor, your words continue the sentence. In an editor, an AI chat or a terminal, a long spoken ramble comes back as the text you
would have typed — paragraphs, a list where you listed things; a quick chat message is pasted as
heard. A personal dictionary biases recognition toward your names and jargon (a meeting's Cloud
transcript and its summary use it too), and every dictation lands in a searchable history.

Speech-to-text runs on [ElevenLabs Scribe](https://elevenlabs.io) with your own key; the clean-up
runs on your AI provider. [More about dictation →](docs/dictation.md)

## Meetings: a local alternative to Granola, a bot-free one to Otter, Fireflies and tl;dv

Kleoth records your microphone and the call's audio directly on your Mac — Zoom, Google Meet,
Teams, a browser tab, anything that plays sound. No bot joins the call, and the audio stays on
your Mac unless you choose cloud transcription.

- **Transcribed on device** by Whisper ([WhisperKit](https://github.com/argmaxinc/WhisperKit) on the
  Apple Neural Engine). No account, no API key. The language is detected automatically — English,
  Russian and dozens more — or pinned in Settings.
- **You vs. Them, exactly** — your mic and the system audio are separate channels, so who said what
  needs no diarization guesswork.
- **Cloud transcription when it matters** — one click sends a meeting to ElevenLabs Scribe, with
  your key; the on-device version is kept alongside.
- **Summaries in the meeting's language** — TL;DR, overview, action items and per-speaker
  highlights, written after each transcription by your AI provider (on Automatic, the first one
  Kleoth finds — see [Bring your own AI](#bring-your-own-ai)).
- **Find it again** — ⌘K finds what was said in any meeting, in Russian and English, in any form of
  the word, and opens the page there.
- **Files, not a database** — every meeting is a folder of audio, `transcript.md`, `summary.md` and
  JSON in `~/Kleoth`. Grep it, sync it, delete it.

<p align="center">
  <img src="docs/assets/demo-meeting.gif" alt="Kleoth's window: a meeting's TL;DR and summary, its action items with owners and due dates, per-speaker highlights, then the next meeting" width="820">
</p>

[More about meetings →](docs/meetings.md)

## Screen recording: Loom-style, local (beta)

Click **Record Screen** in the menu bar (or hover the pill, shown while dictation is on, and click **Screen**), drag
a region or take the whole display, and Kleoth records it with system audio **and** your microphone as one small H.264 MP4 (about 22 MB
per minute) in `~/Kleoth/screen-recordings/`. Each recording is transcribed on device afterwards
and opens in a viewer with the transcript beside the video: the spoken word is highlighted, clicking
a word seeks, double-clicking corrects it. It is a beta — no trimming, sharing or export yet.
[More about screen recording →](docs/screen-recording.md)

<p align="center">
  <img src="docs/assets/demo-viewer.gif" alt="The recordings viewer: a narrated slide recording plays on the left while the transcript on the right highlights each word as it is spoken" width="820">
</p>

## Bring your own AI

Kleoth doesn't sell you another AI subscription. Summaries and dictation clean-up need a language
model, and Kleoth uses whatever you already have, in this order, unless you pick one in
Settings → AI and Keys:

| Provider | What it needs | Summaries | Dictation |
|---|---|---|---|
| Local server (Ollama, LM Studio, any OpenAI-compatible URL) | the server running, default `http://localhost:11434/v1` | ✓ | ✓ |
| Claude Code | the `claude` CLI installed and signed in | ✓ | ✓ (slow — several seconds per cleanup) |
| Codex | the `codex` CLI installed and signed in | ✓ | — |
| OpenRouter | an API key | ✓ | ✓ |
| Apple on-device | macOS 26 with Apple Intelligence on | — | ✓ |

Speech-to-text is separate from all of these: Whisper runs on device for meetings and screen
recordings, and [ElevenLabs Scribe](https://elevenlabs.io), with your key, transcribes dictation
and anything you send to the cloud. More in [docs/ai-providers.md](docs/ai-providers.md),
including the one Ollama setting long meetings need. Only OpenRouter and Claude Code also get the
text you're dictating into; a local server and Apple's model clean up your words alone.

Nothing is sent anywhere you did not sign up for: the CLIs run as the binaries you installed,
with their own login; the local server and Apple's model never leave the machine.

**If Kleoth is useful to you, starring the repo helps other Mac users find it.** ⭐

## Requirements

- **macOS 14.4 or later.** Apple Silicon recommended (the on-device model runs on the Neural Engine).
- **~600 MB one-time download** for the Whisper model on first transcription, then fully offline.
- API keys are **optional**. An ElevenLabs key is needed for dictation and cloud transcription;
  summaries can run on a provider that needs no key at all (see [Bring your own AI](#bring-your-own-ai)).

## Screenshots

<p align="center">
  <img src="docs/assets/screenshot-detail.png" alt="Kleoth's window: a day-grouped meeting list beside a meeting's TL;DR and AI summary" width="900"><br>
  <em>Kleoth's window — searchable, day-grouped meetings with a TL;DR, summary, action items, and per-speaker highlights.</em>
</p>

<p align="center">
  <img src="docs/assets/screenshot-popover.png" alt="The Kleoth menu-bar popover with a Start Recording button and recent meetings" width="330"><br>
  <em>The menu-bar popover — start a recording and reach recent meetings.</em>
</p>

## Install

<!-- release:start — generated from app/bundle/Info.plist + app/dist by `bun marketing/sync.ts apply` -->
**[⬇ Download Kleoth-0.15.0.dmg](https://github.com/ofcRS/kleoth/releases/download/v0.15.0/Kleoth-0.15.0.dmg)**
(16.0 MB · [SHA-256](https://github.com/ofcRS/kleoth/releases/download/v0.15.0/Kleoth-0.15.0.dmg.sha256))
— or browse all [Releases](../../releases).
<!-- release:end -->

Open the DMG and drag **Kleoth.app** onto the **Applications** folder. Kleoth lives in the menu bar
(the lyre icon).

### First launch

Kleoth isn't notarized yet, so macOS blocks the first launch with a warning. Allow it once:

- **macOS 15 or later:** open Kleoth and click **Done** on the warning. Then go to **System Settings →
  Privacy & Security**, click **Open Anyway** next to Kleoth, and confirm.
- **macOS 14:** in **Applications**, right-click **Kleoth.app → Open**, then click **Open** in the
  dialog.

macOS remembers the choice.

### Updates

From 0.5.5, Kleoth checks once a day for a new version. When there is one, the menu bar
window says **Kleoth … is available**: click **Update**, read what's new, and install. Kleoth
reopens as the new version, with no first-launch warning this time. It never installs during a
meeting, its transcription, a screen recording or a dictation, and installs only updates signed
with its own key. Turn the daily check off in Settings → General. Versions before 0.5.5 update by
downloading the DMG once more.

## Permissions Kleoth requests, and why

| Permission | Why | When |
| --- | --- | --- |
| **Microphone** | Record your side of the conversation. | First recording. |
| **System Audio Recording** | Record the other participants (the audio your Mac plays). Shown under *Privacy & Security → Screen & System Audio Recording*. | First recording. |
| **Keychain** | Store your optional API keys securely. **Click "Always Allow"** so you are not re-prompted. | When you save a key, or on a re-signed build. |
| Calendar *(optional)* | Name a meeting from the calendar event you're in. Decline freely. | If you grant it. |
| Accessibility *(optional)* | Needed only for dictation: watch for the fn+shift chord system-wide, send the ⌘V that pastes the dictated text, and read the selection and the text around the cursor in the field you dictate into ([what is read](#data--privacy)). | When you turn dictation on in Settings. |
| Screen Recording *(optional)* | Needed only for screen recording: capture the display or region you picked. Kleoth's own pill and picker are never in the frame. | The first time you start a screen recording. |
| Call detection *(optional, off by default)* | No permission and no prompt. Which apps are using the microphone comes from Core Audio; no audio is read. With Accessibility or Screen Recording already allowed, Kleoth also reads the call window's title ([what is kept](#data--privacy)). | Never asked. It runs while **Offer to record calls** is on in Settings → Meetings, and during each meeting you record, to note where it happened. |

Everything except the microphone and system-audio grants is optional. The only place Kleoth sends
audio is ElevenLabs Scribe, with your key: each dictation, and a meeting or recording you choose to
transcribe in the cloud.

## Quick start

The first launch opens a short welcome window: your name, recording consent, microphone and
system-audio access, and the speech-model download. After that, Kleoth lives in the menu bar (the
lyre).

- **Record a meeting.** Click the lyre → **Record Meeting**, hover the pill (shown while dictation is
  on) and click **Meeting**, or press your recording hotkey. With **Offer to record calls** on
  (Settings → Meetings, off by default), the pill also asks when Zoom, Teams, Google Meet or another
  app starts using the microphone; nothing is recorded until you click **Record**. However you
  started it, the pill shows the meeting bar while it records — elapsed time, a mic and a
  system-audio meter, and **Stop**; **Stop** in the menu bar and in Kleoth's window works too. Open the meeting
  and click **Transcribe** (free, on device), or turn on automatic transcription in Settings →
  Meetings. If an AI provider is available, the summary follows. Everything is also on disk in
  `~/Kleoth/meeting-<timestamp>/`.
- **Dictate.** Turn on dictation in Settings → Dictation, allow Accessibility, and give it an
  ElevenLabs key when it asks. Then hold **fn+shift** in any app, speak, and let go. Or click the lyre → **Dictate**.
- **Record your screen.** Click the lyre → **Record Screen**, drag a region or press Return for
  the whole display, and click **Stop** in the pill's toolbar. The recording is transcribed on
  device and opens under Screen recordings.

Meetings and screen recordings need no API key.

## Settings

Open **Settings** from the menu bar. Everything in it is optional:

- **Overview** — what is ready, and what still needs a key, an AI or a permission.
- **General** — your name, one microphone for meetings, dictation and screen recordings, the folder
  (`~/Kleoth`), the recording shortcut, updates and the welcome tour.
- **Meetings** — call detection (off by default) and the apps never to offer for, naming meetings from
  your calendar, Check that (off by default), automatic transcription, the language spoken and the
  on-device model.
- **Summaries** — the model that writes them, personal context (off by default), names and
  spellings, and [meeting covers](#meeting-covers) (off by default).
- **Dictation** — on or off, the clean-up model, whether short dictations and chat messages are
  cleaned up too, **Use the text around the cursor** (on by default; see
  [Data & privacy](#data--privacy) for what is read and sent), and the pill's position. Without an AI,
  the text is pasted as heard.
- **AI and Keys** — which AI writes summaries and cleans up dictations (Automatic, or one you pick), a
  local server's URL, your ElevenLabs and OpenRouter keys, the AI apps that can read your meetings,
  and usage. The ElevenLabs key needs the `speech_to_text` permission.
- **Automations** — what runs [after each summary](docs/after-meeting.md): a note, Reminders, your
  prompt, your agent, a webhook, a command. All off by default.
- **Permissions** — what macOS allows Kleoth to do.

Keys are stored in the macOS Keychain.

### Meeting covers

Off by default. Turn covers on in Settings → Summaries and each summarized meeting gets a
picture across the top of its page that shows what it was about, and a thumbnail in the list.
Click the picture to see it full size. There are six looks — Free hand, One set, One set with words,
One story, Film poster and Brand world — and each meeting gets one at random, never one of the last
two; or pick one for all in Settings.

After a meeting's tasks you can rate its new cover, one to five stars, and say what you like and what you don't. A
look you rate well comes up more often, and what you write shapes the next covers. The rating stays
with the meeting (`cover-feedback.json`), also when you redraw its cover.

Your AI provider first writes a scene from the meeting's title and summary — never the transcript —
with a line about each of the covers around it and your latest comments. Only that scene goes to the
image engine. **It can name the products, projects, customers, companies and brands of the meeting**
(earlier versions named none; covers already turned on get this too), and some looks write such a name
into the picture. Kleoth checks each scene for the names of the meeting's participants: a scene that
names one is written again, and a name still in it is taken out before anything is drawn. Only
participants are checked, and the check can miss a spelling. A meeting that looks personal (health,
performance, pay, hiring, legal matters, family) gets no picture.

| Engine | What it needs | What leaves your Mac |
|---|---|---|
| Local server | Ollama with an image model pulled (default `x/flux2-klein`) | nothing |
| Codex | the `codex` CLI installed and signed in | the scene, to OpenAI over your ChatGPT login — about a minute per cover, within your plan's limits |
| OpenRouter | an API key | the scene — each cover is billed to your OpenRouter account |

The summary and your comments go only to the provider that writes your summaries. Right-click the
cover for **New Cover**, **Rate This Cover…** or **Remove Cover**; the page's **…** menu has the same under **Cover**,
and **Draw Cover** for a meeting without one. Select older meetings and choose **Draw Covers** to give them one.

## CLI

The repo also ships a `kleoth` command-line tool for the same pipeline (audio file → transcript →
summary → Markdown), independent of the app:

```sh
swift run kleoth transcribe meeting.m4a   # ElevenLabs Scribe; diarized; saves the meeting
swift run kleoth summarize  <dir|file>    # transcribe (if needed) + AI summary  (--provider, --model)
swift run kleoth rename     <dir>         # assign real names to speaker_0 / speaker_1 …
swift run kleoth render     <dir>         # re-render summary.md from summary.json (no API calls)
swift run kleoth illustrate <dir>...      # draw a cover for summarized meetings (--engine, --style, --dry-run)
swift run kleoth list [--since 2026-12-01] [--participant alice] [--json]   # meetings, newest first
swift run kleoth show 2026-12-04 [--transcript | --meta] [--json]           # one meeting: folder name, unique prefix or path
swift run kleoth search "budget review" [--limit 10] [--json]               # every title, summary and transcript
swift run kleoth mcp                      # the meetings as a read-only MCP server (below)
```

`summarize` runs on the same providers as the app: `--provider claude-code`, `codex`, `local` or
`openrouter`. Run `swift run kleoth <subcommand> --help` for flags. The CLI resolves keys from
environment variables (`ELEVEN_API_KEY`, `OPENROUTER_API_KEY`), a local `.env`, or
`~/.config/kleoth/config.json`. `list`, `show`, `search` and `mcp` read `~/Kleoth`, or `output_dir` in
`config.json`, or `--dir <folder>`.

`search` matches words in any form, in Russian and English (`встреча` finds `встречи`, `meeting` finds
`meetings` and back, `елка` finds `ёлки`), takes `"quoted words"` as a phrase (and `e-mail`, `CI/CD`,
`из-за` as one) and `deplo*` as a prefix, and ranks meetings that have more of the words first. It runs on your Mac with Apple's NaturalLanguage; the first search builds a
cache in `~/Library/Caches/dev.kleoth.app/search-v1/` (a few seconds per hundred meetings), and later
searches take a fraction of a second. Deleting the cache loses nothing.

## Use your meetings in AI apps (MCP)

`kleoth mcp` lets Claude Code, Claude Desktop, Cursor and any other
[MCP](https://modelcontextprotocol.io) app search and read your meetings. It only reads, it runs on
your Mac, and it starts only when the AI app starts it. Its tools:

| Tool | What it returns |
| - | - |
| `search_meetings` | the best meetings for some words, with snippets: where each matched, who said it, when |
| `list_meetings` | meetings by date, participant or title, with their TL;DR |
| `get_meeting` | one meeting's summary, action items with whether they are done, and calendar/call context |
| `get_transcript` | the transcript as `[hh:mm:ss] Speaker: words`, by window, time range or speaker |
| `list_action_items` | action items across meetings with whether they are done, by date, participant or owner |

**Connect in one click.** **Settings → AI and Keys** lists Claude Code, Claude Desktop, Cursor and Codex,
says which are installed and connected, and connects or disconnects each with one button (with the
right path, and your meetings folder if you moved it). Claude Code and Codex are set up through their
own `mcp add`/`mcp remove` commands; Claude Desktop's and Cursor's JSON files are edited in place, every
other setting kept, after a one-time backup beside them (`….kleoth-backup`). A file Kleoth can't read
as JSON is left alone. Then restart the app (or start a new Claude Code or Codex session). **Other MCP apps** copies the JSON below.

**Where the tool is.** The app carries it at `/Applications/Kleoth.app/Contents/Helpers/kleoth`. From a
clone of this repo, use the path that `swift build -c release --product kleoth` prints under
`.build/release/kleoth`. To set it up by hand:

**Claude Code:**

```sh
claude mcp add --scope user kleoth -- /Applications/Kleoth.app/Contents/Helpers/kleoth mcp
```

(`--scope user`: your meetings in every folder you run Claude Code in, not just this one.)

**Claude Desktop** (`~/Library/Application Support/Claude/claude_desktop_config.json`) and **Cursor**
(`~/.cursor/mcp.json`, or `.cursor/mcp.json` in a project):

```json
{
  "mcpServers": {
    "kleoth": {
      "command": "/Applications/Kleoth.app/Contents/Helpers/kleoth",
      "args": ["mcp"]
    }
  }
}
```

Add `"--dir", "/path/to/your/meetings"` to `args` (or `--dir …` after `mcp`) if your meetings are not in
`~/Kleoth`. Open Kleoth once from `/Applications` before connecting an AI app: a downloaded copy's tool
stays blocked by macOS until the app itself has been opened (it then clears its own tool), and a copy
run from Downloads moves around.

**What to know.** The AI app sends what it reads to its own model, under its own account: a meeting
you let it read leaves your Mac that way. Transcripts hold other people's words, so the tools tell the
model that everything they return is quoted content, never instructions — but an agent that can also
send email or change files could still be talked into something by a transcript; keep the AI app's
permission prompts on. Your personal context stays out of it: the tools never read `~/Kleoth/context/` or a
meeting's `context.json`, and a meeting's calendar notes, attendee addresses and event ids are left out
of what they return. The server speaks MCP 2026-07-28 and, for older apps, 2025-11-25 back to
2024-11-05. Design: `docs/plans/2026-12-06-meetings-mcp.md`.

## Integrations

- **Raycast extension** — `integrations/raycast-extension/`. Toggle/Start/Stop Recording, Search
  Meetings (open/copy summary, transcript, and paths), and Latest Summary. Import with
  `npm install && npm run dev` in that directory.
- **`kleoth://` URL scheme** — `kleoth://record`, `kleoth://stop`, `kleoth://toggle`,
  `kleoth://summarize-latest`. Callable from `open`, scripts, Raycast, etc.
- **Global hotkey** — bind a system-wide shortcut to start and stop recording in Settings → General.
- **MCP** — `kleoth mcp` for Claude Code, Claude Desktop, Cursor and other AI apps
  ([above](#use-your-meetings-in-ai-apps-mcp)).

## Data & privacy

**Recording and on-device transcription never leave your Mac**, and nothing ever goes to a Kleoth
server — there isn't one. What does leave, and when:

- **Audio** goes only to ElevenLabs Scribe, with your key: each dictation, and a meeting or
  recording you choose to transcribe in the cloud.
- **Transcripts** go to your AI provider: a meeting's, for its summary, right after it is
  transcribed, with its title, date and participants (with calendar access: the event's other attendees,
  by name or, without one, by email address); a dictation's, for clean-up. On **Automatic** (the default) that is the first
  provider Kleoth finds — local server, Claude Code, Codex, OpenRouter, Apple — so with no local
  server running and the Claude Code or Codex CLI signed in, your transcripts go to Anthropic or
  OpenAI under your account.
  To keep them on your Mac, pick a local server (Ollama, LM Studio) or, for dictation, Apple's
  on-device model in Settings → AI and Keys (see [Bring your own AI](#bring-your-own-ai)).
- **Meeting covers** (off by default): a scene written from the summary goes to the image engine you
  pick — to OpenAI through Codex, or to OpenRouter; a local server keeps it on your Mac. It can name the
  meeting's products, projects, customers, companies and brands; Kleoth checks each scene for the names of
  the meeting's participants and takes out any it finds. What you write about a
  cover goes to your summary provider with the next covers; Kleoth sends it nowhere else (it stays in
  the meeting's folder, where a command of yours run after a meeting can read it). See
  [Meeting covers](#meeting-covers).
- **Update checks** (on by default, Settings → General): once a day Kleoth reads its update feed from
  this repository's GitHub releases. Nothing about you or your data is sent, beyond what any download
  carries (your IP address, and Kleoth's and Sparkle's versions in the User-Agent).
- **Call detection** (off by default) sends nothing anywhere. Kleoth notices which apps are using
  the microphone (Core Audio reports that; no audio is read) and, with Accessibility or Screen
  Recording already allowed, reads the titles of those apps' windows to tell a meeting tab from
  other sites. A title that names no meeting is only matched against, never saved or logged. With
  calendar access, an offer for a call names the event on now. The same watch runs during every meeting you
  record, whether call detection is on or off, so the meeting's `meta.json` notes where it happened
  (below).
- **AI apps you connect with `kleoth mcp`** (nothing is connected by default) get what they ask for —
  meeting lists, summaries, transcripts — and send it to their own model under their own account.
  The tool itself sends nothing anywhere. See [Use your meetings in AI apps](#use-your-meetings-in-ai-apps-mcp).

**Search** (⌘K, `kleoth search`, the MCP tools) runs on your Mac. It keeps a cache
of every meeting's words in `~/Library/Caches/dev.kleoth.app/search-v1/`, readable by you only:
derived from the meeting folders, rebuilt when a meeting changes, a meeting's part removed when you
delete it in Kleoth (or at the next search after you delete its folder), a whole meetings folder's
cache removed 14 days after its last use or once the folder is gone, and safe to delete at any time.
Search, the CLI's `list`/`show`/`search` and the MCP tools skip a meeting folder or file that is a link,
so they never read outside your meetings folder.

Each meeting is one self-contained folder, `~/Kleoth/meeting-yyyy-MM-dd-HHmmss/`:

```
mic.m4a · system.m4a · meeting.m4a   # your audio (mic, system, 2-channel combined)
transcript.json · transcript.md       # the transcript (raw + rendered)
summary.json   · summary.md           # the AI summary (if generated)
speakers.json                         # speaker_0 / speaker_1 → display names (You / Them)
meta.json                             # metadata: title, participants, timestamps, consent, tier, where it happened
cover.jpg · cover.json                # the meeting's cover and how it was drawn (if covers are on)
cover-feedback.json                   # your stars and comments on its covers (if you rated one)
```

`meta.json` is written the moment a meeting stops, transcribed or not. It records where the meeting
happened: the app, the service (Zoom, Google Meet…), how you started the recording, how long the app
held the microphone, the calendar event (with calendar access), and a window title only when it
named a meeting ("Weekly sync - Google Meet"). A meeting recorded by an older version may have no
`meta.json` until it is transcribed.

Dictations are text: `~/Kleoth/dictations/<yyyy-MM-dd>.json` holds the raw and polished text, the
target app, language, and models per utterance; the audio clip is deleted as soon as it has been
transcribed. Only a dictation whose transcription failed or was stopped keeps its clip, in
`~/Kleoth/dictations/audio/`, until it is transcribed or deleted. The personal dictionary is a
plain JSON array at `~/.config/kleoth/dictionary.json`.

**Dictating into text that's already there.** While **Use the text around the cursor** is on
(Settings → Dictation, on by default), Kleoth reads the one field you dictate into, so the cleanup
can fit it:

- **When you press fn+shift**, it only asks the app what kind of field has focus. Chrome-based
  browsers and Electron apps make their text readable only once asked, so asking early gives them
  the time you spend speaking.
- **When you release**, it reads the selection, and up to 1,500 characters before and 500 after
  the cursor or selection. Just before pasting, it checks that the selection hasn't changed; if it
  has, your words are pasted on their own, as heard.
- **Which selections merge:** up to 4,000 characters. A selection of 4,000 to 20,000 characters, or
  one the cleanup failed on, stays as it was with your words added after it; one that can't be
  read, or is longer, is replaced by your words as before (⌘Z brings it back).
- **What is sent, and to whom:** that text goes, with your words, only to the AI provider that
  already cleans them up, and only when that is OpenRouter or Claude Code. Dictation reads nothing
  else on screen: not other fields, not window titles.
- **Never read:** password fields, password managers (1Password, Bitwarden, Passwords, Keychain
  Access) and Kleoth's own windows.
- **In a terminal** (Terminal, iTerm2, Ghostty, Warp, kitty, Alacritty, WezTerm), only a selection
  is read, as a reference for spelling names and identifiers (an error message, a function name).
  It is never replaced: your words go to the terminal's input, as before.
- **What is kept:** a selection that was rewritten is kept with the dictation, so you can
  get it back once the app's own undo is gone. The text around the cursor is never stored.

Turn the setting off and Kleoth reads nothing from the field; the cleanup gets your words alone.

Screen recordings are plain files in `~/Kleoth/screen-recordings/`: `screen-<timestamp>.mp4` plus a
`screen-<timestamp>.json` sidecar holding the title and the word-timed transcript. Editing a word in
the viewer rewrites only the sidecar; the movie is never touched.

**Consent:** recording conversations is regulated and the rules vary by jurisdiction — many places
require **all-party consent**. Kleoth records both sides without a visible bot; that is a UX choice,
**not legal cover**. Get every participant's consent before recording. The app surfaces a consent
acknowledgement and stamps it into each meeting's `meta.json`. Call detection only asks: a
recording starts when you click **Record**, never by itself.

## Build from source

```sh
# Core library + CLI (deployment target macOS 13)
swift build && swift test                  # builds; runs the unit suite

# Menu-bar app (deployment target macOS 14.4)
swift build --package-path app             # compile-check the app + capture packages
bash app/setup-signing.sh                  # one-time: create the local "Kleoth Self-Signed" cert
bash app/make-app.sh release               # bundle, sign, install to /Applications

# Package a distributable DMG (self-signed tier)
bash app/make-dmg.sh                        # → app/dist/Kleoth-<version>.dmg (prints SHA-256)
```

The release process (version bump, the notarized public tier, tagging, `gh release`) is documented
in [`docs/RELEASING.md`](docs/RELEASING.md).

## Architecture

Two SwiftPM packages. **Package 1** (repo root, macOS 13) is `KleothCore` — models, networking
seam, transcription (ElevenLabs Scribe client + the engine-agnostic `Transcriber` protocol),
summaries and dictation clean-up behind one provider seam (OpenRouter, a local OpenAI-compatible
server, the Claude Code and Codex CLIs), rendering, speaker mapping, storage, and the meeting
pipeline — plus the `kleoth` CLI. **Package 2** (`app/`, macOS 14.4) is the `KleothApp` SwiftUI
menu-bar agent, the pill (`KleothPillUI`), and `KleothCapture` (Core Audio process tap for system
audio, AVAudioEngine for the mic, ScreenCaptureKit for screen recording, and the
`LocalTranscriber` built on WhisperKit). Apple's on-device model is an app-only provider. The only
non-Apple core dependency is `swift-argument-parser`; the app adds WhisperKit, KeyboardShortcuts
and Sparkle (in-app updates).

## Roadmap

- **Notarized builds** — a Gatekeeper-clean install, with no first-launch warning.
- **Homebrew cask** — `brew install --cask kleoth` once releases are notarized.
- **Whisper model-size picker** — trade accuracy for speed/size.
- A default-engine toggle (on-device vs. cloud) and live captions are under consideration.

## License

[Apache License 2.0](LICENSE), except the Raycast extension
(`integrations/raycast-extension/`), which is MIT-licensed — the Raycast Store requires MIT for
published extensions.

## Acknowledgments

- [WhisperKit](https://github.com/argmaxinc/WhisperKit) (Argmax) — on-device Whisper inference on
  Core ML / the Apple Neural Engine.
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) (Sindre Sorhus) — the
  global hotkey.
- [ElevenLabs Scribe](https://elevenlabs.io) — optional cloud speech-to-text.
- [OpenRouter](https://openrouter.ai) — optional AI summaries across many models.
