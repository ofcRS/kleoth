import AVFoundation
import Foundation
import KleothCapture
import KleothCore

// livecheck — "Check that" without the app (live-check design §5).
//
// Drives the app's own path (`LiveTail` feeders → `LiveTailTranscriber` →
// `LiveCheckSession` → `T3Agent` over ssh) on two lane files or on text, and
// prints what each step took. Never reads a meeting folder; writes nothing
// but what `--record <dir>` names.
//
//   livecheck --mic m.wav --system s.wav --transcribe-only [--window 300] [--attribution mixed|lanes] [--at 150]
//   livecheck --mic m.wav --system s.wav --chunks [--at 343] [--cut-at a,b,…] [--compare] [--record <dir>]
//             [--ring s] [--fail-chunks n]
//   livecheck (--mic … --system … | --text t.txt) --dry-run [--at 150,343] [--ask "…"]...
//   livecheck --check --host h --project p [--ssh-options "…"]
//   livecheck (--mic … --system … | --text t.txt) --host h --project p [--provider p --model m]
//             [--ssh-options "…"] [--thread id] [--name n] [--context-file f] [--deadline s]
//             [--at a,b,…] [--ask "…"]... [--print-message] [--record <dir>] [--background] [--prepare]
//
// Each `--at` moment (seconds into the files; default: their end) is one
// press, in order; the i-th `--ask` is added as a "You:" line at the i-th
// press, so a probe controls the marked question. `--text` lines read
// "[mm:ss] You: …" or "Them: …" (no time: 5 s apart). The ElevenLabs key comes
// from `Credentials.resolve()` (env, .env, ~/.config/kleoth/config.json).
//
// `--chunks` (design §11): the session's background transcription over the
// files up to the (last) `--at` moment, on a simulated clock, then the press's
// remainder, with Scribe's time for each and, for comparison, the old press's
// window; `--cut-at` forces the cuts (no pause search) to try the word guard;
// `--compare` also transcribes the whole span in one pass and lists the words
// the chunks lost or repeated. Nothing goes to T3. `--ring s` reads the files
// through a ring of that many seconds fed as the simulated clock advances (the
// app's: `LiveCheckSettings.tailSeconds`, 360 s at the defaults), so old audio
// is let go of as in a meeting; without it the ring holds the whole files.
// `--fail-chunks n` fails the first n chunks (a Scribe outage) to show the
// back-off and the gap once the ring has let go of the audio.
// `--background` runs those chunks before each live press, so the press sends
// the whole meeting; `--prepare` starts the thread with the preparation first.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("livecheck: \(message)\n".utf8))
    exit(1)
}

var argv = Array(CommandLine.arguments.dropFirst())
@MainActor func value(_ flag: String) -> String? {
    guard let index = argv.firstIndex(of: flag) else { return nil }
    guard index + 1 < argv.count else { fail("\(flag) needs a value") }
    let value = argv[index + 1]
    argv.removeSubrange(index...(index + 1))
    return value
}
@MainActor func values(_ flag: String) -> [String] {
    var out: [String] = []
    while let next = value(flag) { out.append(next) }
    return out
}
@MainActor func flag(_ name: String) -> Bool {
    guard let index = argv.firstIndex(of: name) else { return false }
    argv.remove(at: index)
    return true
}
func path(_ text: String) -> URL { URL(fileURLWithPath: (text as NSString).expandingTildeInPath) }

if flag("--help") || flag("-h") {
    print("""
        usage: livecheck --mic <audio> --system <audio> --transcribe-only [--window s] [--attribution mixed|lanes] [--at s]
               livecheck (--mic … --system … | --text <file>) --dry-run [--at a,b] [--ask "…"]…
               livecheck --check --host <h> --project <p> [--ssh-options "…"]
               livecheck (--mic … --system … | --text <file>) --host <h> --project <p> [--provider p --model m]
                         [--ssh-options "…"] [--thread <id>] [--name <n>] [--context-file <f>] [--deadline s]
                         [--window s] [--at a,b,…] [--ask "…"]… [--print-message] [--record <dir>] [--no-dictionary]
                         [--background] [--prepare]
               livecheck --mic <audio> --system <audio> --chunks [--at s] [--cut-at a,b,…] [--compare] [--record <dir>]
                         [--ring s] [--fail-chunks n]
        """)
    exit(0)
}

let micURL = value("--mic").map(path)
let systemURL = value("--system").map(path)
let textURL = value("--text").map(path)
let transcribeOnly = flag("--transcribe-only")
let dryRun = flag("--dry-run")
let checkOnly = flag("--check")
let printMessage = flag("--print-message") || dryRun
let noDictionary = flag("--no-dictionary")
let chunksMode = flag("--chunks")
let compare = flag("--compare")
let backgroundPresses = flag("--background")
let prepareFirst = flag("--prepare")
let ringSeconds = value("--ring").map { given -> Int in
    guard let seconds = Int(given), seconds >= 30 else { fail("--ring takes whole seconds, at least 30") }
    return seconds
}
let failChunks = value("--fail-chunks").map { given -> Int in
    guard let count = Int(given), count >= 0 else { fail("--fail-chunks takes a count") }
    return count
}
var manualCuts: [Double]?
if let given = value("--cut-at") {
    manualCuts = given.split(separator: ",").map { Double($0) ?? -1 }
    if manualCuts!.contains(where: { $0 <= 0 }) { fail("--cut-at takes seconds, comma-separated") }
}
var attribution = LiveTailAttribution.mixed
if let given = value("--attribution") {
    guard let parsed = LiveTailAttribution(rawValue: given) else { fail("--attribution is mixed or lanes") }
    attribution = parsed
}
let asks = values("--ask")
var moments: [Double]?
if let given = value("--at") {
    moments = given.split(separator: ",").map { Double($0) ?? -1 }
    if moments!.contains(where: { $0 < 0 }) { fail("--at takes seconds, comma-separated") }
}
let recordDir = value("--record").map(path)
let threadArgument = value("--thread")
// The thread title is "Kleoth: <name> yyyy-MM-dd HH:mm", as the app makes it.
let name = value("--name") ?? "live check probe (throwaway)"

var config: [String: String] = [LiveCheckSettings.Key.enabled: "true"]
for (flagName, key) in [
    ("--host", LiveCheckSettings.Key.host), ("--project", LiveCheckSettings.Key.project),
    ("--provider", LiveCheckSettings.Key.provider), ("--model", LiveCheckSettings.Key.model),
    ("--ssh-options", LiveCheckSettings.Key.sshOptions), ("--context-file", LiveCheckSettings.Key.contextFile),
    ("--window", LiveCheckSettings.Key.windowSeconds), ("--deadline", LiveCheckSettings.Key.deadlineSeconds),
] {
    if let given = value(flagName) { config[key] = given }
}
let settings = LiveCheckSettings.load(config: config)
if !argv.isEmpty { fail("unknown arguments: \(argv.joined(separator: " "))") }

func format(_ seconds: Double) -> String { String(format: "%.2f", seconds) }
func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

// MARK: - Remote

@MainActor func makeAgent() -> T3Agent {
    if let problem = settings.configurationProblem { fail(problem) }
    // The app's own control directory: the probe shares the app's connection.
    let control = LiveCheckRemote.controlDirectory()
    do {
        let remote = try SSHT3Remote(settings: settings, controlDirectory: control, runner: FoundationProcessRunner())
        return T3Agent(remote: remote, host: settings.host)
    } catch {
        fail("\(error)")
    }
}

if checkOnly {
    let agent = makeAgent()
    do {
        let seconds = try await agent.check(project: settings.project, timeout: 30)
        print("check     : ok in \(format(seconds)) s (ssh + t3 + the project)")
        let again = try await agent.check(project: settings.project, timeout: 30)
        print("check     : ok in \(format(again)) s again (the connection reused)")
    } catch {
        print("check     : FAILED — \(error)")
        exit(2)
    }
    exit(0)
}

// MARK: - Source

let keyterms = noDictionary ? [] : PersonalDictionaryStore().sentTerms()
var transcriber: LiveTailTranscriber?
var textLines: [LiveCheckLine] = []
var fileSeconds: Double = 0

if let textURL {
    guard let text = try? String(contentsOf: textURL, encoding: .utf8) else { fail("can't read \(textURL.path)") }
    var clock = 0.0
    for raw in text.split(whereSeparator: \.isNewline) {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { continue }
        if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
            let stamp = line[line.index(after: line.startIndex)..<close].split(separator: ":").compactMap { Double($0) }
            clock = stamp.reduce(0) { $0 * 60 + $1 }
            line = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        }
        let speaker: LiveCheckSpeaker = line.hasPrefix("You:") ? .you : .them
        if let colon = line.firstIndex(of: ":"), line.hasPrefix("You:") || line.hasPrefix("Them:") {
            line = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        textLines.append(LiveCheckLine(start: clock, speaker: speaker, text: line))
        clock += 5
    }
    fileSeconds = clock
} else {
    guard micURL != nil || systemURL != nil else { fail("give --mic/--system audio or --text (see --help)") }
    for url in [micURL, systemURL].compactMap({ $0 }) {
        guard let file = try? AVAudioFile(forReading: url) else { fail("can't open \(url.path)") }
        fileSeconds = max(fileSeconds, Double(file.length) / file.processingFormat.sampleRate)
    }
    guard let key = Credentials.resolve().elevenLabsKey, !key.isEmpty else {
        fail("no ElevenLabs API key (set ELEVEN_API_KEY, a .env, or ~/.config/kleoth/config.json): Check that sends audio to Scribe")
    }
    transcriber = LiveTailTranscriber(
        scribe: ScribeClient(apiKey: key, transport: URLSessionTransport()), keyterms: keyterms, attribution: attribution
    )
}
let presses = moments ?? [fileSeconds]

/// With `--background` / `--chunks`: the whole files in one ring, read on a
/// simulated clock (the app's ring holds `settings.tailSeconds`).
var wholeTail: LiveTail?
@MainActor func whole() throws -> LiveTail {
    if let wholeTail { return wholeTail }
    let tail = try LiveTail.replay(mic: micURL, system: systemURL, seconds: Int(fileSeconds.rounded(.up)) + 60)
    wholeTail = tail
    return tail
}

/// With `--ring`: the files fed into a ring of that size up to the clock.
var ringReplay: LiveTailReplay?
/// The tail a chunk or a press at `moment` reads: the ring fed up to then
/// (`--ring`), else the whole files.
@MainActor func ringTail(at moment: Double) throws -> LiveTail {
    guard let ringSeconds else { return try whole() }
    if ringReplay == nil { ringReplay = try LiveTailReplay(mic: micURL, system: systemURL, seconds: ringSeconds) }
    try ringReplay!.advance(to: moment)
    return ringReplay!.tail
}

/// `--fail-chunks`: the first chunks fail as in a Scribe outage.
final class FailingFirst: LiveCheckTranscribing, @unchecked Sendable {
    private let inner: any LiveCheckTranscribing
    private let lock = NSLock()
    private var left: Int

    init(_ inner: any LiveCheckTranscribing, count: Int) {
        self.inner = inner
        left = count
    }

    func transcribe(_ snapshot: LiveTailSnapshot, keepFrom: Double) async throws -> LiveTailTranscript {
        let fail = lock.withLock { () -> Bool in
            defer { left = max(0, left - 1) }
            return left > 0
        }
        if fail { throw URLError(.timedOut) }
        return try await inner.transcribe(snapshot, keepFrom: keepFrom)
    }
}
let chunkTranscriber: (any LiveCheckTranscribing)? = transcriber.map { scribe -> any LiveCheckTranscribing in
    if let failChunks { return FailingFirst(scribe, count: failChunks) }
    return scribe
}

@MainActor func source(at moment: Double) throws -> LiveCheckSession.Source {
    if let transcriber {
        if backgroundPresses { return .tail(try ringTail(at: moment), transcriber, now: moment) }
        let tail = try LiveTail.replay(mic: micURL, system: systemURL, seconds: settings.tailSeconds, through: moment)
        return .tail(tail, transcriber)
    }
    return .lines(textLines.filter { $0.start < moment }, now: moment)
}

/// The session's background chunks from where they stopped up to `moment`,
/// on a simulated clock: Scribe's own time is the only wait.
@MainActor func runChunks(_ session: LiveCheckSession, transcriber: any LiveCheckTranscribing, through moment: Double, from start: Double) async throws -> Double {
    var from = start
    while from <= moment {
        let step = await session.backgroundStep(tail: try ringTail(at: from), transcriber: transcriber, now: from)
        if let chunk = step.chunk {
            print("chunk \(chunk.number)   : \(format(chunk.newFrom))–\(format(chunk.windowEnd)) s (audio from \(format(chunk.windowStart))), "
                + "scribe \(chunk.transcriptionSeconds.map { format($0) + " s" } ?? "—"), \(chunk.outcome), text through \(chunk.heardThrough.map(format) ?? "—") s"
                + (chunk.gapSeconds.map { ", gap \(format($0)) s before it" } ?? ""))
        }
        if step.wait > 0 { from += min(step.wait, LiveCheckChunking.tickSeconds) }
    }
    return from
}

// MARK: - Transcribe only

if transcribeOnly {
    guard let transcriber else { fail("--transcribe-only needs audio") }
    for moment in presses {
        let tail = try LiveTail.replay(mic: micURL, system: systemURL, seconds: settings.tailSeconds, through: moment)
        let plan = LiveCheckLedger().plan(now: tail.now, windowSeconds: Double(settings.windowSeconds))
        let snapshot = tail.snapshot(from: plan.audioStart, to: plan.audioEnd)
        do {
            let result = try await transcriber.transcribe(snapshot, keepFrom: plan.keepFrom)
            let words = result.lines.reduce(0) { $0 + $1.text.split(separator: " ").count }
            print("""
                window    : \(format(plan.audioStart))–\(format(plan.audioEnd)) s (\(format(snapshot.duration)) s of audio), \(attribution.rawValue)
                scribe    : \(format(result.seconds)) s for \(result.calls) call(s), \(format(result.billedSeconds)) s billed = $\(String(format: "%.4f", LiveCheckRecordStore.cost(audioSeconds: result.billedSeconds)))
                lines     : \(result.lines.count) (\(words) words; You \(result.lines.filter { $0.speaker == .you }.count), Them \(result.lines.filter { $0.speaker == .them }.count)), language \(result.languageCode ?? "?")
                """)
            for line in result.lines.prefix(4) {
                print("  [\(LiveCheckPrompt.clock(line.start))] \(line.speaker.rawValue): \(line.text.prefix(90))")
            }
        } catch {
            print("scribe    : FAILED — \(error)")
            exit(2)
        }
    }
    exit(0)
}

// MARK: - Chunks (design §11)

if chunksMode {
    guard let transcriber, let chunkTranscriber else { fail("--chunks needs audio") }
    let end = presses.last ?? fileSeconds
    var tail = try whole()
    var boundaries: [Double] = []
    var heard: LiveCheckHeard
    if let manualCuts {
        // Forced cuts: the session's chunk step without its pause search.
        heard = LiveCheckHeard()
        for cut in manualCuts.sorted() where cut < end {
            let start = heard.through
            let snapshot = tail.snapshot(from: max(0, start - LiveCheckLedger.overlapSeconds), to: cut)
            do {
                let result = try await transcriber.transcribe(snapshot, keepFrom: start)
                let safe = result.committedEnd > start + 1
                heard.append(result.words, from: start, through: safe ? result.committedEnd : cut)
                print("chunk     : \(format(start))–\(format(cut)) s forced, scribe \(format(result.seconds)) s, text through \(format(heard.through)) s")
            } catch {
                fail("scribe failed: \(error)")
            }
            boundaries.append(heard.through)
        }
    } else {
        let session = LiveCheckSession(threadName: name, startedAt: Date(), meetingDir: recordDir)
        await session.enableBackgroundText()
        _ = try await runChunks(session, transcriber: chunkTranscriber, through: end, from: 0)
        tail = try ringTail(at: end)
        if let ringSeconds { print("ring      : \(ringSeconds) s, holds \(format(LiveCheckChunking.oldestHeld(now: end, ringSeconds: Double(ringSeconds))))–\(format(end)) s at the press") }
        heard = await session.heard ?? LiveCheckHeard()
        for gap in heard.gaps { print("gap       : \(format(gap.from))–\(format(gap.to)) s (\(gap.cause.rawValue))") }
        boundaries = heard.words.isEmpty ? [] : [heard.through]
        if let record = recordDir {
            let log = LiveCheckRecordStore(meetingDir: record).load()
            boundaries = (log?.checks ?? []).compactMap(\.heardThrough)
        }
    }

    // The press: the remainder since the last chunk (new), the window (before).
    let plan = LiveCheckLedger().plan(now: end, oldestHeld: LiveCheckChunking.oldestHeld(now: end, ringSeconds: Double(tail.seconds)), heardThrough: heard.through)
    let remainder = tail.snapshot(from: plan.audioStart, to: end)
    let oldPlan = LiveCheckLedger().plan(now: end, windowSeconds: Double(settings.windowSeconds))
    let window = tail.snapshot(from: oldPlan.audioStart, to: end)
    do {
        let new = try await transcriber.transcribe(remainder, keepFrom: plan.keepFrom)
        print("press     : remainder \(format(plan.keepFrom))–\(format(end)) s (\(format(remainder.duration)) s of audio): scribe \(format(new.seconds)) s")
        let old = try await transcriber.transcribe(window, keepFrom: oldPlan.keepFrom)
        print("before    : window \(format(oldPlan.keepFrom))–\(format(end)) s (\(format(window.duration)) s of audio): scribe \(format(old.seconds)) s")
        let chunked = heard.words + new.words.filter { $0.start >= plan.keepFrom }
        print("text      : \(chunked.count) words from 00:00 in the chunks + the remainder")
        if compare {
            let single = try await transcriber.transcribe(try whole().snapshot(from: 0, to: end), keepFrom: 0)
            print("one pass  : \(single.words.count) words, scribe \(format(single.seconds)) s")
            ChunkComparison.report(chunked: chunked, single: single.words, boundaries: boundaries + [plan.keepFrom])
        }
    } catch {
        fail("scribe failed: \(error)")
    }
    exit(0)
}

// MARK: - Presses

let meeting = LiveCheckMeeting(
    title: name, startedAt: Date().addingTimeInterval(-fileSeconds), app: "livecheck probe",
    contextFileText: LiveCheckSession.contextFile(settings.contextFile)?.text,
    contextFileName: LiveCheckSession.contextFile(settings.contextFile)?.name
)

if dryRun {
    var ledger = LiveCheckLedger()
    for (index, moment) in presses.enumerated() {
        let plan = ledger.plan(now: moment, windowSeconds: Double(settings.windowSeconds))
        var lines = textLines.filter { $0.start >= plan.keepFrom && $0.start < moment }
        if transcriber != nil { print("(audio: --dry-run sends nothing to Scribe; transcript left empty)") ; lines = [] }
        if index < asks.count { lines.append(LiveCheckLine(start: moment, speaker: .you, text: asks[index])) }
        let question = LiveCheckQuestion(number: plan.number, now: moment, newFrom: plan.keepFrom, continues: plan.continues, lines: lines)
        let message = index == 0 && threadArgument == nil
            ? LiveCheckPrompt.seed(meeting: meeting, question: question)
            : LiveCheckPrompt.followUp(question)
        print("----- press \(index + 1) at \(format(moment)) s: \(message.count) characters -----")
        print(message)
        ledger.commit(plan)
    }
    exit(0)
}

let agent = makeAgent()
if let threadArgument {
    do { _ = try LiveCheckValidation.threadId(threadArgument) } catch { fail("\(error)") }
}
let session = LiveCheckSession(threadName: name, startedAt: meeting.startedAt, meetingDir: recordDir, threadId: threadArgument)
let press = LiveCheckSession.Press(settings: settings, meeting: meeting, agent: agent)
if prepareFirst {
    let started = ContinuousClock.now
    if let entry = await session.prepare(press: press, now: min(presses.first ?? 0, LiveCheckPreparation.delaySeconds)) {
        print("""
            ----- preparation -----
            thread    : \(entry.threadId ?? "—") (\(entry.outcome)\(entry.error.map { ": " + $0 } ?? ""))
            t3        : \(format(entry.agentSeconds ?? 0)) s (exit \(entry.exitStatus.map(String.init) ?? "—")), \(entry.charactersSent) characters sent, total \(format(seconds(started.duration(to: .now)))) s
            reply     : \(entry.answer ?? "—")
            """)
    } else {
        print("----- preparation: skipped -----")
    }
}
var chunkClock = 0.0
if backgroundPresses, transcriber != nil { await session.enableBackgroundText() }
for (index, moment) in presses.enumerated() {
    if backgroundPresses, let transcriber {
        chunkClock = try await runChunks(session, transcriber: chunkTranscriber ?? transcriber, through: moment, from: chunkClock)
    }
    let started = ContinuousClock.now
    await session.setAppendedLine(index < asks.count ? LiveCheckLine(start: moment, speaker: .you, text: asks[index]) : nil)
    let asking = AskingClock()
    do {
        let outcome = try await session.check(try source(at: moment), press: press) { stage in
            if stage == .asking { asking.mark() }
        }
        let total = started.duration(to: .now)
        let entry = outcome.entry
        print("""
            ----- press \(index + 1) at \(format(moment)) s -----
            thread    : \(entry.startedThread ? "started" : "sent to") \(outcome.threadId)
            window    : \(format(entry.windowStart))–\(format(entry.windowEnd)) s, new from \(format(entry.newFrom)) s
            scribe    : \(entry.transcriptionSeconds.map { format($0) + " s" } ?? "—"), \(format(entry.audioSeconds)) s billed
            t3        : \(format(entry.agentSeconds ?? 0)) s (exit \(entry.exitStatus.map(String.init) ?? "—")), \(entry.charactersSent) characters sent
            total     : \(format(Double(total.components.seconds) + Double(total.components.attoseconds) / 1e18)) s (asking began at \(asking.text(since: started)))
            say       : \(outcome.answer.say ?? "(no Say: line)")
            detail    : \(outcome.answer.detail.replacingOccurrences(of: "\n", with: "\n            "))
            """)
        if printMessage { print("----- message -----\n\(outcome.message)\n-----") }
    } catch {
        print("----- press \(index + 1) at \(format(moment)) s: FAILED — \(error)")
        if let failure = error as? LiveCheckSession.Failure, let entry = failure.entry {
            print("t3        : \(format(entry.agentSeconds ?? 0)) s, exit \(entry.exitStatus.map(String.init) ?? "—"), outcome \(entry.outcome)")
        }
        exit(2)
    }
}

/// When the ask began, for the probe's timing line.
final class AskingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var at: ContinuousClock.Instant?
    func mark() { lock.withLock { at = .now } }
    func text(since start: ContinuousClock.Instant) -> String {
        guard let at = lock.withLock({ at }) else { return "—" }
        let elapsed = start.duration(to: at)
        return String(format: "%.2f s", Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
    }
}

/// The chunked text against one pass over the same audio (design §11 C):
/// the words each has that the other lacks, by a longest common subsequence
/// on normalized words, with how far each lies from a chunk boundary.
enum ChunkComparison {
    static func normalized(_ word: String) -> String {
        word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    static func report(chunked: [LiveCheckWord], single: [LiveCheckWord], boundaries: [Double]) {
        let a = chunked.filter { !normalized($0.text).isEmpty }
        let b = single.filter { !normalized($0.text).isEmpty }
        let x = a.map { normalized($0.text) }, y = b.map { normalized($0.text) }
        var table = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in stride(from: x.count - 1, through: 0, by: -1) {
            for j in stride(from: y.count - 1, through: 0, by: -1) {
                table[i][j] = x[i] == y[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var i = 0, j = 0
        var onlyChunked: [LiveCheckWord] = [], onlySingle: [LiveCheckWord] = []
        while i < x.count, j < y.count {
            if x[i] == y[j] { i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { onlyChunked.append(a[i]); i += 1 }
            else { onlySingle.append(b[j]); j += 1 }
        }
        onlyChunked += a[i...]
        onlySingle += b[j...]
        func near(_ word: LiveCheckWord) -> String {
            guard let nearest = boundaries.min(by: { abs($0 - word.start) < abs($1 - word.start) }) else { return "" }
            return String(format: ", %.1f s from the cut at %.1f", word.start - nearest, nearest)
        }
        print("compare   : \(table[0][0]) words in common; \(onlyChunked.count) only in the chunks, \(onlySingle.count) only in the one pass; cuts at \(boundaries.map { String(format: "%.2f", $0) }.joined(separator: ", "))")
        for word in onlyChunked { print(String(format: "  + chunks   %7.2f s %@%@", word.start, word.text, near(word))) }
        for word in onlySingle { print(String(format: "  - one pass %7.2f s %@%@", word.start, word.text, near(word))) }
    }
}
