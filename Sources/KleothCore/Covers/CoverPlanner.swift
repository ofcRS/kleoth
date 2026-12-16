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
    /// Throws `CoverError.noSummary` before any call when there is no summary,
    /// `CoverError.namedSomeone` when the second answer still names a
    /// participant, else the scene call's own error. Reads files only.
    public func plan(meetingDir: URL, style: CoverStyle?) async throws -> CoverPlan {
        let (title, summary) = try Self.loadInputs(meetingDir: meetingDir)
        let history = CoverHistory(meetingDir: meetingDir)
        let picked = style ?? CoverStylePicker.pick(
            recent: history.recentStyles, replacing: history.replacing, disliked: history.dislikedStyles,
            stars: history.stars, unit: random()
        )
        var input = CoverSceneInput(
            title: title, summary: summary, neighbours: history.neighbours(), earlier: history.earlier(),
            taste: history.taste(code: makeCode())
        )
        let names = CoverNameGuard(meetingDir: meetingDir)

        var (scene, cost) = try await ask(input, style: picked)
        let named = Self.named(in: scene, names)
        if !named.isEmpty {
            try Task.checkCancellation()
            input.named = named
            let second = try await ask(input, style: picked)
            guard Self.named(in: second.scene, names).isEmpty else { throw CoverError.namedSomeone }
            scene = second.scene
            cost += second.cost
        }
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
