# Unfinished meetings: a quit, a crash or a kill never loses a meeting — design

Status: built on `fix/quit-during-meeting` (2026-12-07, from `main` at 0.7.0), unreleased. Part A (quit) and
Part B (kill, crash, power cut) are both IMPLEMENTED, not deferred. Not yet run as a real quit of the app or with a
real microphone (§8).

## 1 The bug

Quitting Kleoth while a meeting recorded (0.7.0 and every version before it) lost the meeting:

- `AppDelegate.applicationShouldTerminate` waited only for a screen recording. Nothing stopped the meeting's
  `Recorder`, so its two lanes were never closed.
- An `.m4a` writes its packet index (`moov`) when it is closed. Both `mic.m4a` and `system.m4a` held every
  packet and could not be opened (`ExtAudioFileOpenURL` → `'dta?'`).
- `stop()` never ran: no `meta.json` (no title, no `context`), no `meeting.m4a`.
- The row then listed as Untranscribed, and transcribing it failed with "ChannelAudio.AudioError error 0".

A `kill`, a crash or a power cut leaves the same two unreadable lanes. Those never reach any delegate.

The owner rebuilt the one lost meeting with libfaad. libfaad is GPL: none of it, and nothing derived from it, is in
this Apache-2.0 repository. Everything below uses Apple frameworks only (AVFoundation, AudioToolbox).

## 2 Probes (synthetic buffers, no microphone)

All on this Mac (macOS 26.6.2, Apple Silicon), with throwaway executables in the session scratchpad, not in the repo.

**Kill mid-write.** A child process wrote a lane at real-time pace through `AVAudioFile` with Kleoth's AAC settings
and was killed with `SIGKILL` at 3.3 s and 7.7 s:

| Lane | `.m4a` after the kill | ADTS (`.aac`) after the kill |
| --- | --- | --- |
| 16 kHz mono | 30–39 KB, does not open (`'dta?'`), 0 s of 3.07 / 7.42 s handed | opens, 3.33 / 7.68 s |
| 44.1 kHz mono | 83–130 KB, does not open, 0 s of 3.16 / 7.62 s | opens, 3.25 / 7.71 s |
| 48 kHz stereo | 76–123 KB, does not open, 0 s of 3.25 / 7.65 s | opens, 3.26 / 7.66 s |

"Handed" = frames given to the writer before the kill. The ADTS length is a little longer than that: it still
counts the encoder's priming and the last packet's padding, which the finish trims (§3.1). Nothing handed was lost
to a kill. A power cut can also lose what the OS had not yet written to the disk; that was not probed.

**Power-cut shapes** of a killed ADTS lane (48 kHz stereo, 7.7 s): cut in the middle of a frame, 4 KB of zeros
appended, both, a garbage tail. Each opens, and the packet copy gives a readable `.m4a`. A zeros-only file
(`'sync'`) and an empty file (`'wht?'`) are refused; the finish removes an empty lane and keeps an unreadable one.

**Packet copy vs a direct write** (normal close, 16 kHz mono, 44.1 kHz mono, 48 kHz stereo): same length
(160,777 / 441,777 / 480,777 frames), same packet table (priming 2,112, remainders 951 / 527 / 439), same file size
(44,344 / 159,470 / 155,887 bytes), max sample difference 0.0. Copy time 1–2 ms for 10 s. Decoder cookie: 39 bytes.

**Quit timings** (`Recorder.finishLaneFiles` + `MeetingAudioRepair.writeCombinedFile`, 16 kHz mic + 48 kHz stereo
system):

| Meeting | Finish both lanes | Combine `meeting.m4a` |
| --- | --- | --- |
| 5 min | 0.078 s | 3.34 s |
| 10 min | — | ≈ 6.4 s (decodes 0.45 s, stereo encode 5.51 s) |
| 30 min | 0.276 s | 18.55 s |

So the 5 s quit budget always finishes the lanes and combines up to about 7 minutes of meeting. A longer combine
is left to the next launch (§3.4).

## 3 Design

### 3.1 Lanes: ADTS while recording, `.m4a` at stop

- While a meeting records, each lane is written to `mic.recording.aac` / `system.recording.aac`
  (`CaptureLaneFile.inFlightURL`). `AVAudioFile` picks ADTS from the `.aac` extension. Encoder, settings, bit-rate
  clamp, mono downmix and `TapWriter` are unchanged.
- Each lane counts the frames it wrote (`RenderCounter` on the render thread: `MicCapture.framesWritten`,
  `SystemAudioTap.framesWritten`).
- At stop (`Recorder.stop()` = `stopCapture()` + `finishLaneFiles(in:frames:)`), `CaptureLaneFile.finish` copies
  the packets into `.lane-finish-<lane>-<uuid>.m4a` beside the lane. It writes the 39-byte cookie and a packet
  table (priming 2,112, `validFrames` = the counter), then F_FULLFSYNC, a rename over `mic.m4a` / `system.m4a`,
  and removes the `.aac`.
- No re-encode. After a normal stop the folder holds exactly what it held before: `mic.m4a`, `system.m4a`,
  `meeting.m4a`, frame for frame the same samples (tests compare a finished lane with a direct write at all three
  shapes).
- A kill leaves only the `.aac`. Its finish has no counter (`validFrames` nil): the last packet is dropped (it may
  be torn) and nothing else is trimmed. A count the packets cannot hold trims nothing.
- An empty `.aac` is removed (`.empty`, like the header-only lane a dead mic used to leave). An unreadable one is
  KEPT (`.unreadable`), never deleted.
- Crash-safe at every step: before the rename the `.aac` is the lane; after it the `.m4a` is, and an `.aac` next to
  a readable `.m4a` is discarded.

### 3.2 The `.recording` marker

- `start()` creates `<meeting>/.recording` and holds an advisory `flock` on it (`UnfinishedMeetingMarker`, reusing
  `AfterMeetingLock`) until the stop has handed the meeting on. Then `finish()` unlinks it.
- A held lock = a live recording in some Kleoth process. The launch pass never touches that folder.
- A marker present but unlocked = the process died before its stop finished.
- If the marker could not be made (a read-only folder…), the recording goes on. The pass then judges by age: an
  `.aac` modified in the last 60 s (`UnfinishedMeeting.liveWriteWindow`) counts as live.
- A failed start removes it. A stop that throws keeps it (`release()`), so the next launch tries again.
- The verdict is pure and tested (`UnfinishedMeeting.assess`, KleothCore). Inputs: marker existed, lock state,
  each lane's in-flight size/mtime and whether its `.m4a` reads, `meta.json` present, `meeting.m4a` readable.
  Output: not unfinished / being recorded / a plan (finish, discard, write meta, combine).

### 3.3 Quit (Part A)

`applicationShouldTerminate` (⌘Q, the popover's Quit, logout, restart, shut down, an Apple-Event quit) asks both
captures through `TerminationJoin` (KleothCore, tested). Each gets a once-only completion. `arm()` returns whether
to wait. The reply (`NSApp.reply(toApplicationShouldTerminate: true)`) is sent once, when the last one calls in,
and never before `.terminateLater` has been returned. A meeting and a screen recording running together are both
saved. Their 5 s budgets run side by side.

`RecordingController.beginTerminationStop(completion:)`, all inside `MainActor.assumeIsolated`:

1. **Synchronous, before it returns** (a `Task` hop may never run once the app is on its way out):
   - `endActiveRecording()`: the same prefix `stop()` now uses. `isRecording` false, `context` read from the
     detector (`startedFrom` included) before anything can suspend, the capture slot freed.
   - `recorder.stopCapture()` inside `catchingObjCExceptions`: engine stopped, tap removed, both lane files
     released. Every frame is on disk and readable (ADTS).
   - `meta.json` written with the context and the placeholder title (`MeetingNaming.placeholderTitle`).
   - `notifyCapture(.finalizing)`: the pill's bar and "Check that" let go, as at a stop.
2. **Within the budget, side by side:**
   - off the main actor: `finishLaneFiles` (exact `validFrames`), then `writeCombinedFile` (temp + rename,
     never half-written);
   - on the main actor: the calendar look-up. A found event renames the meeting and fills the context's calendar
     fields, as at a normal stop.
3. The reply goes on a later main-queue turn when both finish or after `quitBudgetSeconds` (5 s,
   `ScreenRecordingDefaults.finalizeTimeout`).

Nothing is transcribed, summarized or acted on (After a meeting) on quit. The marker is NOT removed: its lock dies
with the process, and the next launch finishes whatever the budget did not cover.

The popover's Quit now asks first while a meeting records too ("A meeting is being recorded."). The message says
the meeting stops and is saved, and either "It is transcribed the next time Kleoth opens." (auto-transcribe on) or
"You can transcribe it later from the list." A quit from elsewhere (⌘Q in a window, logout) is not asked about:
it saves the same way.

### 3.4 Launch pass (Part B)

`RecordingController.recoverUnfinishedMeetings(in:)` runs first inside `repairCombinedAudioAtLaunch`'s task, so
never on a demo launch, and before the 0.5.7 combine repair (which then finds the folders whole):

- **Candidates:** meeting folders holding `.recording` or an in-flight lane (`UnfinishedMeetingRecovery.candidates`).
  A folder with neither is never opened.
- **Per folder**, one at a time on a utility task, `UnfinishedMeetingRecovery.recover`:
  1. take the marker's lock (a marker the pass had to create is removed again if it skips);
  2. assess;
  3. remove stray `.lane-finish-*` temps;
  4. finish or discard each lane;
  5. write a minimal `meta.json` if none (placeholder title from the folder's time, date, `started_at`, no
     participants, no context: the context lived only in the dead process);
  6. combine `meeting.m4a` if missing or unreadable and a lane holds audio;
  7. remove the marker.
- A `meta.json` the quit wrote is kept byte for byte.
- **Waits and skips:** waits while a meeting or a screen recording runs. Skips `activeRecordingDir` and a folder
  being processed. A capture that starts mid-combine cancels it between chunks; the folder keeps its marker and is
  finished after the capture.
- A failed combine or an unreadable lane is logged, and the marker goes. An unreadable `.aac` stays on disk and is
  tried again at every launch, never handed on twice.
- **Auto-transcribe decision.** When the pass finished a stop that never ran (`Report.finishedAStop`: the marker
  was there, or it had to write `meta.json`), auto-transcribe is on, and the folder has no `transcript.json`, it calls
  `transcribeSaved(meeting)` — the same queue as "Transcribe" in History, so the summary and After a meeting follow
  as after any recording. Once only: the marker is gone after. With auto-transcribe off the meeting lists as
  Untranscribed. This covers a quit and a crash alike.
- Logged under the `dev.kleoth` subsystem as "unfinished meetings: …" (folder names and frame counts only).

## 4 Alternatives weighed

- **Rebuild a cut `.m4a` at launch (scan `mdat` for AAC frame boundaries).** Raw AAC packets carry no length:
  finding them means a bitstream walk of the AAC syntax, which is decoder work. That is the libfaad route (GPL) or a
  parser of our own of the same depth. Rejected.
- **A sidecar index** (packet sizes appended as they are written). That needs the encoder's packets, so it means
  replacing `AVAudioFile` with an `AudioConverter` + `AudioFile` writer on the real-time path: more invasive. Also
  `AudioConverterNew` Float32 → AAC returned `-50` for every lane shape on this Mac in the probe, while
  `AVAudioFile` works.
- **CAF, or fragmented MP4, while recording.** CAF with a packet table also writes it at close. `AVAudioFile` cannot
  write fMP4, and `AVAssetWriter` would be a second capture pipeline.
- **Segments** (a new `.m4a` every N s). Loses up to N s on a kill, and complicates every reader and the combine.
- **ADTS (chosen).** Self-framing, written by the same `AVAudioFile` from an extension change. Readable to the last
  whole frame after a kill, and turned into the unchanged `.m4a` by a lossless packet copy (~0.3 s for 30 min). The
  real-time path changes only by the URL and a frame counter.

## 5 Other captures

- **Dictation clips** have the same weakness: `$TMPDIR/dictation-<uuid>.m4a`, written by `AVAudioFile`, `moov` at
  close. The loss is bounded: one in-flight dictation (seconds), whose clip `sweepStaleClips` deletes after an hour.
  A kept (pending) clip is moved into `dictations/audio/` only after its file is closed. Not reworked.
- **Screen recordings** are fragmented MP4 with 10 s fragments (`*.recording.mp4`), so a kill loses at most the last
  fragment. The launch sweep renames leftovers to `-recovered.mp4`. Confirmed in code; not reworked.

## 6 Edges

- **A second ⌘Q during the wait.** `beginTerminationStop` returns false (`isRecording` is already false). If no
  screen recording waits, AppKit may then terminate at once, mid-combine. The lanes are already closed and
  `meta.json` written. The lane finish and the combine are both temp + rename. The marker stays, so the next launch
  finishes them. Nothing is lost.
- **Budget runs out.** Same as above: the app goes, the work is finished at the next launch.
- **`stopCapture()` raises.** Caught and logged. The quit goes on, and the in-flight files are what the launch pass
  reads.
- **Another Kleoth process** (a second copy, a `-KleothDemo` copy writing elsewhere): the `flock` keeps its live
  folder out of this process's pass.
- **Sudden termination / automatic termination.** Not enabled in `Info.plist` or code, so logout and shut down go
  through `applicationShouldTerminate`.
- **A lane at a rate ADTS cannot name.** ADTS has a 13-rate table (96 kHz … 7.35 kHz), which covers every rate the
  AAC encoder accepts for the lanes (16, 44.1, 48 kHz probed).

## 7 Side finding

`AudioFormat.maxAACBitRate` on this Mac: 16 kHz mono 48 kbps, 44.1 kHz mono 256 kbps, 48 kHz mono 256 kbps,
48 kHz stereo 320 kbps. Unchanged here, noted for the bit-rate clamp.

## 8 Verified, and not

Verified:

- `swift build && swift test`: 1,223 core + 20 CLI tests. Includes `UnfinishedMeetingTests` (verdicts, plans,
  marker lock) and `TerminationJoinTests` (six cases).
- `swift build --package-path app`.
- `swift test --package-path app`: 97 capture tests. Includes `CaptureLaneFileTests` (finished lane == direct
  write at 3 shapes, a cut `.m4a` unreadable vs a cut ADTS lane finished, torn tails, empty / missing / unreadable),
  `RecorderLaneFilesTests` (in-flight names while recording, exact lengths after stop, a failed start leaves nothing)
  and `UnfinishedMeetingRecoveryTests` (kill with and without a marker, a held marker untouched, quit leftovers with
  `meta.json` kept byte for byte, cancelled / failed combine, an unreadable lane kept, a finished stop not handed on
  twice).
- The probes in §2.

Not verified (needs the running app, a real microphone or a real power cut):

- a real quit (⌘Q, the popover's dialog, logout, restart, shut down) of the app while a meeting records;
- a meeting and a screen recording quit together in the app;
- a real `kill -9` / crash of the app mid-meeting and the next launch's pass, including auto-transcribe;
- a power cut;
- a real microphone or Bluetooth headset through the ADTS lanes;
- the quit dialog's wording by eye;
- Sparkle's relaunch with a meeting recording (it is held already: `shouldPostponeRelaunch`).
