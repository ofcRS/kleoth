import Foundation

/// "Check that" (live-check design, docs/plans/2026-12-03-live-check.md): the
/// user's choices, parsed from the flat string config (`config.json` for the
/// CLI and probes, the Keychain overlay in the app), as `CoverSettings` is.
///
/// Stored keys, all snake_case strings:
/// `live_check` (strict `"true"` opt-in), `live_check_host`, `live_check_project`,
/// `live_check_provider`, `live_check_model`, `live_check_ssh_options`,
/// `live_check_context_file`, `live_check_window_seconds`,
/// `live_check_card_seconds`, `live_check_deadline_seconds`,
/// `live_check_prepare` and `live_check_background_transcription` (both
/// strict `"true"` opt-ins, like `live_check` itself: absent = off, so a user
/// who turned Check that on before they existed is never opted in by an
/// update; turning Check that on in Settings writes `"true"` for both,
/// ``turnedOnValues``, with their switches and captions in view).
public struct LiveCheckSettings: Sendable, Equatable {
    /// Off by default: the feature sends meeting speech to ElevenLabs and to
    /// the user's own machine, so turning it on is the opt-in.
    public var enabled: Bool
    /// An ssh destination: an alias from `~/.ssh/config` or `user@host`.
    public var host: String
    /// The T3 Code project id the threads start in.
    public var project: String
    /// T3 provider instance id; empty = the project's default model (then `model` is ignored too).
    public var provider: String
    /// T3 model slug; empty = the provider's default for the project.
    public var model: String
    /// Extra ssh options, as typed (`-i ~/.ssh/key -o IdentityAgent=none`).
    public var sshOptions: String
    /// A Markdown file whose text goes into the first message; empty = none.
    public var contextFile: String
    /// Press-only: how far back a press transcribes (seconds): the last
    /// this-many seconds, minus what an earlier press sent. With background
    /// transcription it sets how much audio the ring keeps (``tailSeconds``,
    /// at least ``LiveCheckChunking/maximumSpanSeconds``): a press
    /// transcribes whatever the background has not reached, as far back as
    /// the ring holds, and only audio the ring lost meanwhile is a gap.
    public var windowSeconds: Int
    /// Seconds an answer stays on screen; 0 = until closed.
    public var cardSeconds: Int
    /// Seconds a whole request may take before the card offers Retry.
    public var deadlineSeconds: Int
    /// Start the meeting's T3 thread when the recording starts (design §11):
    /// one thread per recorded meeting, so the first press is a quick send.
    /// Opt-in, and only while a press could happen (``readyForPresses(hasScribeKey:hotkey:)``).
    public var prepare: Bool
    /// Transcribe the meeting in closed chunks while it records (design
    /// §11): the thread gets the whole meeting, and a press waits only for
    /// the minutes since the last chunk. Sends the audio to ElevenLabs all
    /// along, not only on a press: opt-in, and only while a press could
    /// happen (``readyForPresses(hasScribeKey:hotkey:)``).
    public var backgroundTranscription: Bool

    public static let defaultWindowSeconds = 300
    public static let windowRange = 30...900
    /// The agent is asked to answer within about 90 s (`LiveCheckPrompt.answerSeconds`):
    /// this leaves room for t3's start-up (≈ 2 s), the run's own overhead and the reply.
    public static let defaultDeadlineSeconds = 180
    public static let deadlineRange = 20...600
    public static let cardChoices = [0, 60, 120, 300]

    public init(
        enabled: Bool = false,
        host: String = "",
        project: String = "",
        provider: String = "",
        model: String = "",
        sshOptions: String = "",
        contextFile: String = "",
        windowSeconds: Int = LiveCheckSettings.defaultWindowSeconds,
        cardSeconds: Int = 0,
        deadlineSeconds: Int = LiveCheckSettings.defaultDeadlineSeconds,
        prepare: Bool = false,
        backgroundTranscription: Bool = false
    ) {
        self.enabled = enabled
        self.host = host
        self.project = project
        self.provider = provider
        self.model = model
        self.sshOptions = sshOptions
        self.contextFile = contextFile
        self.windowSeconds = windowSeconds
        self.cardSeconds = cardSeconds
        self.deadlineSeconds = deadlineSeconds
        self.prepare = prepare
        self.backgroundTranscription = backgroundTranscription
    }

    /// The stored key names, in one place for the app's Keychain overlay.
    public enum Key {
        public static let enabled = "live_check"
        public static let host = "live_check_host"
        public static let project = "live_check_project"
        public static let provider = "live_check_provider"
        public static let model = "live_check_model"
        public static let sshOptions = "live_check_ssh_options"
        public static let contextFile = "live_check_context_file"
        public static let windowSeconds = "live_check_window_seconds"
        public static let cardSeconds = "live_check_card_seconds"
        public static let deadlineSeconds = "live_check_deadline_seconds"
        public static let prepare = "live_check_prepare"
        public static let backgroundTranscription = "live_check_background_transcription"
        public static let all = [
            enabled, host, project, provider, model, sshOptions, contextFile,
            windowSeconds, cardSeconds, deadlineSeconds, prepare, backgroundTranscription,
        ]
    }

    /// Parses the flat config. Strings are trimmed; numbers out of range are
    /// clamped, unparsable ones fall back to the default.
    public static func load(config: [String: String]) -> LiveCheckSettings {
        func text(_ key: String) -> String {
            (config[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func number(_ key: String, default value: Int, range: ClosedRange<Int>) -> Int {
            guard let parsed = Int(text(key)) else { return value }
            return min(max(parsed, range.lowerBound), range.upperBound)
        }
        var card = Int(text(Key.cardSeconds)) ?? 0
        if card < 0 { card = 0 }
        return LiveCheckSettings(
            enabled: text(Key.enabled) == "true",
            host: text(Key.host),
            project: text(Key.project),
            provider: text(Key.provider),
            model: text(Key.model),
            sshOptions: text(Key.sshOptions),
            contextFile: text(Key.contextFile),
            windowSeconds: number(Key.windowSeconds, default: defaultWindowSeconds, range: windowRange),
            cardSeconds: card,
            deadlineSeconds: number(Key.deadlineSeconds, default: defaultDeadlineSeconds, range: deadlineRange),
            // Opt-in: an absent key (a user who turned Check that on before
            // these existed) is off.
            prepare: text(Key.prepare) == "true",
            backgroundTranscription: text(Key.backgroundTranscription) == "true"
        )
    }

    /// What turning Check that on in Settings writes: the feature, and both
    /// of its §11 switches on, shown with their captions right under it, where
    /// the user can switch either off. Switching one off writes `"false"`.
    public static let turnedOnValues: [String: String] = [
        Key.enabled: "true", Key.prepare: "true", Key.backgroundTranscription: "true",
    ]

    /// Whether a press could happen now (design §11): the feature on, the
    /// host and project valid, an ElevenLabs key, and the hotkey held (set,
    /// not the recording shortcut's, a meeting recording). The background
    /// and the preparation run only then, checked before every chunk and
    /// before the preparation starts: no audio goes to ElevenLabs and no
    /// agent runs for a meeting where nobody could press.
    public func readyForPresses(hasScribeKey: Bool, hotkey: LiveCheckHotkey.State) -> Bool {
        enabled && configurationProblem == nil && hasScribeKey && hotkey == .on
    }

    /// These settings as the flat config they load from.
    public var config: [String: String] {
        [
            Key.enabled: enabled ? "true" : "false",
            Key.host: host, Key.project: project, Key.provider: provider, Key.model: model,
            Key.sshOptions: sshOptions, Key.contextFile: contextFile,
            Key.windowSeconds: String(windowSeconds), Key.cardSeconds: String(cardSeconds),
            Key.deadlineSeconds: String(deadlineSeconds),
            Key.prepare: prepare ? "true" : "false",
            Key.backgroundTranscription: backgroundTranscription ? "true" : "false",
        ]
    }

    /// These settings with `values` (the app's Keychain entries) on top: a
    /// non-empty value there wins. An empty one is unset, as in every other
    /// Settings section (the Keychain deletes a cleared field anyway), so
    /// clearing a field brings back the `config.json` value, which Settings
    /// then shows.
    public func overlaid(with values: [String: String]) -> LiveCheckSettings {
        let set = values.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return LiveCheckSettings.load(config: config.merging(set) { _, new in new })
    }

    /// What a meeting's T3 thread is bound to (design §3.1): the machine, the
    /// project, the model and how ssh reaches it. A change mid-meeting starts
    /// a new thread; the window, deadline, card time and context file are
    /// read afresh at every press instead.
    public struct Connection: Sendable, Hashable {
        public var host: String
        public var project: String
        public var provider: String
        public var model: String
        public var sshOptions: String
    }

    public var connection: Connection {
        Connection(host: host, project: project, provider: provider, model: model, sshOptions: sshOptions)
    }

    /// Seconds of each lane the capture keeps in memory: the window plus a
    /// margin for the overlap with the previous press or chunk and for the
    /// time the transcription takes to start. With background transcription
    /// the ring also holds the longest span one chunk catches up after
    /// Scribe failed (``LiveCheckChunking/maximumSpanSeconds``, 300 s), so at
    /// the defaults it is 360 s either way (≈ 11.5 MB a lane as 16-bit PCM).
    public var tailSeconds: Int {
        (backgroundTranscription ? max(windowSeconds, Int(LiveCheckChunking.maximumSpanSeconds)) : windowSeconds) + 60
    }

    /// What is missing before a press can reach T3, in the words the card and
    /// Settings show; nil when host and project are set and valid.
    public var configurationProblem: String? {
        if host.isEmpty { return "Set the SSH host in Settings → Meetings → Check that." }
        if project.isEmpty { return "Set the T3 project in Settings → Meetings → Check that." }
        if provider.isEmpty != model.isEmpty {
            return "Set both the T3 provider and the model, or leave both empty for the project's default."
        }
        do {
            _ = try LiveCheckValidation.host(host)
            _ = try LiveCheckValidation.project(project)
            if !provider.isEmpty {
                _ = try LiveCheckValidation.slug(provider, field: "provider")
                _ = try LiveCheckValidation.slug(model, field: "model")
            }
            _ = try LiveCheckValidation.sshOptions(sshOptions)
        } catch {
            return String(describing: error)
        }
        return nil
    }

    /// Off, ready, or on and missing what a press needs (design 2026-12-08
    /// §2): the hotkey is held, and the preparation and the background run,
    /// only when ready, so a half-set Check that says nothing during a
    /// meeting; Settings and the Overview say what it needs.
    public func readiness(hasScribeKey: Bool) -> FeatureReadiness {
        guard enabled else { return .off }
        switch (host.isEmpty, project.isEmpty) {
        case (true, true): return .needs("Needs an SSH host and a T3 project")
        case (true, false): return .needs("Needs an SSH host")
        case (false, true): return .needs("Needs a T3 project")
        case (false, false): break
        }
        if let problem = configurationProblem { return .needs("Needs a fix: \(problem)") }
        if !hasScribeKey { return .needs("Needs an ElevenLabs key") }
        return .ready
    }
}

/// The character sets everything user-supplied or model-supplied must fit
/// before it goes near the remote command line (design §3.6). The remote
/// string is parsed by the VM's LOGIN shell (fish there, bash or zsh
/// elsewhere) and then by `bash -c`, so every value travels as one
/// single-quoted word; these sets keep quotes, backslashes, `$`, spaces and
/// control characters out of it, which is what makes one quoting rule safe
/// in all of those shells.
public enum LiveCheckValidation {
    public struct Invalid: Error, Equatable, CustomStringConvertible, Sendable {
        public let field: String
        public let reason: String
        public var description: String { "The \(field) \(reason)" }
    }

    static let hostCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    static let idCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")
    static let projectCharacters = idCharacters.union("/")
    static let slugCharacters = idCharacters.union("/@+=")

    /// An ssh destination: an alias or a host name, optionally `user@`.
    public static func host(_ value: String) throws -> String {
        let field = "SSH host"
        try plain(value, field: field, maxLength: 253)
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(hostCharacters.contains) }) else {
            throw Invalid(field: field, reason: "may hold only letters, digits, “.”, “_”, “-” and one “@”.")
        }
        return value
    }

    /// A T3 project id (a UUID in practice) or a path inside the project.
    public static func project(_ value: String) throws -> String {
        try word(value, field: "T3 project", allowed: projectCharacters, maxLength: 256)
    }

    /// A T3 thread id, as `thread start` printed it (`mcp:<uuid>` in 0.1.11).
    public static func threadId(_ value: String) throws -> String {
        try word(value, field: "T3 thread id", allowed: idCharacters, maxLength: 128)
    }

    /// A provider instance id or a model slug.
    public static func slug(_ value: String, field: String) throws -> String {
        try word(value, field: "T3 \(field)", allowed: slugCharacters, maxLength: 128)
    }

    /// The thread's title: the meeting title is free text from the calendar,
    /// so it is CLEANED rather than refused: control characters, quotes and
    /// backslashes go, whitespace collapses, at most 80 characters.
    public static func title(_ value: String) -> String {
        var out = ""
        var lastWasSpace = false
        for scalar in value.unicodeScalars {
            if scalar == "'" || scalar == "\\" || scalar == "\"" || scalar == "`" { continue }
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace, !out.isEmpty { out.append(" ") }
                lastWasSpace = true
                continue
            }
            out.unicodeScalars.append(scalar)
            lastWasSpace = false
        }
        out = out.trimmingCharacters(in: .whitespaces)
        if out.count > titleLimit { out = String(out.prefix(titleLimit - 1)).trimmingCharacters(in: .whitespaces) + "…" }
        // Never read as a flag by t3's parser.
        while out.hasPrefix("-") { out.removeFirst() }
        return out
    }

    /// The longest thread title.
    public static let titleLimit = 80

    /// A meeting's thread title: `Kleoth: <name> yyyy-MM-dd HH:mm`, plus
    /// ` (n)` for the meeting's n-th thread. The name is cut to fit
    /// ``titleLimit``, never the date or the part: two meetings with one long
    /// recurring title never share a thread title.
    /// `prefix`: "Kleoth meeting: " for the after-meeting thread (design
    /// 2026-12-08 §5), so its lookup never finds Check that's own.
    public static func threadTitle(name: String, startedAt: Date, timeZone: TimeZone = .current, part: Int = 1,
                                   prefix: String = "Kleoth: ") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let suffix = " " + formatter.string(from: startedAt) + (part > 1 ? " (\(part))" : "")
        var cleaned = title(name)
        if cleaned.isEmpty { cleaned = "Meeting" }
        let room = titleLimit - prefix.count - suffix.count
        if cleaned.count > room {
            cleaned = String(cleaned.prefix(room - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return title(prefix + cleaned + suffix)
    }

    /// ssh flags that take the next word as their argument (`man ssh`).
    static let flagsWithArgument = Set("BbcDEeFIiJLlmOoPpQRSWw")

    /// The extra ssh options as argv words: split on whitespace, single or
    /// double quotes group words. They go to the LOCAL `/usr/bin/ssh` as
    /// arguments (no shell), placed before `--` and the host; a word that is
    /// neither an option nor an option's argument is refused, so nothing the
    /// user types can become the destination or the remote command.
    public static func sshOptions(_ value: String) throws -> [String] {
        let field = "extra SSH options"
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        for character in value {
            if character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\t" && $0 != "\n" }) {
                throw Invalid(field: field, reason: "contain a control character.")
            }
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
                inWord = true
                continue
            }
            if character.isWhitespace {
                if inWord { words.append(current) }
                current = ""
                inWord = false
                continue
            }
            current.append(character)
            inWord = true
        }
        if quote != nil { throw Invalid(field: field, reason: "have an unclosed quote.") }
        if inWord { words.append(current) }

        var expectsArgument = false
        for word in words {
            if expectsArgument {
                expectsArgument = false
                continue
            }
            guard word.hasPrefix("-"), word.count >= 2, word != "--" else {
                throw Invalid(field: field, reason: "must be ssh flags such as -i <file> or -o Name=value; “\(word)” is not one.")
            }
            // getopt's reading: `-i key` takes the next word, `-ikey` carries
            // it attached, `-4i key` is a boolean flag then `-i`.
            for (offset, flag) in word.dropFirst().enumerated() where flagsWithArgument.contains(flag) {
                expectsArgument = offset == word.count - 2
                break
            }
        }
        if expectsArgument { throw Invalid(field: field, reason: "end with a flag that needs a value.") }
        return words
    }

    // MARK: - Private

    private static func plain(_ value: String, field: String, maxLength: Int) throws {
        if value.isEmpty { throw Invalid(field: field, reason: "is empty.") }
        if value.count > maxLength { throw Invalid(field: field, reason: "is longer than \(maxLength) characters.") }
        if value.hasPrefix("-") { throw Invalid(field: field, reason: "must not start with “-”.") }
    }

    private static func word(_ value: String, field: String, allowed: Set<Character>, maxLength: Int) throws -> String {
        try plain(value, field: field, maxLength: maxLength)
        guard value.allSatisfy(allowed.contains) else {
            throw Invalid(field: field, reason: "may hold only letters, digits and “\(String(allowed.filter { !$0.isLetter && !$0.isNumber }.sorted()))”.")
        }
        return value
    }
}
