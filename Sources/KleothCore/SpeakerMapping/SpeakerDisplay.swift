import Foundation

/// How the app shows a speaker: a name to read and a slot for the colour. The
/// files, the CLI and MCP keep the ids.
public enum SpeakerDisplay {
    /// Which colour a speaker gets.
    public enum Slot: Sendable, Equatable {
        case you, them
        /// Never negative.
        case other(Int)
    }

    /// The name, or "Speaker 3" for `speaker_2` without one. Any other id is
    /// shown as it is.
    public static func name(id: String, name: String?) -> String {
        let id = trimmed(id)
        if let name = name.map(trimmed), !name.isEmpty, name != id { return name }
        let prefix = "speaker_"
        guard id.lowercased().hasPrefix(prefix), let number = number(in: id.dropFirst(prefix.count)), number < Int.max
        else { return id }
        return "Speaker \(number + 1)"
    }

    /// The id of the speaker a summary calls `name`: a name in the transcript,
    /// else an id in it. Case and outer spaces don't count.
    public static func id(named name: String, in transcript: Transcript?) -> String? {
        let key = trimmed(name).lowercased()
        guard !key.isEmpty, let utterances = transcript?.utterances else { return nil }
        let match = utterances.first { $0.speakerName.map { trimmed($0).lowercased() } == key }
            ?? utterances.first { trimmed($0.speakerId).lowercased() == key }
        return match?.speakerId
    }

    /// The same in every launch: You and Them by name or channel id, else the
    /// number at the id's end, else a fixed hash of the id.
    public static func slot(id: String, name: String?) -> Slot {
        let id = trimmed(id).lowercased()
        let name = name.map { trimmed($0).lowercased() }
        if name == "you" || id == "speaker_0" { return .you }
        if name == "them" || id == "speaker_1" { return .them }
        let digits = id.reversed().prefix { ("0"..."9").contains($0) }.reversed()
        if let number = number(in: String(digits)[...]) { return .other(number) }
        // 32-bit FNV-1a: Swift's own `hashValue` is seeded per launch.
        let hash = id.utf8.reduce(UInt32(0x811c_9dc5)) { ($0 ^ UInt32($1)) &* 0x0100_0193 }
        return .other(Int(hash & 0xFFF))
    }

    /// ASCII digits only; nil when there are none or too many.
    private static func number(in text: Substring) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return Int(text)
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
