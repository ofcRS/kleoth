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
//   livecheck (--mic … --system … | --text t.txt) --dry-run [--at 150,343] [--ask "…"]...
//   livecheck --check --host h --project p [--ssh-options "…"]
//   livecheck (--mic … --system … | --text t.txt) --host h --project p [--provider p --model m]
//             [--ssh-options "…"] [--thread id] [--name n] [--context-file f] [--deadline s]
//             [--at a,b,…] [--ask "…"]... [--print-message] [--record <dir>]
//
// Each `--at` moment (seconds into the files; default: their end) is one
// press, in order; the i-th `--ask` is added as a "You:" line at the i-th
// press, so a probe controls the marked question. `--text` lines read
// "[mm:ss] You: …" or "Them: …" (no time: 5 s apart). The ElevenLabs key comes
// from `Credentials.resolve()` (env, .env, ~/.config/kleoth/config.json).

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

@MainActor func source(at moment: Double) throws -> LiveCheckSession.Source {
    if let transcriber {
        let tail = try LiveTail.replay(mic: micURL, system: systemURL, seconds: settings.tailSeconds, through: moment)
        return .tail(tail, transcriber)
    }
    return .lines(textLines.filter { $0.start < moment }, now: moment)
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
for (index, moment) in presses.enumerated() {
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
