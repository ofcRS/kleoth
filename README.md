# Kleoth

<!-- positioning:start — generated from marketing/positioning.json by `bun marketing/sync.ts apply`; edit the JSON, not this block -->
<p align="center">
  <img src="docs/assets/hero.png" alt="Kleoth: Dictation, meeting notes and screen recording for macOS" width="830">
</p>

[![Release](https://img.shields.io/github/v/release/ofcRS/kleoth)](https://github.com/ofcRS/kleoth/releases/latest)
[![Platform: macOS 14.4+](https://img.shields.io/badge/platform-macOS%2014.4%2B-black)](https://www.apple.com/macos/)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

Kleoth is an open-source app for the menu bar of a Mac. It does three things:

- **[Dictation](docs/dictation.md).** Hold fn+shift, speak, let go. The text is cleaned up and pasted into the app you are in. It needs an ElevenLabs key: the sound goes to ElevenLabs.
- **[Meetings](docs/meetings.md).** Records your microphone and the sound of the call. No bot joins the call. The meeting is transcribed on your Mac, and an AI you choose writes a summary with tasks.
- **[Screen recording](docs/screen-recording.md) (beta).** Records a display or a part of it, with the sound of the Mac and your microphone, as an MP4, and transcribes it on your Mac. No trimming, sharing or export yet.

Summaries and the clean-up of dictations use an AI you already have: Claude Code, Codex, a local server such as Ollama or LM Studio, OpenRouter, or Apple's model on the Mac. [What each one needs](docs/ai-providers.md)

Recordings, transcripts and summaries are files in `~/Kleoth`. There is no account and no Kleoth server.
<!-- positioning:end -->

- [Install](#install)
- [Use](#use)
- [What leaves your Mac](#what-leaves-your-mac)
- [Permissions](#permissions)
- [The AI](#the-ai)
- [Build from source](#build-from-source)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/meeting-page-dark.png">
    <img src="docs/assets/meeting-page-light.png" alt="Kleoth's window: the list of meetings, and a meeting's page with its cover, summary, tasks, overview and player" width="900">
  </picture>
</p>

## Install

You need a Mac with Apple silicon and macOS 14.4 or later. API keys are optional for meetings and screen recordings.

<!-- release:start — generated from app/bundle/Info.plist + app/dist by `bun marketing/sync.ts apply` -->
**[Download Kleoth-0.16.0.dmg](https://github.com/ofcRS/kleoth/releases/download/v0.16.0/Kleoth-0.16.0.dmg)**
(16.4 MB · [SHA-256](https://github.com/ofcRS/kleoth/releases/download/v0.16.0/Kleoth-0.16.0.dmg.sha256))
or an older version from [Releases](../../releases).
<!-- release:end -->

Open the DMG and drag **Kleoth.app** onto the **Applications** folder.

Kleoth is signed with its own certificate and not notarized by Apple, so macOS blocks the first launch. Allow it once:

- **macOS 15 or later:** open Kleoth and click **Done** on the warning. Then go to **System Settings → Privacy & Security**, click **Open Anyway** next to Kleoth, and confirm.
- **macOS 14:** in **Applications**, right-click **Kleoth.app**, choose **Open**, then click **Open**.

A welcome window then asks for your name, recording consent and access to the microphone and call audio. It also downloads the speech model, once, about 626 MB.

When macOS asks about the Keychain, click **Always Allow**. Kleoth keeps its settings and keys there. macOS asks again after each update.

### Updates

Kleoth looks for a new version once a day and says so in the menu bar window. It installs only when you click, only updates signed with its own key, and never during a recording, a transcription or a dictation. You can turn the check off in Settings → General. Versions before 0.5.5 have to be updated by downloading the DMG.

## Use

Kleoth is the lyre in the menu bar.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/menu-bar-dark.png">
    <img src="docs/assets/menu-bar-light.png" alt="The menu bar window: Record Meeting, Dictate and Record Screen, the next event, and the latest meetings, dictation and screen recording" width="320">
  </picture>
</p>

### Meetings

Click **Record Meeting**, or set a shortcut in Settings → General. While a meeting records, a small bar at the edge of the screen (the pill) shows the time, both sound levels and **Stop**. Afterwards click **Transcribe On-device** on the meeting's page, or turn on automatic transcription in Settings → Meetings. The summary follows if you have an AI set up.

- You and the others are recorded separately, so the transcript knows who spoke.
- The language is detected, or you pick it. The summary is in the language of the meeting.
- **Fully Transcribe in the Cloud** sends the sound to ElevenLabs instead, with your key. The first transcript is kept.
- ⌘K searches meetings, dictations and screen recordings, in any form of a word in Russian and English.
- Kleoth can offer to record when a call starts, name a meeting from your calendar, draw a cover for it, and run something after the summary: a note, reminders, a webhook, a prompt, an agent or your own command. All of it is off until you turn it on.

[More about meetings](docs/meetings.md) · [After a meeting](docs/after-meeting.md) · [Covers](docs/meetings.md#meeting-covers)

**Consent:** many places require everybody in a call to agree to a recording. Kleoth joins no call, so nobody sees that you record. Ask first. Kleoth asks you to confirm this and writes it into the meeting's `meta.json`.

### Dictation

Turn it on in Settings → Dictation, allow Accessibility and add an ElevenLabs key. Then hold **fn+shift** in any app, speak, and let go. Double-tap for hands-free.

<p align="center">
  <img src="docs/assets/demo-dictation.gif" alt="Holding fn+shift and speaking: a small bar shows the sound, then the cleaned-up text appears in the editor" width="640">
</p>

An AI removes fillers and false starts. It never translates. Messages in chat apps and short dictations are usually pasted as heard. Without an AI all of them are.

[More about dictation](docs/dictation.md)

### Screen recording (beta)

Click **Record Screen**, drag a region or press Return for the whole display, and click **Stop** in the bar. The recording is an MP4, about 22 MB a minute. Its transcript stands beside the video, and a click on a word goes there.

<p align="center">
  <img src="docs/assets/demo-screen.gif" alt="Starting a screen recording from the bar at the edge of the screen, the timer and sound levels while it records, then Stop" width="640">
</p>

[More about screen recording](docs/screen-recording.md)

### Command line and AI apps

The `kleoth` command lists, searches, transcribes and summarizes meetings. `kleoth mcp` lets Claude Code, Claude Desktop, Cursor, Codex and other MCP apps read them. Settings → AI and Keys connects those four with one click. There is also a [Raycast extension](integrations/raycast-extension/) and a `kleoth://` URL scheme (`record`, `stop`, `toggle`, `summarize-latest`, `meeting/<folder>`).

[Command line and MCP](docs/cli.md)

## What leaves your Mac

Recording and on-device transcription send nothing. There is no Kleoth server and no telemetry. Everything else is in this table, and goes out under your own accounts.

| What | To whom | When |
|---|---|---|
| The sound of a dictation, and your names and spellings | ElevenLabs | each dictation |
| The sound of a meeting or screen recording, and for a meeting your names and spellings | ElevenLabs | only when you choose the cloud transcript |
| A meeting's transcript, title, date and people, and your names and spellings | the AI for summaries | after each transcription |
| The text of a dictation, the app's name, your names and spellings; with OpenRouter and Claude Code also your selection and up to 2,000 characters around the cursor | the AI for dictation | when it is cleaned up. The text around the cursor can be turned off |
| Your profile, notes about people, event notes, up to three earlier meetings | the AI for summaries | only with personal context on |
| The title, summary, tasks and your comments on covers; then a scene written from them, which can name products, projects and companies | the AI for summaries; then the image engine you pick | only with covers on |
| What an AI app reads through `kleoth mcp` | that app's own AI | only when you connect one |
| The summary and tasks, and for some of them the transcript | your webhook, agent, prompt or command; a Reminders list, which may sync with iCloud | only with that [automation](docs/after-meeting.md) on |
| The sound of the call; the words, title, people and event notes | ElevenLabs; your own T3 Code agent over SSH | only with Check that on |
| Your IP address and the versions of Kleoth and Sparkle | GitHub | the daily look for updates |
| Your IP address | Hugging Face | the one download of the speech model |

The AI is **Automatic** at first: Kleoth takes the first one it finds. If you use Claude Code or Codex on this Mac and run no local server, that means Anthropic or OpenAI. To keep the text on your Mac, pick a local server, or for dictation Apple's model, in Settings → AI and Keys.

If you allow the calendar, the event's title and people go with the transcript too. Of an e-mail address only the part before the @ is sent.

Your data is in `~/Kleoth`: a folder for each meeting ([what is in it](docs/meetings.md#a-meetings-folder)), a JSON file a day for dictations, an MP4 and a JSON file for each screen recording. The search keeps an index in `~/Library/Caches/dev.kleoth.app`, readable by you only. You can delete it at any time.

## Permissions

| Permission | For | Asked |
|---|---|---|
| Microphone | everything Kleoth records | in the welcome window, or at the first recording |
| System Audio Recording | the other people in a call | in the welcome window, or at the first recording |
| Accessibility | dictation: to hear fn+shift, paste, and read the text around the cursor | when you turn on dictation |
| Screen Recording | screen recordings | at the first one |
| Calendar | a meeting's title and people, and today's next calls in the menu | when you click |
| Reminders | adding a meeting's tasks to a list | when you click |

Only the first two are needed for meetings. The offer to record a call asks for none: it looks at which app uses the microphone, not at the sound. If Accessibility or Screen Recording is allowed already, it also reads the title of the call's window.

## The AI

Kleoth works without one: you get transcripts but no summaries, and dictations are pasted as heard. On Automatic it takes the first in this order:

| AI | Needs | Summaries | Dictation |
|---|---|---|---|
| Local server: Ollama, LM Studio, any OpenAI-compatible URL | the server running, by default at `http://localhost:11434/v1` | yes | yes |
| Claude Code | the `claude` command, signed in | yes | yes, a few seconds slower |
| Codex | the `codex` command, signed in | yes | no |
| OpenRouter | an API key | yes | yes |
| Apple's model on the Mac | macOS 26 with Apple Intelligence on | no | yes |

Speech is separate: Whisper on your Mac for meetings and screen recordings, [ElevenLabs Scribe](https://elevenlabs.io) for dictation and cloud transcripts. An ElevenLabs key needs the `speech_to_text` permission.

[More about the AI](docs/ai-providers.md), with the one setting Ollama needs for long meetings.

## Build from source

```sh
swift build && swift test             # the core and the kleoth command (macOS 13 or later)
swift build --package-path app        # the app (macOS 14.4 or later)
bash app/setup-signing.sh             # once: makes the local "Kleoth Self-Signed" certificate
bash app/make-app.sh release          # builds, signs and installs /Applications/Kleoth.app
bash app/make-dmg.sh                  # app/dist/Kleoth-<version>.dmg
```

There are two Swift packages. The one in the root has `KleothCore` (transcripts, summaries, storage, search) and the `kleoth` command. The one in `app/` has the app, the capture of sound and screen, and Whisper. Releases are made by [docs/RELEASING.md](docs/RELEASING.md).

## License

[Apache License 2.0](LICENSE). The Raycast extension in `integrations/raycast-extension/` is under the MIT license, as the Raycast Store requires.

Kleoth uses [WhisperKit](https://github.com/argmaxinc/WhisperKit), [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts), [Sparkle](https://sparkle-project.org) and [swift-argument-parser](https://github.com/apple/swift-argument-parser).
