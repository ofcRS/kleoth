# Changelog

## [Unreleased]

## [0.16.3] — 2026-12-28

### Fixed

- Meetings list: the last line of a row was cut off when its summary sentence loaded after the list opened.

## [0.16.2] — 2026-12-28

### Fixed

- Meetings and screen recordings with a Bluetooth headset on macOS 27: starting stopped the app for 3 seconds and lost the first 3 seconds of the microphone.
- A meeting's two sides line up when the microphone starts late or changes during the call. Meetings recorded before stay as they are.
- When no microphone works during a recording, Kleoth keeps trying until one does.
- Dictation: a microphone that hadn't sent any sound yet could be dropped for one that wasn't ready, and lose what was said.

## [0.16.1] — 2026-12-27

### Fixed

- Dictation with a Bluetooth headset on macOS 27: the microphone opened 3 seconds late when another app was using the headset's microphone, so short dictations were dropped and longer ones lost their first 3 seconds.
- A dictation held for over a second that recorded nothing says so; it used to close without a word.
- When the microphone changes during a dictation, the old one goes on until the new one works. If more than 0.3 seconds are missing, Kleoth says that only part was recorded.

## [0.16.0] — 2026-12-26

### Added

- A page for the running call: the time, both sides' sound, answers of Check that, and the summary from last time. Click the red strip over the list.
- Dictate from the menu bar.
- The menu bar icon shows when Kleoth is working and when something failed.
- With calendar access, Kleoth reads the event at the start of each recording for the call's title and people. Nothing new is sent.

### Changed

- The menu bar shows one notice at a time, the next event and the latest three meetings.
- Version and Check for Updates are in Settings → General.
- What went wrong in a screen recording stays with it, on its page.
- Stop waits at most 3 seconds for the calendar.
- `kleoth://summarize-latest` opens the window and says why when it can't start.
- After the update macOS asks for the Keychain once: click Always Allow.

### Fixed

- The level of a microphone with several channels was read from the first one only.
- A delete or a rename of speakers that failed is said over the list.

## [0.15.0] — 2026-12-26

### Added

- ⌘K searches meetings, what was said, summaries and tasks, dictations and screen recordings. Return opens the meeting at the found words.
- ⌘F searches in the open meeting, with a count and arrows. ⌘G goes to the next.

### Changed

- The search field in the meetings list opens ⌘K. Show All puts all meetings found into the list.
- After the update macOS asks for the Keychain once: click Always Allow.

### Fixed

- A new title could be lost when a summary finished while you typed, or when you quit.
- Scrolling with an ordinary mouse wheel didn't always stop the page from following the player.
- Going to a far turn in a three-hour meeting took up to 21 seconds. It takes about one.
- A title that waited for a missing disk no longer replaces a newer one.
- Transcribe on another selection was ignored while the AI's status loaded.

### Known

- A three-hour meeting is slow to open. The window can stall for a few seconds.

## [0.14.0] — 2026-12-25

### Added

- The list shows the first sentence of the summary and who was there.
- A filter for meetings with tasks for you.
- Not transcribed, with Transcribe All On-device. It asks first and says what goes to your AI.
- Transcribe for several selected meetings. Those with a transcript are left alone.
- Repeating meetings in the sidebar. They need calendar access.

### Changed

- One window called Kleoth instead of History: a sidebar, the list and the page. ⌘1 to ⌘3 switch, ⌃⌘S hides the sidebar.
- The window is made wider once after this update, so the sidebar has room.
- Dictations are one page. A click opens a row in place.
- The kind of transcript and the size are no longer in the list. They are behind the info button.
- A meeting's page writes the length as the list does: 42 min, 1 h 04 min.
- macOS may ask once for the Keychain after this update: click Always Allow.

### Fixed

- A title typed in the list while a transcription started was lost.
- A title that could not be saved was lost. It stays in the field with the reason, and is tried again.

## [0.13.0] — 2026-12-24

### Added

- A slim bar with the meeting's title while you read. A click goes back to the title.

### Changed

- A meeting opens on a band of its cover. Scroll up for the whole picture.
- Home goes to the title, pressed again to the whole cover.
- macOS may ask once for the Keychain after this update: click Always Allow.

### Fixed

- A cover that arrives while you read no longer moves the text.
- Home after a click on a time could jump back to that time.

## [0.12.0] — 2026-12-24

### Added

- Tasks can be ticked. The ticks are kept in `tasks.json` in the meeting's folder.
- Add to Reminders on a task, also with the automation off.
- A click on a time plays from there, and the page follows.
- Write the Summary Again. It sends the transcript to your AI.
- The answers of Check that are on the meeting's page.
- Copy Tasks, Transcript and Link.
- `kleoth show` and the MCP tools say which tasks are done. Connected AI apps can see it.

### Changed

- A meeting's page: summary, tasks, overview, what each person said, transcript, and the player at the bottom.
- Model, language, size, transcript versions and the cover's look are behind the info button.
- A click on a meeting's title renames it.
- Before a new summary, the page says what goes to your AI and which automations then run.
- The Reminders automation looks in all lists, so a task you moved is not added twice.
- Move to Trash on the page no longer asks.
- macOS may ask once for the Keychain after this update: click Always Allow.

### Fixed

- A transcript could be replaced without a copy after a failed new transcription.
- A Cloud transcription no longer starts when its result could not be saved (a locked file, a folder without write access).
- After a switch to another transcript version, `kleoth show --meta` and connected AI apps could name the wrong AI for its summary.
- A summary that can't be read no longer hides the transcript.
- A failed search in Reminders could add a task twice.
- Nothing more is added to Reminders after the time limit.
- A damaged `actions.json` crashed Kleoth.

## [0.11.0] — 2026-12-23

### Added

- Settings → Permissions shows what macOS allows, and General has your name.
- The Overview in Settings also shows covers, dictation and macOS permissions.

### Changed

- Settings has eight pages, and the window can be made higher (macOS 15 and later).
- Settings pages moved: Accounts and AI Apps are now AI and Keys, and After a Meeting is now Automations.
- macOS may ask once for the Keychain after the update: click Always Allow.
- Summary model, personal context and covers are on Summaries, after-meeting actions on Automations, keys, AI apps and usage on AI and Keys, and the microphone on General.
- Settings: details of how something works are behind How this works.
- Agent, webhook, command, prompt, and names and spellings (the personal dictionary) are edited in their own small window.
- The meetings folder is chosen, not typed.
- Turning on dictation without an ElevenLabs key asks for it.
- A pasted key is saved when you leave the field.

### Removed

- Settings' buttons that opened History or the recordings folder. The menu and History have them.

### Fixed

- The agent's connection can be changed when Check that is off.
- A model typed for one AI could be saved for another.
- A server address that can't be used replaced the stored one with the default.

## [0.10.0] — 2026-12-23

### Added

- A meeting says when it waits, what it is doing and why it failed, also after a restart.
- Failed transcriptions and summaries have Try Again, with a line saying what is sent and to whom.
- A meeting recorded without your microphone keeps saying so.
- A summary from an earlier transcript is marked, and after-meeting actions wait for a new one.
- If your AI changed since the page named it, nothing is sent until you click again.

### Changed

- Remove Transcription asks first.
- Settings and welcome texts are shorter and name who gets what.
- Action items are called tasks in the app.
- Lengths of an hour or more read "1h 10m".

### Fixed

- Quitting while a summary was being written lost the new transcript.
- A new title or speaker names given while a summary was being written were undone.
- A recording that could not start by shortcut now says why in the menu and the History window.
- Settings said the OpenRouter models listed are the ones your account's rules allow. Kleoth never reads those rules.
- The welcome window said that nothing leaves your Mac. It now names the AI that gets the transcript.
- Speakers keep their colour, and one without a name is Speaker 3.
- With Reduce Motion, the pill's bars follow your voice.

## [0.9.1] — 2026-12-23

### Changed

- Windows and controls use the current macOS look on macOS 26 and 27.
- Webhooks and AI servers on https at an IP address, localhost or a .local name need TLS 1.2 or newer. Others already did.

### Fixed

- The History window can be made shorter when nothing is selected.

## [0.9.0] — 2026-12-17

### Changed

- Meeting covers have six new styles, picked at random. The four old styles are gone.
- Cover prompts can now include product, project, customer, company and brand names. Use a local image server or turn covers off to avoid it.
- Participants' names are taken out of cover prompts. The check can miss a spelling, and doesn't cover people only talked about.
- Your summary provider now gets the whole summary and the action items to write a cover prompt.
- `kleoth illustrate --style` takes the new style names.

### Added

- You can rate covers. Styles you rate higher come up more often.
- Comments on a cover go to your summary provider for the next covers, not to the image engine.

## [0.8.1] — 2026-12-09

### Fixed

- Settings and API keys were lost when macOS blocked Keychain access. If it is blocked, click Allow Access in Settings.
- Kleoth froze while the Keychain prompt was open.
- Settings now says when a change wasn't saved, with Try Again.

## [0.8.0] — 2026-12-08

### Added

- Settings → AI Apps connects Claude Code, Claude Desktop, Cursor and Codex to your meetings. They send what they read to their own models.
- Settings → Overview shows what is on and what needs setup.
- Kleoth can run your own prompt after each meeting. Off by default; sends the summary and transcript to your summary provider.
- Kleoth can send each meeting to your T3 Code agent. Off by default; sends the title, date, people, summary and transcript over SSH.
- T3 agents have full access: pick a project where the agent can only read.
- `kleoth actions run` takes `--action prompt` and `--action agent`.

### Changed

- Switches that need a value ask for it when you turn them on.
- After-meeting actions and Check that stay off until they have the settings they need.
- Use in AI apps moved from Settings → Meetings to Settings → AI Apps.

## [0.7.2] — 2026-12-07

### Fixed

- Meetings that started in silence were not finished or transcribed. Kleoth repairs them at the next launch.
- Some meetings were transcribed from one side only. If automatic transcription is off, transcribe them again.
- A meeting now says when one side's audio can't be read.

## [0.7.1] — 2026-12-07

### Fixed

- Quitting or a crash during a meeting lost its audio. Unfinished meetings are now recovered at the next launch.
- Quit in the menu asks first while a meeting records.
- Meetings cut short in 0.7.0 or earlier can't be repaired.

## [0.7.0] — 2026-12-06

### Added

- After a meeting, Kleoth can write a note, add reminders, call a webhook or run a command. All off by default.
- The webhook sends the summary to your URL. The transcript is sent only if you turn that on too.
- Summarizing an old meeting again also runs the actions you turned on since, the webhook included.
- Notes, reminders and webhooks leave out e-mail addresses.
- Reminders asks for access when you turn it on.
- Failures such as no network are retried for about 8 hours, then shown on the meeting.
- `kleoth actions status`, `run` and `test` work from the terminal, except for Reminders.
- Summaries made with `kleoth summarize` don't start actions. Use `kleoth actions run`.
- `kleoth://meeting/<folder>` opens a meeting.
- Guide: [docs/after-meeting.md](https://github.com/ofcRS/kleoth/blob/main/docs/after-meeting.md).

## [0.6.0] — 2026-12-06

### Added

- The menu lists today's next calls with a Record button. Needs calendar access.
- Summaries can use personal context: your profile, notes on people, event notes and earlier meetings. Off by default; sent to your summary provider.
- `kleoth summarize` can use personal context too; `--no-context` skips it. `kleoth context preview` shows what is sent.
- AI apps can read your meetings through `kleoth mcp`. They send what they read to their own models.
- History search finds words inside transcripts and summaries.
- `kleoth list`, `kleoth show` and `kleoth search`.

### Changed

- Meetings store the calendar event's attendees, e-mail addresses, organizer and notes on your Mac.
- Summary requests no longer include attendees' e-mail addresses, only the part before the @.
- `output_dir` in `config.json` now sets the meetings folder, unless you pick one in Settings.

## [0.5.14] — 2026-12-04

### Changed

- Check that can start the agent's thread when a recording starts. Sends it every meeting's title, invite and your context file.
- Check that can transcribe the whole meeting in the background. Sends all its audio to ElevenLabs, not only when you press.
- Turning Check that on turns both on. If it was already on, both stay off until you choose them.

## [0.5.13] — 2026-12-03

### Changed

- Pressing the Check that shortcut again asks again instead of hiding the card.

## [0.5.12] — 2026-12-03

### Changed

- The Check that agent now runs read-only lookups (databases, logs, code, other project threads) before it answers.
- Check that waits 180 seconds for an answer, up from 120.

## [0.5.11] — 2026-12-03

### Added

- Check that: press ⌥⌘A during a meeting to ask your T3 Code agent about the last few minutes. Off by default.
- It sends the audio to ElevenLabs, and the text, title, calendar details and your notes file to the agent over SSH.
- The agent is told to only look things up, but nothing enforces it.
- Set it up in Settings → Meetings → Check that.

## [0.5.10] — 2026-11-26

### Changed

- Meetings now send your personal dictionary to ElevenLabs (cloud transcription, at a surcharge) and your summary provider.
- `--no-dictionary` turns this off in the CLI.

### Fixed

- Cloud transcripts gave some of the other side's words to you. Existing transcripts are not changed.
- Placeholder text such as "..." was saved as a summary.

## [0.5.9] — 2026-11-19

### Fixed

- The pill could turn empty after a meeting, or vanish with its menu open.
- The meeting bar could come up without its timer and Stop button.

## [0.5.8] — 2026-11-18

### Fixed

- Some meetings played the other side at the wrong speed and showed the wrong length.
- Meetings already recorded are repaired in the background.

## [0.5.7] — 2026-11-18

### Fixed

- The pill could not be dragged by its buttons, and collapsed while dragged.
- The pill could be empty while a dictation or recording started.

## [0.5.6] — 2026-11-17

### Fixed

- Meetings recorded without a microphone could not be transcribed.

## [0.5.5] — 2026-11-16

### Added

- Kleoth checks for updates once a day and installs one when you click Update.
- The check reads a file from GitHub and sends nothing about you. Turn it off in Settings → General → Updates.
- Install this version by hand. Later ones update in the app.

## [0.5.4] — 2026-11-16

### Fixed

- Microphones with more than two channels were not recorded.
- Meetings without microphone audio now say so and still play.

### Changed

- New covers are wide. Choose New Cover to redraw an old one.

## [0.5.3] — 2026-09-28

### Fixed

- Opening Settings crashed Kleoth on every Mac but the one that built it (#22).

## [0.5.2] — 2026-09-27

### Fixed

- Kleoth crashed at launch on every Mac but the one that built it (#17).

## [0.5.1] — 2026-09-26

### Added

- Dictation uses the selection and the text around the cursor, and can edit the selection in place.
- That text is sent to OpenRouter or Claude Code if you use one. On by default; turn it off in Settings → Dictation.
- Password fields and password managers are never read.
- You can start and stop meetings from the pill.
- Kleoth can offer to record calls when they start. Off by default.
- Meetings keep the app and calendar event. The event's title and attendees go to your AI provider with the transcript.

### Changed

- Covers fill the width of the meeting page.

### Fixed

- On-device transcripts ran each side together into long blocks. Transcribe old meetings again to fix them.
- Telegram Desktop messages were rewritten too heavily.

## [0.5.0] — 2026-09-25

### Added

- Tap ⌘ or click the pill during a dictation to go hands-free.
- Dictations that fail to transcribe stay in History with their audio, so you can retry.
- Meetings can have cover pictures. Off by default.
- Covers send the title and part of the summary to your AI provider, and a one-sentence scene to the image engine.
- `kleoth illustrate` draws covers. `kleoth summarize` takes `--max-output-tokens`.

### Changed

- On macOS 15 and later, allow the first launch in System Settings → Privacy & Security → Open Anyway.

### Fixed

- Long dictations timed out.
- The pill now names the app that blocks dictation.
- Incomplete summaries were saved as finished. They now show as failed, with a Summarize button.
- The record hotkey did nothing before you accepted the recording notice.

## [0.4.0] — 2026-09-20

### Added

- Summaries and dictation cleanup can use Claude Code, Codex, a local server or Apple's on-device model (dictation only).
- New installs use a provider they find on the Mac. Change it in Settings → Accounts.
- `kleoth summarize --provider` picks the provider.
- Hovering the pill shows Dictate, Record and More.
- You can choose the microphone in Settings.
- Settings has a sidebar with six pages.

### Changed

- New app icon.

## [0.3.0] — 2026-09-07

### Added

- Screen recording with system audio and microphone. Files stay in `~/Kleoth/screen-recordings/`.
- Recordings are transcribed on device. History plays them beside a transcript you can edit.
- The pill shows the time, audio levels and a Stop button while recording.

### Changed

- Dictations into a terminal are cleaned up like those into an editor.

### Fixed

- Bluetooth headphones stayed in call quality after a dictation.
- Dictation crashed after the microphone changed.
- Bluetooth headset microphones did not record.
- Cleanup of long dictations timed out. Esc during cleanup now pastes the text as heard.

### Changed

- Dictations under 24 words or into chat apps are no longer cleaned up. Settings → Dictation turns it back on.

## [0.2.0] — 2026-09-03

### Added

- Dictation: hold fn+shift, speak, release, and the text is pasted. Off by default; needs the Accessibility permission.
- Dictation sends audio to ElevenLabs and the text to OpenRouter. Only the text is kept, in `~/Kleoth/dictations/`.
- You can transcribe a meeting on device or in the cloud, and keep both versions.
- Remove Transcription moves a transcript to the Trash and keeps the recording.
- Failed transcriptions and summaries show on the meeting.

### Changed

- The default summary model is now `z-ai/glm-5.3-flash`.
- Meetings are no longer transcribed automatically. Turn it back on in Settings.

### Fixed

- Playback put each side in one ear only.
- Long summaries were cut off.

### Removed

- Slack export: the webhook setting, `kleoth slack`, the Shortcuts action and `kleoth://slack-latest`.

## [0.1.0] — 2026-06-06

First public release.

### Added

- Records your microphone and the other side of a call on your Mac.
- Transcribes on device and detects the language. The model (about 600 MB) downloads on first use.
- Optional cloud transcription sends the audio to ElevenLabs. Needs your key.
- Optional summaries send the transcript to OpenRouter. Needs your key.
- Meetings are folders in `~/Kleoth` with audio, Markdown and JSON.
- History to read, rename and delete meetings.
- Optional calendar access names meetings from your events.
- `kleoth` command-line tool, Raycast extension, `kleoth://` links and a global hotkey.
- Optional Slack export through a webhook.

### Known limitations

- The app is not notarized, so you must allow the first launch by hand.
- Actions may not appear in Shortcuts or Spotlight.

[0.2.0]: ../../releases/tag/v0.2.0
[0.1.0]: ../../releases/tag/v0.1.0
