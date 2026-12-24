import Foundation
import Testing
@testable import KleothCore

/// A saved transcript is never lost and never under another engine's name: not
/// after a crash between two writes, not with two writers, not on a full disk.
@Suite struct MeetingStoreSafetyTests {
    private static let cloud = TranscriptTier.sotaScribe, local = TranscriptTier.local

    private final class Scratch {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("kleoth-safety-\(UUID().uuidString)", isDirectory: true)
        var dir: URL { base.appendingPathComponent("meeting-2026-12-24-100000", isDirectory: true) }
        init() throws { try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: base) }
    }

    /// The first word names the engine: `cloud…` or `local…`.
    private static func raw(_ words: String) -> ScribeResponse {
        ScribeResponse(words: [ScribeWord(text: words, start: 0, end: 1, type: "word", speakerId: "speaker_0")], audioDurationSecs: 60)
    }

    private static func save(_ words: String, summary: Bool = false, provider: String? = "codex", in dir: URL,
                             beforeWrite: @escaping @Sendable () -> Void = {}) throws {
        let tier = words.hasPrefix("cloud") ? cloud : local
        let summary = summary ? MeetingSummary(tldr: "Summary of \(words)") : nil
        try MeetingStore(baseDir: dir.deletingLastPathComponent(), beforeWrite: beforeWrite).save(
            in: dir, raw: raw(words), transcript: TranscriptNormalizer.normalize(raw(words)), summary: summary,
            summaryMarkdown: summary?.tldr, speakerMap: nil,
            metadata: MeetingMetadata(title: "Harbour call", date: "2026-12-24", model: summary == nil ? nil : "m",
                                      transcriptTier: tier, summaryProvider: summary == nil ? nil : provider))
    }

    private static func words(_ file: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try MeetingStore.makeDecoder().decode(ScribeResponse.self, from: Data(contentsOf: file)).words?.first?.text
    }

    /// Every transcript the page can show, by its engine.
    private static func versions(in dir: URL) throws -> [String: String] {
        let store = MeetingStore(baseDir: dir.deletingLastPathComponent())
        var found: [String: String] = [:]
        for tier in [cloud, local] {
            found[tier] = try words(dir.appendingPathComponent("variants/\(tier)/transcript.json"))
        }
        if let shown = try words(dir.appendingPathComponent("transcript.json")) {
            found[try store.loadMetadata(in: dir).transcriptTier ?? local] = shown
        }
        return found
    }

    /// What `change` leaves when it stops before its first, second, … write,
    /// then the whole result.
    private static func stops(of scratch: Scratch, _ change: (@escaping @Sendable () -> Void) throws -> Void) throws -> [URL] {
        let dir = scratch.dir, base = scratch.base
        let count = Counter()
        let copy: @Sendable () -> Void = {
            let stop = base.appendingPathComponent("stop-\(count.next())/\(dir.lastPathComponent)", isDirectory: true)
            try? FileManager.default.createDirectory(at: stop.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: dir.path) { try? FileManager.default.copyItem(at: dir, to: stop) }
        }
        try change(copy)
        copy()
        return (0..<count.value).map { base.appendingPathComponent("stop-\($0)/\(dir.lastPathComponent)", isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var value = 0
        func next() -> Int { lock.withLock { value += 1; return value - 1 } }
    }

    // MARK: - A crash between two writes

    @Test(arguments: ["cloud next", "local next"])
    func aCrashDuringASaveLosesNoTranscript(next: String) throws {
        let scratch = try Scratch(), dir = scratch.dir
        try Self.save("local first", summary: true, in: dir)
        try Self.save("cloud first", summary: true, in: dir)

        let stops = try Self.stops(of: scratch) { try Self.save("local second", in: dir, beforeWrite: $0) }

        #expect(stops.count > 6)
        for (n, stop) in stops.enumerated() {
            for (tier, words) in try Self.versions(in: stop) {
                #expect(words.hasPrefix(tier == Self.cloud ? "cloud" : "local"), "stop \(n): \(words) under \(tier)")
            }
            #expect(try Self.versions(in: stop)[Self.cloud] == "cloud first", "stop \(n)")
            #expect(try Self.versions(in: stop)[Self.local] != nil, "stop \(n)")

            // The next run, over what the crash left.
            try Self.save(next, in: stop)
            let kept = try Self.words(stop.appendingPathComponent("variants/\(Self.cloud)/transcript.json"))
            #expect(kept == "cloud first", "stop \(n), then \(next)")
            #expect(try String(contentsOf: stop.appendingPathComponent("variants/\(Self.cloud)/summary.json"), encoding: .utf8)
                .contains("Summary of cloud first"), "stop \(n), then \(next)")
            #expect(try Self.versions(in: stop)[next.hasPrefix("cloud") ? Self.cloud : Self.local] == next)
        }
    }

    /// `meta.json` of a meeting without a transcript names no engine, which reads as on-device.
    @Test func aCrashDuringTheFirstSaveNamesTheEngineRight() throws {
        let scratch = try Scratch(), dir = scratch.dir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try MeetingStore.makeEncoder().encode(MeetingMetadata(title: "Harbour call", date: "2026-12-24"))
            .write(to: dir.appendingPathComponent("meta.json"))
        let stops = try Self.stops(of: scratch) { try Self.save("cloud first", in: dir, beforeWrite: $0) }
        for (n, stop) in stops.enumerated() {
            #expect(try Self.versions(in: stop)[Self.local] == nil, "stop \(n)")
        }
    }

    @Test func aCrashDuringARestoreLosesNoTranscript() throws {
        let scratch = try Scratch(), dir = scratch.dir
        try Self.save("local first", summary: true, in: dir)
        try Self.save("cloud first", summary: true, in: dir)

        let stops = try Self.stops(of: scratch) {
            try MeetingStore(baseDir: scratch.base, beforeWrite: $0).activateVariant(Self.local, in: dir)
        }

        #expect(stops.count > 6)
        for (n, stop) in stops.enumerated() {
            #expect(try Self.versions(in: stop) == [Self.cloud: "cloud first", Self.local: "local first"], "stop \(n)")
            // The same click again, then back.
            let store = MeetingStore(baseDir: stop.deletingLastPathComponent())
            for (tier, words) in [(Self.local, "local first"), (Self.cloud, "cloud first")] {
                try store.activateVariant(tier, in: stop)
                #expect(try Self.versions(in: stop) == [Self.cloud: "cloud first", Self.local: "local first"], "stop \(n), then \(tier)")
                #expect(try store.loadSummary(in: stop)?.tldr == "Summary of \(words)", "stop \(n), then \(tier)")
            }
        }
    }

    // MARK: - Two writers

    /// The app and `kleoth transcribe` finish at the same moment: the second one stops at each write of the first.
    @Test func twoSavesAtOnceLoseNoTranscript() throws {
        for pause in 0..<12 {
            let scratch = try Scratch(), dir = scratch.dir
            try Self.save("local first", in: dir)
            let count = Counter(), other = DispatchGroup()
            try Self.save("cloud first", in: dir) {
                guard count.next() == pause else { return }
                DispatchQueue.global().async(group: other) { try? Self.save("local second", in: dir) }
                _ = other.wait(timeout: .now() + 0.1)
            }
            #expect(other.wait(timeout: .now() + 10) == .success)
            guard count.value > pause else { return #expect(pause > 6) }
            #expect(try Self.words(dir.appendingPathComponent("transcript.json")) == "local second", "write \(pause)")
            #expect(try Self.versions(in: dir)[Self.cloud] == "cloud first", "write \(pause)")
            #expect(try Self.words(dir.appendingPathComponent("variants/\(Self.local)/transcript.json")) == "local first", "write \(pause)")
        }
    }

    // MARK: - What can't be read or written

    @Test(arguments: ["transcript.json", "summary.json", "summary.md", "context.json", "meta.json"])
    func aFileThatCantBeReadStopsARunBeforeItStarts(name: String) throws {
        let scratch = try Scratch(), dir = scratch.dir, store = MeetingStore(baseDir: scratch.base)
        try Self.save("cloud first", summary: true, in: dir)
        let file = dir.appendingPathComponent(name)
        if name == "context.json" { try Data("{}".utf8).write(to: file) }
        try store.checkTranscriptCanBeReplaced(in: dir)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(throws: MeetingStoreError.transcriptFileUnreadable(name)) { try store.checkTranscriptCanBeReplaced(in: dir) }
        #expect(MeetingProblem.transcription(MeetingStoreError.transcriptFileUnreadable(name), .cloud).outcome()
            == .keep(.transcription, "Not started: a new transcript can't be saved. \"\(name)\" can't be read.", .cloud))
    }

    /// Empty: the meeting's folder itself. Locked, a file can be read but neither replaced nor removed.
    @Test(arguments: [
        "", "transcript.json", "transcript.md", "summary.json", "summary.md", "context.json", "meta.json", "speakers.json", "status.json",
        "transcript.sota-scribe.unsaved.json", "variants", "variants/sota-scribe", "variants/sota-scribe/summary.json",
        "variants/local-whisper", "variants/local-whisper/transcript.md",
    ])
    func whatIsLockedInFinderStopsARunAndARestore(name: String) throws {
        let scratch = try Scratch(), dir = scratch.dir, fm = FileManager.default
        let store = MeetingStore(baseDir: scratch.base)
        try Self.save("cloud first", summary: true, in: dir)
        try Self.save("local first", summary: true, in: dir)
        try Self.save("cloud second", summary: true, in: dir)
        for extra in ["context.json", "speakers.json", "status.json", "transcript.sota-scribe.unsaved.json"] {
            try Data("{}".utf8).write(to: dir.appendingPathComponent(extra))
        }
        try store.checkTranscriptCanBeReplaced(in: dir)

        let item = name.isEmpty ? dir : dir.appendingPathComponent(name)
        try fm.setAttributes([.immutable: true], ofItemAtPath: item.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: item.path) }
        func files() throws -> [String: Data] {
            var found: [String: Data] = [:]
            for path in try fm.subpathsOfDirectory(atPath: dir.path) where !path.hasSuffix(".lock") {
                found[path] = (try? Data(contentsOf: dir.appendingPathComponent(path))) ?? Data()
            }
            return found
        }
        let before = try files(), error = MeetingStoreError.locked(name.isEmpty ? dir.lastPathComponent : name)

        #expect(throws: error) { try store.checkTranscriptCanBeReplaced(in: dir) }
        #expect(throws: error) { try store.activateVariant(Self.local, in: dir) }
        #expect(try files() == before)
        #expect(MeetingProblem.transcription(error, .cloud).outcome() == .keep(
            .transcription, "Not started: a new transcript can't be saved. \"\(name.isEmpty ? dir.lastPathComponent : name)\" is locked in Finder.", .cloud))

        // Locked while the engine ran: nothing of the old version is touched.
        if !name.isEmpty, !name.hasPrefix("transcript.sota") {
            #expect(throws: MeetingStoreError.self) { try Self.save("cloud third", in: dir) }
            var after = try files()
            after["transcript.sota-scribe.unsaved.json"] = before["transcript.sota-scribe.unsaved.json"]
            #expect(after == before)
            #expect(try Self.words(dir.appendingPathComponent("transcript.sota-scribe.unsaved.json")) == "cloud third")
        }
    }

    /// Cloud is paid by then.
    @Test func aTranscriptThatCantBeSavedIsKeptBeside() throws {
        let scratch = try Scratch(), dir = scratch.dir, store = MeetingStore(baseDir: scratch.base)
        try Self.save("local first", summary: true, in: dir)
        let summary = dir.appendingPathComponent("summary.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: summary)

        let error = #expect(throws: MeetingStoreError.self) { try Self.save("cloud first", in: dir) }

        let name = "transcript.sota-scribe.unsaved.json"
        guard case .transcriptUnsaved(name, _)? = error else { return #expect(error == nil, "another error") }
        #expect(MeetingProblem.reason(for: try #require(error), engine: .cloud)
            .hasPrefix("The new transcript is not lost: it is in \"\(name)\" in the meeting's folder. "))
        #expect(try Self.words(dir.appendingPathComponent(name)) == "cloud first")
        #expect(try Self.versions(in: dir) == [Self.local: "local first"])
        #expect(store.availableVariantTiers(in: dir) == [Self.local])

        // The next run that is saved takes its place.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: summary)
        try Self.save("cloud second", in: dir)
        #expect(try Self.versions(in: dir) == [Self.local: "local first", Self.cloud: "cloud second"])
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))

        // Remove Transcription takes one that is left too.
        try Data("{}".utf8).write(to: dir.appendingPathComponent(name))
        try store.removeTranscription(in: dir, trash: false)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
    }

    // MARK: - Who wrote the summary

    @Test func aRestoredSummaryNamesItsOwnAI() throws {
        let scratch = try Scratch(), dir = scratch.dir, store = MeetingStore(baseDir: scratch.base)
        func writtenBy() throws -> String? {
            let meta = try store.loadMetadata(in: dir)
            return MeetingText.writtenBy(provider: meta.summaryProvider, model: meta.model)
        }
        // None in `meta.json` is OpenRouter's.
        try Self.save("local first", summary: true, provider: nil, in: dir)
        try Self.save("cloud first", summary: true, provider: "claude-code", in: dir)
        try store.activateVariant(Self.local, in: dir)
        #expect(try writtenBy() == "Written by OpenRouter, m")
        try store.activateVariant(Self.cloud, in: dir)
        #expect(try writtenBy() == "Written by Claude Code, m")

        // One put away by 0.10.0 and older: the AI is not known.
        let sidecar = dir.appendingPathComponent("variants/\(Self.local)/variant.json")
        var old = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: sidecar)) as? [String: Any])
        #expect(old.removeValue(forKey: "summary_provider") as? String == "openrouter")
        try JSONSerialization.data(withJSONObject: old).write(to: sidecar)
        for _ in 0..<2 {
            try store.activateVariant(Self.local, in: dir)
            #expect(try writtenBy() == "Written by m")
            try store.activateVariant(Self.cloud, in: dir)
        }
    }
}
