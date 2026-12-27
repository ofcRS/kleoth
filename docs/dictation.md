# Dictation

Hold **fn+shift** in any app, speak, and let go. The text is cleaned up and pasted where your cursor is.

[Back to the README](../README.md)

<p align="center">
  <img src="assets/demo-dictation.gif" alt="Holding fn+shift and speaking: a small bar shows the sound, then the cleaned-up text appears in the editor" width="640">
</p>

## Set up

1. Settings → Dictation: turn dictation on and allow **Accessibility**. Kleoth needs it to hear fn+shift in other apps and to paste.
2. Kleoth asks for an ElevenLabs key if there is none. The key needs the `speech_to_text` permission.
3. Optional: pick the AI that cleans the text up in Settings → AI and Keys.

Dictation needs the internet and an Apple keyboard (for fn). The shortcut can't be changed yet.

## How it works

1. **Speak.** The pill at the edge of the screen shows the sound. Let go to finish. Double-tap fn+shift for hands-free and tap once to stop. While you hold the keys, ⌘ or a click on the pill also makes it hands-free. Esc cancels. You can also click **Dictate** in the menu bar window or on the pill.
2. **Speech to text.** The sound goes to [ElevenLabs Scribe](https://elevenlabs.io) with your key, together with your names and spellings. A timeout or network error is retried once.
3. **Clean-up.** An AI removes fillers and false starts, orders the ideas and turns what you listed into a list. It never translates. Text in chat apps (Slack, Telegram, Discord, Teams, WhatsApp, Messages, Linear) and text under 24 words is usually pasted as heard, which is about a second faster. A setting cleans these up too.
4. **Paste.** Kleoth pastes through the clipboard and puts your old clipboard back.

The clean-up runs on a local server, Claude Code, OpenRouter or Apple's model on the Mac. With none of them the text is pasted as heard. See [The AI](ai-providers.md).

## When it fails

The sound is kept, and the pill offers **Retry**. Esc during the transcription keeps the sound too. In Kleoth's window, under **Dictations**, **Try Again in the Cloud** sends it to ElevenLabs and **Try Again On-device** uses Whisper on this Mac. Both copy the text to the clipboard. The sound is deleted once it is transcribed. Quitting Kleoth during a transcription loses it.

## Text that is already there

With **Use the text around the cursor** (Settings → Dictation, on by default), Kleoth reads the field you dictate into, so the new words fit.

- **When you press the keys** it only asks the app what kind of field it is.
- **When you let go** it reads the selection, and up to 1,500 characters before and 500 after the cursor. Before pasting it checks that the selection is still the same. If not, your words are pasted as heard.
- **A selection** of up to 4,000 characters is rewritten together with what you say. From 4,000 to 20,000 characters, your words go after it. A longer one, or one that can't be read, is replaced by your words. ⌘Z brings it back.
- **Sent** with your words to the AI that cleans them up, and only if that is OpenRouter or Claude Code.
- **Never read:** password fields, password managers (1Password, Bitwarden, Passwords, Keychain Access), other fields, window titles and Kleoth's own windows.
- **In a terminal** only a selection is read, to spell names in it correctly. It is never replaced.
- **Kept:** a selection that was rewritten is stored with the dictation, so you can get it back. The text around the cursor is not stored.

## Files

- `~/Kleoth/dictations/<yyyy-MM-dd>.json`: the text as heard and cleaned up, the app, the language and the models. **Dictations** in Kleoth's window (⌘2) shows them by day.
- `~/Kleoth/dictations/audio/`: only the sound of dictations that failed or were stopped.
- `~/.config/kleoth/dictionary.json`: your names and spellings. Edit them in Settings → Dictation or Summaries. The first 100 are used.

## What leaves your Mac

- **To ElevenLabs:** the sound of each dictation, and your names and spellings.
- **To the AI that cleans up:** the text, the app's name, the language, your names and spellings, and the text around the cursor as described above. A local server on this Mac or Apple's model keeps all of this on the Mac.
