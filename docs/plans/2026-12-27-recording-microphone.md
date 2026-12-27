# The microphone of meetings and screen recordings (2026-12-27)

Why: with a Bluetooth headset that another app already holds, `AVAudioEngine` waits 3 s in every start on macOS 27
(dictation design §10 item 17). Meetings and screen recordings open their microphone the same way: the main thread
stands still, the first seconds of the user's voice are lost, and because a lane began with its first buffer, a late
microphone sits early against the other side for the whole meeting.

## 1. One microphone for long recordings: `MicrophoneFeed`

`MicCapture` (meetings) and `MicrophoneSource` (screen recordings) share it. It opens `InputUnit`, not an engine, and
hands out blocks with their **moment**: host time in seconds of the first frame, less the device's latency.

- All control work (open, change, stop) runs on a queue of its own. `start` and `stop` wait for it; a change in the
  middle never touches the main thread.
- The picked microphone, else the system input, as before.
- A change of device or format: the new microphone runs before the old one ends, and takes over at its first sound. If
  it has only zeros after 3 s it takes over all the same (the user picked it, and it may be muted). If it has no buffer
  at all, the old one stays, and after four tries nothing more is opened until a device changes. An old one that is dead is not waited for.
- No microphone left: tried again after 0.5, 1, 2, 4, then every 5 s, until the recording ends (before: never again).
- After a restart of Core Audio the pick is looked up by its UID.
- Dictation keeps its own session: it has to end and judge a clip, a recording only has to go on.

## 2. Lanes that start together: `LaneRecording`

The offset goes **into the lane**, as silence, not into a side file and not into the combine.

- `Recorder.start` takes one anchor (host time) and hands it to both lanes. Frame 0 of each file is that moment.
- Before the first buffer, and before one that comes more than 50 ms after the end of the last one (a change of
  device, a stall), the lane is filled with silence up to the buffer's moment. Nothing recorded is ever cut to fit.
- The system lane does the same with the time its IO proc is given.
- A time that can't be right (before the anchor, in the future) counts as "arrived now", so a bad time stamp can
  never write hours of silence.
- The system lane is written on a queue of its own (`LaneWriter`): filling 10 minutes takes 1.6 s, and Core Audio drops
  what comes while its callback runs. The microphone has its 20 s ring for that.
- A lane that is closed logs one line: `/usr/bin/log show --predicate 'category == "MeetingLanes"'`.
- While no microphone works, the lane is filled a few seconds at a time, so the wait doesn't pile up.

What follows without any code: the in-flight ADTS file is lined up at every moment, so a lane cut by a quit, a crash or
a kill is too, and `UnfinishedMeetingRecovery` finishes it as always; `combine`, the Scribe mix and `ChannelAttribution`
get lanes on one time line (its leak model looks for a lag of ±10 s, now only the way through the air). Old meetings:
nothing reads a new field and the combine is the same, so they stay as they are. Their offset was never recorded.

A headset's opening zeros are real time: they are written, as silence.

Attribution: zeros that stand for missing time don't move the microphone's floor any more. A noise gate's zeros still do
(`LaneLevels.missingHops`): what it leaves is the voice, and measured against that the user's quieter words were lost.
With no microphone for over half the meeting, zeros count as before.

Check that: `LaneTail` is moved up to the same moments (`LaneClock` is host time already), instead of to the clock at
the time the tap was made.

## 3. Screen recordings

`MicrophoneSource` keeps its converter and writes into the ring at the block's moment, as before. `micLost` comes after
3 s without a microphone; `micStarted` takes it back.

## 4. Left out

- Clock drift between the two devices, and holes under 50 ms that add up, stay as they were until the next hole. Neither is
  measured: "behind" in the log's lane lines will show it.
- Damage in the middle of an ADTS file still moves what follows it earlier (`finishedWithLoss`).
- Opening the microphone at the start still runs while the caller waits (about 0.1 s), so a start that fails says so.
