import AVFoundation
import Foundation
import KleothCapture
import KleothCore

/// Where the player is. An object of its own, so five changes a second redraw
/// only the view that shows the time.
@MainActor
final class PlayerClock: ObservableObject {
    @Published fileprivate(set) var seconds: Double = 0
}

/// The turn that is heard, watched only by the transcript's blocks: a page that watched it
/// would lay itself out again at every turn (300 instead of 60 ms for an hour).
@MainActor
final class PlayingTurn: ObservableObject {
    /// Changes only when another turn begins. Kept while paused; nil at the
    /// start and before the first turn.
    @Published fileprivate(set) var index: Int?
}

/// Plays a meeting's sound; belongs to the page.
///
/// Uses `AVAudioEngine` + `AVAudioPlayerNode` instead of `AVAudioPlayer` so the
/// hard-panned 2-channel `meeting.m4a` (ch0 = mic exclusively left, ch1 = system
/// exclusively right, per `Recorder.combine`) is downmixed to mono **live at
/// playback** — both voices in both ears. The file itself is never re-encoded or
/// re-panned: its discrete L/R layout is load-bearing for `localtranscribe`'s
/// Scribe multichannel recovery.
///
/// Graph: playerNode —(file.processingFormat)→ monoMixer —(1-ch format at the
/// file's sample rate)→ mainMixer → output. The mono hop sums L+R, then the
/// output stage upmixes that mono signal to both speakers. The player→mixer hop
/// MUST stay in the file's own format; forcing mono there is silence or a crash.
/// Legacy mono files (mic.m4a fallback) pass through unchanged — the downmix is
/// the identity for a 1-channel source.
@MainActor
final class MeetingPlayer: ObservableObject {
    let clock = PlayerClock()
    let playing = PlayingTurn()

    @Published private(set) var isPlaying = false {
        didSet { if isPlaying != oldValue { runTimer() } }
    }
    @Published private(set) var isLoaded = false
    @Published private(set) var duration: Double = 0

    /// The shown transcript's turns, for `playing`.
    var timeline: TranscriptTimeline? {
        didSet { if timeline != oldValue { updateTurn() } }
    }
    /// True while the slider is dragged, so the timer doesn't fight the drag.
    var isScrubbing = false

    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    /// Intermediate mixer whose mono output connection performs the downmix.
    private var monoMixer: AVAudioMixerNode?
    private var file: AVAudioFile?
    private var loadedURL: URL?
    /// Which file on disk `file` is: a rebuilt `meeting.m4a` renamed over the
    /// old one is a new inode at the same URL.
    private var loadedIdentity: FileIdentity?
    /// Observer for `.AVAudioEngineConfigurationChange` (output-device switches
    /// stop the engine mid-render); removed on teardown.
    private var configObserver: NSObjectProtocol?
    /// Start position (seconds) of the currently scheduled segment. The player
    /// node's `playerTime` restarts at 0 on every `stop()`/reschedule, so the
    /// clock is `seekOffset + playerTime`.
    private var seekOffset: Double = 0
    private var timer: Timer?

    /// Nil unloads. The same file again does nothing, one that can't be played
    /// leaves the player not loaded.
    func load(_ url: URL?) {
        guard let url else { return stop() }
        let identity = FileIdentity(url)
        guard loadedURL != url || loadedIdentity != identity else { return }
        stop()
        loadedURL = url
        loadedIdentity = identity

        guard let file = try? AVAudioFile(forReading: url) else { return }
        let format = file.processingFormat
        guard format.sampleRate > 0, file.length > 0 else { return }
        let engine = AVAudioEngine(), node = AVAudioPlayerNode(), mixer = AVAudioMixerNode()
        engine.attach(node)
        engine.attach(mixer)
        guard Self.connect(node, mixer, in: engine, format: format) else { return }
        // The demo films play without a sound.
        if DemoMode.isOn { engine.mainMixerNode.outputVolume = 0 }

        self.engine = engine
        self.node = node
        monoMixer = mixer
        self.file = file
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleConfigurationChange() }
        }
        duration = Double(file.length) / format.sampleRate
        isLoaded = true
        scheduleSegment(from: 0)
    }

    /// Reloads the loaded URL when the file behind it was replaced, keeping the
    /// position (seconds mean the same in the rebuilt file) and playing on if
    /// it was. A stat when nothing changed: no reload, no gap.
    func reloadIfReplaced() {
        guard let url = loadedURL, FileIdentity(url) != loadedIdentity else { return }
        let position = clock.seconds
        let wasPlaying = isPlaying
        load(url)
        guard isLoaded else { return }
        if position > 0 { seek(to: position) }
        if wasPlaying { start() }
    }

    func toggle() {
        guard isPlaying else { return start() }
        node?.pause()
        isPlaying = false
    }

    /// Nothing past the end: a turn's time can lie behind a sound that was cut.
    func play(from seconds: Double) {
        guard isLoaded, seconds < duration else { return }
        seek(to: seconds)
        start()
    }

    func pause() { if isPlaying { toggle() } }

    /// Goes there and is silent.
    func ready(at seconds: Double) {
        pause()
        if isLoaded, seconds < duration { seek(to: seconds) }
    }

    /// Kept just short of the end so there is always a (possibly tiny) segment
    /// left to schedule: seeking never ends playback, that is the timer's job.
    func seek(to seconds: Double) {
        guard isLoaded, let node else { return }
        let position = max(0, min(seconds, duration - 0.05))
        // stop() clears the scheduled segment (and resets the node's playerTime);
        // a fresh segment from the new position restores the invariant that one
        // segment starting at `seekOffset` is always queued.
        node.stop()
        scheduleSegment(from: position)
        if isPlaying { isPlaying = startNode() }
        show(position)
    }

    func skip(_ seconds: Double) {
        seek(to: clock.seconds + seconds)
    }

    /// Unloads.
    func stop() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        node?.stop()
        engine?.stop()
        node = nil
        monoMixer = nil
        engine = nil
        file = nil
        loadedURL = nil
        loadedIdentity = nil
        seekOffset = 0
        isScrubbing = false
        // Set only when they change: the page watches them.
        if isPlaying { isPlaying = false }
        if isLoaded { isLoaded = false }
        if duration != 0 { duration = 0 }
        show(0)
    }

    // MARK: - Internals

    /// `connect` can raise, for instance for a format the output refuses. Then
    /// there is no player.
    private static func connect(_ node: AVAudioPlayerNode, _ mixer: AVAudioMixerNode, in engine: AVAudioEngine, format: AVAudioFormat) -> Bool {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else { return false }
        do {
            try catchingObjCExceptions {
                engine.connect(node, to: mixer, format: format)
                engine.connect(mixer, to: engine.mainMixerNode, format: mono)
                engine.prepare()
            }
            return true
        } catch {
            return false
        }
    }

    private func start() {
        guard !isPlaying, startNode() else { return }
        isPlaying = true
        updateTurn()
    }

    /// `play` raises when the engine is not running.
    private func startNode() -> Bool {
        guard let engine, let node else { return false }
        if !engine.isRunning, (try? engine.start()) == nil { return false }
        return (try? catchingObjCExceptions { node.play() }) != nil
    }

    private func show(_ seconds: Double) {
        if clock.seconds != seconds { clock.seconds = seconds }
        updateTurn()
    }

    private func updateTurn() {
        let turn = isPlaying || clock.seconds > 0 ? timeline?.turn(at: clock.seconds) : nil
        if playing.index != turn { playing.index = turn }
    }

    /// Runs only while playing. In the common modes: a menu that is open or a
    /// page that scrolls must not stop it.
    private func runTimer() {
        timer?.invalidate()
        timer = nil
        guard isPlaying else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Reads the player node; rewinds to the start at EOF. The node keeps
    /// rendering (silence) after its segment drains, so EOF is detected by the
    /// play head passing `duration`. `lastRenderTime` / `playerTime` are nil
    /// before the first render — keep the last time then.
    private func tick() {
        guard isPlaying, !isScrubbing, let nodeTime = node?.lastRenderTime,
              let playerTime = node?.playerTime(forNodeTime: nodeTime), playerTime.sampleRate > 0 else { return }
        let elapsed = seekOffset + Double(playerTime.sampleTime) / playerTime.sampleRate
        guard elapsed < duration else { return finishPlayback() }
        show(max(elapsed, 0))
    }

    /// Queues one segment from `seconds` to the end of the file and records it
    /// as the new `seekOffset`. No-op when nothing remains past `seconds`.
    private func scheduleSegment(from seconds: Double) {
        guard let file, let node else { return }
        let startFrame = AVAudioFramePosition((seconds * file.processingFormat.sampleRate).rounded())
        let remaining = file.length - startFrame
        guard remaining > 0 else { return }
        node.scheduleSegment(file, startingFrame: startFrame, frameCount: AVAudioFrameCount(remaining), at: nil)
        seekOffset = seconds
    }

    /// An output-device switch (AirPods connect/disconnect, display speakers)
    /// stops the engine and invalidates its connection formats. Rebuild the
    /// graph, reschedule from where playback was, and resume if it was playing —
    /// otherwise the player freezes with `isPlaying` stuck true.
    private func handleConfigurationChange() {
        guard let engine, let node, let mixer = monoMixer, let file else { return }
        let position = max(0, min(clock.seconds, duration - 0.05))
        node.stop()
        engine.stop()
        engine.disconnectNodeOutput(node)
        engine.disconnectNodeOutput(mixer)
        guard Self.connect(node, mixer, in: engine, format: file.processingFormat) else { return stop() }
        scheduleSegment(from: position)
        if isPlaying { isPlaying = startNode() }
        show(position)
    }

    /// EOF: rewind to the start (segment re-queued, ready for the next Play) and
    /// pause the engine so an idle player doesn't keep the render thread hot.
    private func finishPlayback() {
        node?.stop()
        scheduleSegment(from: 0)
        engine?.pause()
        isPlaying = false
        show(0)
    }
}

/// A file on disk as `stat` names it: device, inode, size and modification
/// time. A file renamed over the old one at the same path differs; reading it
/// costs one `stat`, never a download.
struct FileIdentity: Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int

    /// nil when there is no file at `url`.
    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
    }
}
