# Meetings

Kleoth records your microphone and the sound of the call: Zoom, Google Meet, Microsoft Teams, a browser tab, or anything else that plays on your Mac. No bot joins the call. It transcribes on the Mac and writes the transcript and a summary into a folder.

[Back to the README](../README.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/call-page-dark.png">
    <img src="assets/call-page-light.png" alt="The page of a call that records: the time, Stop, the sound of You and Them, an answer from Check that, and the summary and open tasks from last time" width="900">
  </picture>
</p>

## How it works

1. **Record.** Click **Record Meeting** in the menu bar window, **Meeting** on the pill at the edge of the screen (it is there while dictation is on), press your shortcut, or open `kleoth://record`. The first time, Kleoth asks you to confirm that everybody agrees to the recording.
2. **During the call** the pill shows the time, the levels of your microphone and of the call, and **Stop**. If the call's level stays flat while others talk, allow Kleoth under System Settings → Privacy & Security → Screen & System Audio Recording. The page of the call opens with a click on the red strip over the list. It has the same, and for a repeating event the summary of the last one.
3. **Transcribe.** Click **Transcribe On-device**, or turn on automatic transcription in Settings → Meetings. It uses Whisper large-v3 turbo through [WhisperKit](https://github.com/argmaxinc/WhisperKit) and needs no internet once the model is there. **Fully Transcribe in the Cloud** sends the sound to [ElevenLabs Scribe](https://elevenlabs.io) with your key. If you do both, both are kept, and you switch between them behind the info button.
4. **Who spoke.** Your microphone and the call are recorded separately, so the transcript has You and Them. Give speakers their names with **Rename Speakers…**. In an event with one other person, Them gets that name by itself. If you use loudspeakers, words you say over the others can be given to Them.
5. **Summary.** It follows each transcription and has a short summary, tasks, an overview and what each person said, in the language of the meeting. An incomplete answer is asked for once more. If that fails too, nothing is saved, and the page says why and offers **Try Again**. You can tick tasks and add them to Reminders.

⌘K searches meetings, dictations and screen recordings: titles, summaries, tasks and what was said, with words in any form in Russian and English. ⌘F searches the open page.

## Offers to record a call

Off by default: **Offer to record calls** in Settings → Meetings. When another app starts using the microphone, the pill asks, for example, "Zoom call — record it?".

- Nothing is recorded before you click **Record**. The seconds before the click are missing.
- The question comes after 5 seconds for call apps (Zoom, Teams, FaceTime, Webex), 8 for a call in a browser, 30 for chat apps (Slack, Discord, Telegram) and a minute for anything else.
- ✕, or no answer for 30 seconds, means not for this call. **Never for Zoom** stops the offers for that app. Settings → Meetings lists these and can undo them.
- There is no offer during a recording or a dictation, or while the pill is hidden.
- When the call app lets go of the microphone, the pill suggests once, 20 seconds later, to stop. Kleoth never stops by itself.

Kleoth looks only at which app uses the microphone. It does not listen and asks for no new permission. If Screen Recording or Accessibility is allowed already, it reads the call window's title to tell a meeting from another site. A title that names no meeting is not saved. The same look happens during every meeting you record, so that its `meta.json` can say where it was.

## Check that

Off by default. If you run a T3 Code agent on a machine you reach over SSH, a shortcut during a meeting (⌥⌘A) sends it what was just said and shows its answer in a card. Screen sharing leaves the card out. The sound goes to ElevenLabs. The words, title, people, event notes and your context file go to the agent. The agent is asked only to read, but nothing locks it. Set it up in Settings → Meetings.

## Personal context

Off by default. With it on, the AI for summaries also gets your profile (`~/Kleoth/context/me.md`), your notes about the people in the meeting, the event's notes, and up to three earlier meetings in which everybody here took part. E-mail addresses, link passwords and PIN lines are removed. Settings → Summaries shows what would be sent.

## Meeting covers

Off by default. With covers on (Settings → Summaries), each meeting with a summary gets a picture of what it was about. There are six looks. Each meeting gets one at random, or you pick one for all. You can rate a cover, and looks you rate well come up more often.

The AI for summaries writes a scene from the title, summary and tasks, the covers nearby and your comments on earlier ones. It never gets the transcript for this. Only the scene goes to the image engine. **The scene can name products, projects, customers, companies and brands.** Names of the meeting's participants are taken out. The check covers only participants and can miss a spelling. A meeting that looks personal (health, performance, pay, hiring, legal matters, family) gets no picture.

| Engine | Needs | Where the scene goes |
|---|---|---|
| Local server | Ollama with an image model, by default `x/flux2-klein` | your server |
| Codex | the `codex` command, signed in | OpenAI, under your ChatGPT plan; about a minute a cover |
| OpenRouter | an API key | OpenRouter, billed to your account |

A right-click on the cover has **New Cover**, **Rate This Cover…** and **Remove Cover**. To draw covers for older meetings, select them and choose **Draw Covers**.

## A meeting's folder

```
~/Kleoth/meeting-2026-09-24-143000/
  mic.m4a · system.m4a · meeting.m4a   the sound: you, the call, both
  transcript.json · transcript.md      the transcript
  summary.json · summary.md            the summary
  speakers.json                        the speakers' names
  meta.json                            title, people, times, consent, engine, where it happened
  tasks.json                           the tasks you ticked
  status.json                          what went wrong, if something did
  actions.json                         what ran after the meeting
  context.json                         the personal context the summary's AI got
  live-help.json                       the answers of Check that
  cover.jpg · cover.json               the cover and how it was drawn
  cover-feedback.json                  your ratings of its covers
  variants/                            the transcript and summary not in use
```

Most files are there only when there is something in them. `meta.json` is written when the meeting stops. With calendar access it also holds the event's title, people with their addresses, and notes. You can copy, sync or delete the folders. The [`kleoth` command](cli.md) works on them too.

## What leaves your Mac

Recording and on-device transcription send nothing. What goes to whom otherwise is in the [README](../README.md#what-leaves-your-mac), and for notes, reminders, webhooks, agents, prompts and commands in [After a meeting](after-meeting.md).

## Consent

Many places require everybody in a call to agree to a recording. Kleoth joins no call, so nobody sees that you record. Ask first. Your confirmation is written into each meeting's `meta.json`.
