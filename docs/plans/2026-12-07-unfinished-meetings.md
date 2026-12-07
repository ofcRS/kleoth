# Unfinished meetings: a quit, a crash or a kill never loses a meeting — design

Status: built on `fix/quit-during-meeting` (2026-12-07, from `main` at 0.7.0), unreleased. Part A (quit) and
Part B (kill, crash, power cut) are both IMPLEMENTED, not deferred. Review round the same day (§9): host-owned
markers, damaged lanes, stops in flight at quit, the hand-off record. Not yet run as a real quit of the app or with
a real microphone (§8).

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
- The packets are found by our own frame scan (`ADTSFrames`, §9.2), not by `AudioFileReadPacketData`: damage in
  the middle is skipped and every readable frame after it kept. Any skipped byte = `.finishedWithLoss`, and the
  `.aac` is kept as `<lane>.recording.damaged.aac` (hard link, else a copy) before the rename.
- An empty `.aac` is removed (`.empty`, like the header-only lane a dead mic used to leave). An unreadable one is
  KEPT (`.unreadable`), never deleted.
- Crash-safe at every step: before the rename the `.aac` is the lane; after it the `.m4a` is, and an `.aac` next to
  a readable `.m4a` is discarded.

### 3.2 The `.recording` marker

- `start()` creates `<meeting>/.recording` (`O_CREAT | O_EXCL`) naming this Mac (§9.1) and holds an advisory
  `flock` on it (`UnfinishedMeetingMarker`) until the stop has handed the meeting on. Then `finish()` unlinks it
  (only while the name still points at that file).
- A held lock = a live recording in some Kleoth process on this Mac. The launch pass never touches that folder.
- A marker naming this Mac, present but unlocked = the process died before its stop finished.
- A marker naming another Mac is never touched (§9.1).
- If the marker could not be made or locked (a read-only folder, a volume without `flock`), no file is left and the
  recording goes on. The pass then judges by age: an `.aac` (or a marker it cannot trust) modified in the last
  60 s (`UnfinishedMeeting.liveWriteWindow`) counts as live.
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
  1. take the marker's lock, THEN read the folder (§9.5; a marker the pass had to create is removed again if it
     skips);
  2. assess (another Mac's marker: stop here, §9.1);
  3. remove stray `.lane-finish-*` temps;
  4. finish or discard each lane;
  5. write a minimal `meta.json` if none (placeholder title from the folder's time, date, `started_at`, no
     participants, no context: the context lived only in the dead process);
  6. combine `meeting.m4a` if missing or unreadable, or whenever a lane was finished here (the stop's file lacks
     it), and a lane holds audio;
  7. remove the marker (without its lock too, on a volume without `flock`, once the lanes are quiet).
- A folder holding nothing but the marker and zero-byte lanes (a recording stopped before a frame) is removed,
  checked name by name; anything else in it and it is left, with no `meta.json`.
- A `meta.json` the quit wrote is kept byte for byte.
- **Waits and skips:** waits while a meeting or a screen recording runs. Skips `activeRecordingDir` and a folder
  being processed. A capture that starts mid-combine cancels it between chunks; the folder keeps its marker and is
  finished after the capture.
- A failed combine or an unreadable lane is logged, and the marker goes. An unreadable `.aac` stays on disk and is
  tried again at every launch, never handed on twice.
- **Auto-transcribe decision** (`UnfinishedMeeting.handOff`, §9.3–9.4). When the pass did what a stop never got to
  (the marker was there under its lock, it wrote `meta.json`, or it finished a lane), auto-transcribe is on, and the
  folder has audio: no `transcript.json` → `transcribeSaved(meeting)`, the same queue as "Transcribe" in History, so
  the summary and After a meeting follow as after any recording; a transcript made before a lane was finished here
  → `transcribeOnDevice(meeting)` (a cloud transcript archived first). At most once per meeting, recorded in
  UserDefaults `dev.kleoth.unfinishedMeetingHandOff` BEFORE the hand-off. With auto-transcribe off the meeting lists
  as Untranscribed. This covers a quit and a crash alike.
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
- **`stopCapture()` raises.** Caught and logged. The quit goes on WITHOUT finishing the lanes (an audio thread may
  still be writing them); the in-flight files are what the launch pass reads.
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

- `swift build && swift test`: 1,235 core + 20 CLI tests. Includes `UnfinishedMeetingTests` (verdicts, plans,
  marker lock, host id, hand-off, damaged names, the `.m4a` index check) and `TerminationJoinTests` (six cases).
- `swift build --package-path app`.
- `swift test --package-path app`: 108 capture tests. Includes `CaptureLaneFileTests` (finished lane == direct
  write at 3 shapes, a cut `.m4a` unreadable vs a cut ADTS lane finished, torn tails, damage in the middle at 3
  shapes, a false sync inside damage, empty / missing / unreadable), `RecorderLaneFilesTests` (in-flight names while
  recording, exact lengths after stop, a failed finish tried once more, a failed start leaves nothing) and
  `UnfinishedMeetingRecoveryTests` (kill with and without a marker, a held marker untouched, another Mac's marker
  untouched, quit leftovers with `meta.json` kept byte for byte, cancelled / failed combine, an unreadable lane
  kept, a stop finishing during the look, a lane finished after the stop's combine, empty leftovers, a volume
  without locks).
- Red first for the review round (§9): every fix undone at once in KleothCore (7 mutations) and in KleothCapture
  (6, in two batches) → each fix's tests red; restored → green.
- The probes in §2.

Not verified (needs the running app, a real microphone or a real power cut):

- a real quit (⌘Q, the popover's dialog, logout, restart, shut down) of the app while a meeting records;
- a meeting and a screen recording quit together in the app;
- a real `kill -9` / crash of the app mid-meeting and the next launch's pass, including auto-transcribe;
- a power cut;
- a real microphone or Bluetooth headset through the ADTS lanes;
- the quit dialog's wording by eye;
- Sparkle's relaunch with a meeting recording (it is held already: `shouldPostponeRelaunch`);
- the `RecordingController` parts of §9 (a quit during a stop in flight, a capture stop that raised at quit, the
  stop's "finished the next time Kleoth opens" message, Transcribe on a leftover, the 0.7.0 message, the hand-off
  record): KleothApp has no test target; build + code read only;
- a meetings folder synced between two Macs;
- the explicit lane close on macOS 15+ against a real device, and the release-time close on macOS 14.

## 9 Review round (2026-12-07)

### 9.1 Another Mac's meeting (synced folders)

`flock` is per Mac: on a folder synced between Macs (iCloud Drive, Dropbox), a free lock says nothing about a
recording on the other Mac. The marker now names the Mac that made it.

- Content: `{"host":"<16 hex>","version":1}`. The id = the first 16 hex characters of SHA-256 of
  `"dev.kleoth.recording-host:" + <hardware UUID, upper case>` (`gethostuuid`; `UnfinishedMeeting.hostID`). Stable
  per Mac, never the host name or the UUID in clear.
- Another Mac's marker: `.otherMac`, the folder is never touched, however old. History's Transcribe on it says it is
  being recorded on another Mac, or was left unfinished there.
- This Mac's marker and the lock taken: proven dead, recovered at once.
- A marker naming no Mac it can read (empty, garbage, an old format) or one it cannot lock (§9.4): only quiet lanes
  AND a quiet marker (both older than 60 s) are recovered.
- Limit: a synced folder can arrive lanes first, marker later. If the lanes are older than 60 s when they arrive
  with no marker, this Mac may finish a meeting the other Mac still records. Their `.aac` keeps growing there, the
  sync brings it back, and the other Mac finishes its own lanes at its stop; the damage is a wrong early
  `meta.json`/`meeting.m4a` here. Not handled further.

### 9.2 Damage in the middle of a lane

Before: the copy stopped at the first unreadable frame and deleted the `.aac` (60 s with 4 KB of zeros in the
middle kept 31.4 s).

- `ADTSFrames.scan` (KleothCapture): a frame is taken only when its header checks (sync, layer 0, AAC profile,
  rate index < 13, channels 1–7, one raw block, length > header) AND the next header of the same stream sits where
  its length says (or the file ends exactly there, or a torn header starts there). Else it moves one byte on.
- A frame running past the end outside a skip is the cut (a kill): not damage. During a skip, a header near the end
  proves nothing.
- The format and decoder cookie come from Apple's ADTS parser (`AudioFileStream`) fed the first run of whole frames
  the scan found, never the file's first bytes. (0.7.1. Wrong for a lane that opens with silence: replaced by the
  header's own fields, §10.)
- Any skipped byte: `.finishedWithLoss(packets:frames:skippedBytes:keptAs:)`, logged; the source kept as
  `mic.recording.damaged.aac` (`-2`, `-3`… if taken). That name is no candidate, so the pass never loops on it. The
  frame count is never applied after damage.
- Tests: 60 s with 4 KB of zeros at 3 shapes keeps > 57 s and the source byte for byte; a fake header of the
  stream's own format whose length lands on junk is skipped and every real frame kept.

### 9.3 A lane the stop could not finish

- `Recorder.finishLaneFiles` tries a failed finish once more (an injectable finish in the test).
- Still failed: the meeting's message is "Part of this meeting's audio could not be finished. It is kept and will be
  finished the next time Kleoth opens.", never "Your microphone was not recorded…" (that one now only when the
  microphone lane is finished and holds nothing, or its writes failed). The stop keeps its marker (released, not
  removed) and queues nothing.
- The pass finishes the lane, rebuilds `meeting.m4a` (always, once a lane is finished here), and hands it on once
  (`.transcribe`, or `.transcribeAgain` on device when a transcript was made without it).

### 9.4 No `flock`

- `begin` makes the file with `O_EXCL`, then locks. A lock that fails closes and unlinks it: no marker left behind.
  The recording goes on and the pass judges by the lanes' age.
- The pass on such a volume (lock `.unavailable`) recovers only quiet folders and removes the marker without its lock
  (only while its name still points at the file it opened).
- The hand-off is recorded per folder in `dev.kleoth.unfinishedMeetingHandOff` (standardized paths, pruned of folders
  that are gone) BEFORE `transcribeSaved`/`transcribeOnDevice` is called. A Transcribe by hand on a leftover records
  it too.

### 9.5 Deciding under the lock

`UnfinishedMeetingMarker.look`: open the marker, lock it, then `fstat` the open file against `lstat` of the name
(device + inode). A mismatch or a missing name = a stop removed it in between: look again (up to 4 times). The
folder (lanes, `meta.json`, other files) is read only after that. A stop that finished between the listing and the
lock is a finished meeting (`.notUnfinished`), never "marker found". With no marker the pass makes its own (naming
no Mac) so a second pass, or a recording that starts, finds the folder held; it is removed again if the pass skips.

### 9.6 Capture stop raised during quit

`beginTerminationStop` catches the raise and does NOT finish the lanes: an audio thread may still write them. The
calendar look-up still runs; the marker's lock goes with the process; the launch pass finishes them.

### 9.7 Quit while `stop()` is finishing

`stop()` registers itself in `stopsInFlight` (folder, start time, the context it read) from its first line to its
end. `beginTerminationStop` now also runs when only stops are in flight: it writes each one's `meta.json` at once
with that context (the stop's own, with the calendar event, replaces it if it gets that far), and replies when its
own meeting is done AND every stop has ended, or after the same 5 s budget. A stop that ends during a quit keeps its
marker and queues nothing, so the next launch finishes and hands it on. The quit dialog: "A meeting is being saved."
— "Quit waits a few seconds for it to be saved. Anything left is finished the next time Kleoth opens." plus the
auto-transcribe sentence; the transcription sentence only for work beyond the save
(`isProcessingBeyondSaving`).

### 9.8 Leftovers

- (a) Marker and zero-byte lanes only: the folder is removed (each name checked again before any unlink). Anything
  else in it: left alone, no `meta.json`, no row.
- (b) Transcribe, Fully transcribe or Transcribe on device on a leftover the pass has not reached: the lanes are
  finished first (`finishLeftoverBeforeTranscribing`, the row spinning; it waits while the pass is at that folder,
  and the pass skips a folder a Transcribe is finishing). Never "No audio found".
- (c) Folders left by 0.7.0 and earlier (a headerless `.m4a`, no `.aac`) are NOT recoverable in the app: the packets
  have no index and no length (§4). `MPEG4Index` (KleothCore) tells a cut `.m4a` (`ftyp`, no `moov`) from a whole
  one by walking its top-level boxes, and Transcribe on such a meeting says "The recording was interrupted before
  0.7.1 and its audio file is incomplete." instead of "ChannelAudio.AudioError error 0".

### 9.9 Flush

- `MicCapture.stop()` and `SystemAudioTap.teardown()` close their `AVAudioFile` explicitly once the audio thread is
  quiesced (`close()`, macOS 15+; the tap first drains its IO queue). On macOS 14 the close stays at the release of
  the last reference, which `stopCapture` also does before returning.
- `Recorder.stopCapture()` then F_FULLFSYNCs both in-flight files (`MeetingAudioRepair.flushToDisk`) before anything
  finishes them.
- No periodic `fsync` while recording. The microphone lane is written on the render thread itself (`TapWriter`) and
  the system lane on the tap's IO queue. A plain `fsync` from another thread may hold the file's lock that their
  `write` needs while it flushes (not measured on APFS), and a stalled render thread is a glitch in the recording.
  That could not be ruled out without a real-device measurement, so it was left out. macOS writes dirty pages back
  on its own (commonly cited as about 30 s; not measured here), so a power cut may lose up to that much of the end,
  unproven either way (§8).

## 10 Hotfix: a lane that opens with silence (2026-12-07, `fix/lane-finish-silent-start`)

### 10.1 The bug

0.7.1 left two real meetings on the second Mac (macOS 27.2.1) as `.recording.aac`, at the stop AND at every launch
pass; History said "No audio found for "<title>" to transcribe."

- The finish asked Apple's ADTS parser (`AudioFileStreamGetProperty(kAudioFileStreamProperty_DataFormat)`) for the
  format, fed only the first ≤ 8 frames (§9.2). It answers `'more'` (1836020325) until it has read about 1 KB.
- AAC of digital silence is 11-byte frames (mono) and 13-byte frames (stereo): 8 frames are 88–104 bytes. Every
  real system lane opens with silence (nobody speaks in the first second), and a muted microphone does too.
- Reproduced here on macOS 26.6.2 before the fix, on copies of the three failing lanes: all three
  `unreadable("data format failed (1836020325)")`; the scan itself was fine (0 skipped, 0 torn). NOT specific to
  macOS 27.
- Parser growth on those copies: 100 bytes → `'more'`; 1,000 bytes and more → the format and a 39-byte cookie.
- Why the tests missed it: every synthetic lane was a tone from sample 0. After the one 11-byte priming frame each
  frame was 100–200+ bytes, so 8 frames always passed the parser's ~1 KB. No test wrote silence.

### 10.2 The fix: the format from the header

`CaptureLaneFile.streamDescription(of:)` builds both from the first frame's ADTS header (no parser, no bytes needed
past the header):

- ASBD: `kAudioFormatMPEG4AAC`, flags 0, the rate from the sampling index (the 13-entry table), channels from the
  channel configuration (7 → 8), 1,024 frames a packet, bytes and bits 0. Anything but AAC-LC (profile 1), an index
  ≥ 13 or a configuration outside 1–7 → `notAAC`.
- Cookie: the 39-byte esds the parser gives: `03 80 80 80 22 | 00 00 | 00 | 04 80 80 80 14 | 40 | 14 | 00 18 00 |
  00 00 00 00 | 00 00 00 00 | 05 80 80 80 02 | <AudioSpecificConfig, 2 bytes> | 06 80 80 80 01 | 02`, the ASC
  being `object type 2 (5 bits) | sampling index (4) | channel configuration (4) | 000`: 16 kHz mono `14 08`, 44.1 kHz
  mono `12 08`, 48 kHz stereo `11 90`. Max and average bit rate stay 0, as the parser leaves them (an `.m4a` written
  straight by `AVAudioFile` fills them in; decoders ignore them).
- Test (`theFormatAndCookieFromTheHeaderAreThoseApplesParserGives`): every ASBD field and the 39 cookie bytes equal
  the parser's fed the WHOLE file, at the three lane shapes, for a tone and for silence.
- One to three frames: the finish dropped the last frame of a cut lane, and a lane holding nothing past the priming
  (2,112 frames, two packets) threw `noPackets`. Now the last frame is dropped only when the frames left outlast the
  priming; priming is clamped to what the packets hold (`min(2112, packets × 1024)`), so one or two packets finish as
  a valid `.m4a` with no audible frame, and three keep 960 frames.
- Red first (on the 0.7.1 code, 9 failures: 8 × `'more'`, 1 × `noPackets`), green after, in `CaptureLaneFileTests`:
  `aLaneThatOpensWithSilenceIsFinishedLikeADirectWrite` (5 s of zeros then a tone, the three shapes: the first 32
  frames ≤ 16 bytes, samples equal a direct write), `aLaneOfNothingButSilenceIsFinished` (30 s of zeros, cut while
  open), `aLaneOfOnlyAFewFramesIsFinished` (1, 2, 3 frames).
- A writer probe (not kept) showed the in-flight file keeps pace with the audio written in silence as in sound
  (5/30/60/120 s at the three shapes): silence holds nothing back.

### 10.3 Real lanes (copies in a scratch folder, read only; content never opened)

| Lane | Frames | Finished | Seconds | Expected |
|---|---|---|---|---|
| a, mic (44.1 kHz mono) | 156,596 | 156,595 packets, 160,351,168 frames | 3636.081 | 3636.15 |
| a, system (48 kHz stereo) | 170,451 | 170,450 packets, 174,538,688 frames | 3636.223 | 3636.29 |
| b, system (48 kHz stereo) | 148,766 | 148,765 packets, 152,333,248 frames | 3173.609 | 3173.67 |

The 65–70 ms each is the encoder's priming (2,112 frames) plus the last frame a cut lane's finish drops (1,024): the
expected figures count every frame. Each finish took 0.17–0.26 s, and the first and the last second of each finished file decoded (sample counts
only). On a
copy of folder a holding both these lanes AND `.m4a` files made from them elsewhere, the pass kept the `.m4a` files
and dropped the in-flight copies (§10.5).

### 10.4 Wording, and no transcript of one side

What 0.7.1 showed for this state:

- At the stop: "Part of this meeting's audio could not be finished. It is kept and will be finished the next time
  Kleoth opens." (§9.3), and nothing was queued: right.
- Both lanes unfinished: the launch pass found no audio to hand on; Transcribe then said "No audio found for
  "<title>" to transcribe." (the leftover's finish failed again, and no `.m4a` was there).
- One lane unfinished: the pass found the marker and handed the meeting on (auto-transcribe), and a Transcribe click
  did the same: a transcript of the microphone alone, nothing saying the other side was missing.

Now:

- The pass never hands a meeting on while a lane is left unfinished (`UnfinishedMeeting.handOff`,
  `lanesLeftUnfinished`), and puts "This meeting's audio could not be finished yet. It is kept in the meeting folder,
  and Kleoth tries again the next time it opens." on the meeting. Held, not marked: a transcript from one side would
  be made twice, and the other side's words would be labelled as nobody's.
- Transcribe (all three) refuses with the same message whenever an in-flight lane with bytes is in the folder
  (`RecordingController.hasUnfinishedLane`), before the 0.7.0 check and "No audio found"; a leftover it finishes
  itself and cannot finish says it too.
- Only a failure a later try may not have holds the meeting (`CaptureLaneFile.Outcome.unreadable`: a Core Audio
  write status, a read or rename error, no space, a folder it cannot write in, the shorter `.m4a` not kept aside).
  What the file's own bytes decide (`LaneFileError.isPermanent`: `noPackets` = no whole frame, `notAAC` = not
  AAC-LC) is `.unusable(reason, keptAs:)`: the in-flight file is RENAMED to `mic.recording.damaged.aac` (`-2`…; kept,
  never deleted; not a candidate, and no Transcribe waits for it), `lanesLeftUnfinished` does not count it, the
  meeting is combined from and handed on with the other lane, and it says which side is missing: "The other side's
  audio could not be read; it is kept in the meeting folder as system.recording.damaged.aac." (the microphone and
  both-sides wordings likewise). That note (`laneNotes`) survives the transcription's fresh start (which clears
  `meetingErrors`) and is read again from the folder at each list load (`UnfinishedMeetingRecovery.unusableLanes`:
  the damaged name there and no `<lane>.m4a`; one `stat` a lane when none); a dismiss hides it for the launch. If
  the rename fails, it stays `.unreadable`. The stop never retries an `.unusable` lane and does not count it as
  finished later. Tests: `anEmptyLaneIsRemovedAndOneWithNoFrameKeptUnderTheDamagedName`,
  `aLaneThatIsNotAACLCIsKeptUnderTheDamagedName`, `aFinishThatCannotWriteKeepsTheLaneForAnotherTry` (a read-only
  folder), `aLaneThatCanNeverBeReadIsKeptAsideAndTheMeetingGoesOn`; red on the first hotfix commit.
- The retry: a lane whose finish failed in a way that may pass keeps its in-flight file, so the folder stays a
  candidate and the next launch tries again (`aLaneLeftUnfinishedHoldsTheMeetingBack`: an injected transient
  failure holds, the next look finishes and hands on); the folders 0.7.1 left (marker removed, one lane finished, a
  one-side transcript) finish at the next launch (`aFolderThe071PassLeftIsFinishedAndTranscribedAgain`).
- The hand-off record: 0.7.1 recorded its one-side hand-off under the folder's path. A second hand-off once a lane is
  finished here has its own entry (`<path>#again`, `UnfinishedMeeting.handOffRecord`; `handOffRecordPath` strips only
  a trailing `#again`, a folder's own `#` kept), still once. It is `.transcribeAgain` both when that first hand-off
  made a transcript without the lane (transcribed again on device) and when it made none (a failure, a quit: queued
  as `.transcribe` is). Nothing finished here = never a second (a hand-off that crashes never loops). With
  auto-transcribe off, a meeting with a transcript says "Part of this meeting's audio was finished after its
  transcript was made. Transcribe it again to include it." The record is read by the pass only: a Transcribe by
  hand is never blocked by it, and records both entries.

### 10.5 Both `mic.m4a` and `mic.recording.aac`

Before, a readable `.m4a` always won and the in-flight file was deleted. That is right for a finish cut between its
rename and its removal of the in-flight file (same frames), wrong for an `.m4a` made from part of the lane.

- When both are there, the pass compares SECONDS, never frames (an `.m4a` made elsewhere may be at another rate): the
  `.m4a`'s length at its own rate, and the in-flight file's whole frames less the priming at its header's rate
  (`ADTSFrames`, `CaptureLaneFile.audioSeconds(inFlight:)`; nil when it holds no frame).
- `.m4a` ≥ in-flight − 0.15 s (`Lane.holdsWholeLaneTolerance`: the dropped last frame and its padding, two packets
  = 0.128 s at 16 kHz): the `.m4a` stays, the in-flight file goes.
- Either could not be measured: neither is deleted. The `.m4a` stays the lane, the in-flight file is renamed to
  `mic.recording.kept.aac` (`-2`…; not a candidate; `Plan.keepInFlightAside`, `Report.keptAside`). A rename that
  fails leaves it as it is for the next launch.
- A shorter readable `.m4a`: it is kept aside first as `mic.before-recovery.m4a` (`-2`, `-3`… if taken; a hard link,
  else a copy), then the in-flight lane is finished over the name. If the finish fails, the aside name goes again
  and the `.m4a` is untouched; if it cannot be kept aside, nothing is written over and the next launch tries again.
- An unreadable `.m4a`: finished over, nothing to keep.
- Tests: `aFinishedFileBesideTheInFlightLaneIsKeptWhenItHoldsAllOfIt` (the plan's rule),
  `aShorterFinishedFileIsKeptAsideNotWrittenOver`, `aFinishedFileThatHoldsTheWholeLaneIsKept`,
  `aShorterFinishedFileAtAnotherRateIsKeptAside` (3 s at 48 kHz = more frames than 6 s at 16 kHz),
  `anInFlightFileThatCannotBeMeasuredIsKeptAsideBesideTheFinishedOne`; the last two red on the first hotfix commit.

### 10.6 Verified, and not

- Verified: the red-first lane tests above; the parser equivalence test; the three real lanes (§10.3) on macOS 26;
  core (1,239), CLI (20) and capture (120) tests; both builds. Mutations (the hold, the separate record, the
  length rule) turn their tests red. Review round (same day): the transient/permanent split, seconds, the kept
  in-flight file, the record's `#`, the second hand-off: each red first (core 4 issues; capture 5 tests, 12 issues).
- Not: the app on the second Mac (macOS 27.2.1) finishing the two left meetings at its next launch; a listening
  check (the lanes were never played or transcribed here); the meeting messages by eye; the `RecordingController`
  parts by build and code read only (no app test target).
