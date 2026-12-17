import Foundation

/// A cover ready to be drawn: the scene, and what asking for it cost in USD.
public struct CoverPlan: Sendable, Equatable {
    public var scene: CoverScene
    public var cost: Double

    public init(scene: CoverScene, cost: Double) {
        self.scene = scene
        self.cost = cost
    }
}

/// Everything before the image call (covers looks and rating design §2.1, §3):
/// reads the meeting and its neighbours, picks the look, asks for the scene,
/// and makes sure the scene names nobody who was there. `CoverDrawing.draw` and
/// `kleoth illustrate --dry-run` both plan through this.
public struct CoverPlanner: Sendable {
    /// Seconds one scene call may take (11–33 s in the experiments, through
    /// Claude Code; a local model may still have to load). It also bounds a
    /// transport that waits for connectivity and a CLI that never answers. A
    /// call that fails is not repeated; only a named participant asks again,
    /// with its own budget.
    public static let sceneBudget: TimeInterval = 120

    public let sceneWriter: CoverSceneWriter
    /// A number in 0..<1 for `CoverStylePicker`, drawn once per cover.
    public let random: @Sendable () -> Double
    /// The quote code of the owner's taste block; injected so a test can read the message.
    let makeCode: @Sendable () -> String
    /// Tests only: replaces `sceneBudget`.
    var budgetOverride: TimeInterval?

    public init(
        sceneWriter: CoverSceneWriter,
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        makeCode: @escaping @Sendable () -> String = { LiveCheckPrompt.makeCode() }
    ) {
        self.sceneWriter = sceneWriter
        self.random = random
        self.makeCode = makeCode
    }

    /// `style` is a look asked for by name or pinned in Settings; nil is Random.
    ///
    /// A scene that names a participant is asked for once more, naming them.
    /// If the second answer names someone too, or the second call fails, the
    /// names are taken out of what is drawn (`drawnWithoutNames`): a name never
    /// reaches the image engine, and a false hit never costs the owner a cover
    /// (design §11). Every answer's cost is in the plan.
    ///
    /// Throws `CoverError.noSummary` before any call when there is no summary,
    /// a cancellation, else the first scene call's own error. Reads files only.
    public func plan(meetingDir: URL, style: CoverStyle?) async throws -> CoverPlan {
        let (title, summary) = try Self.loadInputs(meetingDir: meetingDir)
        let history = CoverHistory(meetingDir: meetingDir)
        let picked = style ?? CoverStylePicker.pick(
            recent: history.recentStyles, replacing: history.replacing, disliked: history.dislikedStyles,
            stars: history.stars, unit: random()
        )
        let code = makeCode()
        var input = CoverSceneInput(
            title: title, summary: summary, neighbours: history.neighbours(), earlier: history.earlier(),
            taste: history.taste(code: code), code: code
        )
        let names = CoverNameGuard(meetingDir: meetingDir)

        var (scene, cost) = try await ask(input, style: picked)
        var named = Self.named(in: scene, names)
        if !named.isEmpty {
            try Task.checkCancellation()
            input.named = named
            do {
                let second = try await ask(input, style: picked)
                (scene, named) = (second.scene, Self.named(in: second.scene, names))
                cost += second.cost
            } catch {
                // The first answer stands, without its names.
                if DictationTranscription.isCancellation(error) || Task.isCancelled { throw error }
            }
        }
        if !named.isEmpty { scene = Self.drawnWithoutNames(scene, names) }
        return CoverPlan(scene: Self.withoutNames(scene, names), cost: cost)
    }

    private func ask(_ input: CoverSceneInput, style: CoverStyle) async throws -> (scene: CoverScene, cost: Double) {
        let sceneWriter = self.sceneWriter
        return try await withTimeout(seconds: budgetOverride ?? Self.sceneBudget) {
            try await sceneWriter.write(input, style: style)
        }
    }

    // MARK: - Names

    /// The participants named in what the image engine would get: the scene,
    /// the look, and for a lettered look the words and what they stand on.
    static func named(in scene: CoverScene, _ names: CoverNameGuard) -> [String] {
        var found = names.hits(in: scene.scene) + names.hits(in: scene.look)
        let lettered = scene.topics.filter { $0.word != nil }
        for word in lettered.compactMap(\.word) + [scene.word].compactMap({ $0 }) where names.isHit(word: word) {
            found.append(word)
        }
        found += lettered.flatMap { names.hits(in: $0.icon) }
        var seen = Set<String>()
        return found.filter { seen.insert($0.lowercased()).inserted }
    }

    /// What is drawn, with every participant taken out: "someone" in the scene
    /// and the look, and a lettered name not lettered at all (a poster then has
    /// no title, a set no words: one word for each thing or none). A clause
    /// that names the dropped lettering ("titled ANNA") goes with it, so no
    /// engine letters "someone".
    static func drawnWithoutNames(_ scene: CoverScene, _ names: CoverNameGuard) -> CoverScene {
        var copy = scene
        var dropped: [String] = []
        if let word = scene.word, names.isHit(word: word) {
            copy.word = nil
            dropped.append(word)
        }
        let letteredNames = scene.topics.compactMap(\.word).filter(names.isHit(word:))
        if !letteredNames.isEmpty {
            dropped += letteredNames
            for index in copy.topics.indices {
                copy.topics[index].word = nil
                copy.topics[index].icon = withoutTitle(scene.topics[index].icon, words: letteredNames)
            }
            if copy.style == .oneSetWords { copy.style = .oneSet }
        }
        copy.scene = names.redacted(withoutTitle(scene.scene, words: dropped))
        copy.look = names.redacted(withoutTitle(scene.look, words: dropped))
        return copy
    }

    /// `text` without the lettering of `words`: what would be drawn as text is
    /// never turned into "someone". The clause that names the lettering goes
    /// with it ("titled ANNA", "with the word ANNA in huge letters across the
    /// top", "; its title, ANNA, glows in neon", "“ANNA” in huge letters"); a
    /// sign or a banner stays without its word; a quoted name goes wherever it
    /// is. A plain mention ("Anna holds a lamp") is left to `redacted`.
    static func withoutTitle(_ text: String, words: [String]) -> String {
        var out = text
        let quote = #"["“”'‘’«»]?"#
        let size = #"\s+in\s+(?:[\p{L}-]+\s+){0,2}?(?:letters|capitals|type|lettering|neon)"#
        let place = #"(?:\s+(?:across|along|at|over|above|below|under|around)\s+(?:the|its)\s+[\p{L}-]+)?"#
        for word in words where !word.isEmpty {
            let named = quote + #"\b"# + NSRegularExpression.escapedPattern(for: word) + #"\b"# + quote
            for (pattern, template) in [
                (#"[,;]?\s*\b(?:its|the|a|an|their)\s+(?:title|word|name|sign|caption|lettering|label|headline)\s*,\s*"#
                    + named + #"\s*,[^,;.!?]*"#, ""),
                (#"[,;]?\s*\b(?:titled|entitled|called|named|reading|lettered|labell?ed|marked|stamped|inscribed|spelling|that reads|with the (?:title|word|name|letters))\s+"#
                    + named + "(?:" + size + place + ")?", ""),
                (#"[,;]?\s*"# + named + size + place, ""),
                (#"\b(title|word|name|sign|banner|caption|lettering|label|headline|letters|logo|marquee)\s+"# + named, "$1"),
                (#"\s*["“'‘«]\b"# + NSRegularExpression.escapedPattern(for: word) + #"\b["”'’»]"#, ""),
            ] {
                out = out.replacingOccurrences(of: pattern, with: template, options: [.regularExpression, .caseInsensitive])
            }
        }
        return out.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([.,;:!?])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[,;]+([.,;:!?])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// The fields that are kept in `cover.json` but never drawn, with every
    /// participant turned into "someone".
    private static func withoutNames(_ scene: CoverScene, _ names: CoverNameGuard) -> CoverScene {
        var copy = scene
        copy.subject = scene.subject.map(names.redacted)
        copy.stage = scene.stage.map(names.redacted)
        copy.hero = names.redacted(scene.hero)
        for index in copy.topics.indices {
            copy.topics[index].topic = names.redacted(scene.topics[index].topic)
            copy.topics[index].icon = names.redacted(scene.topics[index].icon)
        }
        return copy
    }

    // MARK: - The meeting

    /// The scene step's inputs. Throws `CoverError.noSummary` when
    /// `summary.json` is missing or unreadable: the scene is never written
    /// from the transcript.
    static func loadInputs(meetingDir: URL) throws -> (title: String, summary: MeetingSummary) {
        let meetings = MeetingStore(baseDir: meetingDir.deletingLastPathComponent())
        guard let summary = try? meetings.loadSummary(in: meetingDir) else { throw CoverError.noSummary }
        return (title(of: meetingDir), summary)
    }

    /// The title the picture has to answer: the one on the meeting's page and
    /// row (the calendar's, or the user's), then the summary's own when it says
    /// something else. A placeholder ("Recording · Zoom · …") names nothing, and
    /// a scene would draw it, so it is left out.
    static func title(of meetingDir: URL) -> String {
        func title(in name: String) -> String? {
            guard let data = MeetingFiles.read(meetingDir.appendingPathComponent(name), maxBytes: 16 << 20),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let raw = object["title"] as? String else { return nil }
            let line = LiveCheckPrompt.singleLine(raw)
            return line.isEmpty || MeetingMetadata.isPlaceholderTitle(line) ? nil : line
        }
        let shown = title(in: "meta.json"), summarized = title(in: "summary.json")
        guard let shown else { return summarized ?? "Untitled meeting" }
        guard let summarized, !shown.localizedCaseInsensitiveContains(summarized) else { return shown }
        if summarized.localizedCaseInsensitiveContains(shown) { return summarized }
        return "\(shown) — \(summarized)"
    }
}
