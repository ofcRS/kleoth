# Screen recording (beta)

Kleoth records a display or a part of it, with the sound of the Mac and your microphone, as an MP4 on your Mac. It then transcribes the recording on the Mac.

There is no trimming, sharing or export yet.

[Back to the README](../README.md)

<p align="center">
  <img src="assets/demo-screen.gif" alt="Starting a screen recording from the pill, the timer and sound levels while it records, then Stop" width="640">
</p>

## How it works

1. **Start.** Click **Record Screen** in the menu bar window, or **Screen** on the pill at the edge of the screen (it is there while dictation is on). The first time, macOS asks for the **Screen Recording** permission.
2. **Pick.** Drag a region, or press Return for the whole display. Esc cancels. Kleoth's own windows are never in the picture.
3. **Record.** The pill shows the time, both sound levels and **Stop**. You can dictate meanwhile.
4. **Stop.** The file is an H.264 MP4, at most 1920 pixels on the long side and 30 frames a second, about 22 MB a minute. Quitting Kleoth asks first and saves the file. After a crash the recording is recovered at the next launch, without its last ten seconds or so.
5. **Read.** Under **Screen recordings** in Kleoth's window (⌘3), the transcript stands beside the video and follows it. A click on a word goes there. A double-click on a word or the title corrects it.

## Files

```
~/Kleoth/screen-recordings/
  screen-2026-09-24-143000.mp4    the video, never changed after it is written
  screen-2026-09-24-143000.json   the title and the transcript with the time of each word
```

## What leaves your Mac

Nothing, unless you choose **Transcribe in cloud** for a recording. Its sound then goes to ElevenLabs with your key.

## Limits

- No webcam picture, no drawing on the screen, no live captions.
- The MP4 is written in fragments, so that a crash can't destroy it. Not every player has been checked with that. If a file doesn't open somewhere, please [open an issue](https://github.com/ofcRS/kleoth/issues).
