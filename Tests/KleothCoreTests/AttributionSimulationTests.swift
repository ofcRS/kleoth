import Foundation
import Testing
@testable import KleothCore

/// Who said what, over 7,168 synthetic meetings: how many words land on the
/// wrong side. Prints a table and fails nothing; run it before and after a
/// change to ``ChannelAttribution``, ``LaneLevels`` or ``LeakModel``. Not part
/// of a normal run: it needs a folder with two voices, `a.wav` (the user) and
/// `b.wav` (the remote), mono 32-bit float at 16 kHz, some minutes each.
/// The numbers depend on the voices: compare runs with the same two.
///
///     say -v <voice> -f <text> -o a.wav --file-format=WAVE --data-format=LEF32@16000
///     KLEOTH_ATTRIBUTION_VOICES=<folder> swift test -c release -Xswiftc -enable-testing --filter AttributionSimulationTests
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KLEOTH_ATTRIBUTION_VOICES"] != nil))
struct AttributionSimulationTests {
    /// The same meetings on every run.
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private enum Microphone: CustomStringConvertible {
        case whole
        /// None for this share of the meeting, from its first third on.
        case missing(Double)
        /// Muted for this share at the start, but for the user's turns.
        case mutedAtFirst(Double)
        /// Muted between the user's turns, each time with this chance.
        case mutedBetween(Double)

        var description: String {
            switch self {
            case .whole: "whole"
            case .missing(let share): "missing for \(share)"
            case .mutedAtFirst(let share): "muted at first for \(share)"
            case .mutedBetween(let chance): "muted between turns, \(chance)"
            }
        }
    }

    private struct Meeting {
        var minutes: Double
        /// The user's share of the talking.
        var share: Double
        /// The microphone's hiss, in dB.
        var hiss: Double
        /// Every fourth of the user's turns is this much quieter.
        var quietDrop: Double
        /// Words Scribe puts into the other side's cluster.
        var mixed: Double
        /// The remote in the microphone, in dB; nil = headphones.
        var bleed: Double?
        var microphone: Microphone
    }

    private static let hop = 0.05

    /// Power per hop of a voice, its loudest second at 0 dB.
    private static func voice(_ name: String) throws -> [Float] {
        let folder = try #require(ProcessInfo.processInfo.environment["KLEOTH_ATTRIBUTION_VOICES"])
        let data = try Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(name))
        let start = try #require(data.range(of: Data("data".utf8))).upperBound + 4
        let samples = data[start...].withUnsafeBytes { raw in
            (0..<(raw.count / 4)).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
        }
        let energy = stride(from: 0, through: samples.count - 800, by: 800).map { from in
            samples[from..<(from + 800)].reduce(0) { $0 + $1 * $1 } / 800
        }
        let top = energy.sorted()[energy.count - 20]
        return energy.map { $0 / top }
    }

    private static func power(_ db: Double) -> Float { Float(pow(10, db / 10)) }

    /// The share of words on the wrong side, in percent.
    private static func wrongWords(_ meeting: Meeting, user: [Float], remote: [Float], seed: UInt64) -> Double {
        var random = Random(state: seed)
        let count = Int(meeting.minutes * 60 / hop)
        var mic = [Float](repeating: 0, count: count), system = mic
        var userTurns: [Range<Int>] = [], words: [ScribeWord] = [], isUsers: [Bool] = []
        var userHop = Int.random(in: 0..<user.count, using: &random), remoteHop = Int.random(in: 0..<remote.count, using: &random)
        var start = Int(4 / hop), turn = 0
        while start < count - 400 {
            let isUser = turn % 2 == 1
            turn += 1
            let share = isUser ? meeting.share : 1 - meeting.share
            let end = min(count - 100, start + Int(Double.random(in: 4...24, using: &random) * 2 * share / hop) + 10)
            let isQuiet = isUser && turn % 8 == 2
            var speech = [Bool](repeating: false, count: end - start)
            for i in start..<end {
                if isUser {
                    let value = user[userHop % user.count]
                    userHop += 1
                    mic[i] = value * power(-20 - (isQuiet ? meeting.quietDrop : 0))
                    speech[i - start] = value > 0.003
                } else {
                    let value = remote[remoteHop % remote.count]
                    remoteHop += 1
                    system[i] = value * power(-22)
                    speech[i - start] = value > 0.003
                }
            }
            if isUser { userTurns.append(start..<end) }
            var i = 0
            while i < speech.count {
                guard speech[i] else { i += 1; continue }
                var j = i
                while j < speech.count, speech[j], j - i < 6 { j += 1 }
                if j - i >= 2 {
                    let isInUsersCluster = (Double.random(in: 0...1, using: &random) < meeting.mixed) != isUser
                    let cluster = !isInUsersCluster ? "R" : isQuiet && meeting.quietDrop > 0 ? "Q" : "U"
                    words.append(ScribeWord(
                        text: "w", start: Double(start + i) * hop, end: Double(start + j) * hop, type: "word", speakerId: cluster))
                    isUsers.append(isUser)
                }
                i = j
            }
            start = end + Int(Double.random(in: 0.2...1.2, using: &random) / hop)
        }

        for i in 0..<count {
            mic[i] += power(meeting.hiss) * Float.random(in: 0.7...1.4, using: &random)
            if let bleed = meeting.bleed, i >= 3 {
                mic[i] += (system[i - 3] * power(bleed) + system[i - 2] * power(bleed - 3)) * power(Double.random(in: -4...4, using: &random))
            }
        }
        for i in 0..<count { system[i] += power(-95) }

        switch meeting.microphone {
        case .whole: break
        case .missing(let share):
            for i in (count / 3)..<(count / 3 + Int(Double(count) * share)) { mic[i] = 0 }
        case .mutedAtFirst(let share):
            for i in 0..<Int(Double(count) * share) where !userTurns.contains(where: { $0.contains(i) }) { mic[i] = 0 }
        case .mutedBetween(let chance):
            var isMuted = [Bool](repeating: true, count: count)
            let lead = Int(0.5 / hop)
            var open: Int?
            for (index, range) in userTurns.enumerated() {
                if Double.random(in: 0...1, using: &random) < chance || index == userTurns.count - 1 {
                    for i in max(0, (open ?? range.lowerBound) - lead)..<min(count, range.upperBound + lead) { isMuted[i] = false }
                    open = nil
                } else if open == nil {
                    open = range.lowerBound
                }
            }
            for i in 0..<count where isMuted[i] { mic[i] = 0 }
        }

        // Words the microphone never had are nobody's to judge.
        let kept = words.indices.filter { !isUsers[$0] || mic[Int(words[$0].start! / hop) + 1] > 0 }
        let result = ChannelAttribution.attribute(
            words: kept.map { words[$0] }, micEnergy: mic.map { sqrt($0) }, systemEnergy: system.map { sqrt($0) }, hopSeconds: hop
        ).words
        let wrong = zip(kept, result).count { ($1.speakerId == "speaker_0") != isUsers[$0] }
        return 100 * Double(wrong) / Double(max(1, kept.count))
    }

    @Test func wrongWordsBySituation() throws {
        let user = try Self.voice("a.wav"), remote = try Self.voice("b.wav")
        var results: [String: [Double]] = [:]
        var seed: UInt64 = 100
        for minutes in [8.0, 30] { for share in [0.04, 0.1, 0.3, 0.6] { for hiss in [-75.0, -65, -58, -50] {
            for quietDrop in [0.0, 15] { for mixed in [0.0, 0.15] { for bleed in [nil, -15.0, -25, -35] as [Double?] { for _ in 0..<2 {
                for microphone in [
                    .whole, .missing(0.12), .missing(0.35), .mutedAtFirst(0.3), .mutedBetween(0.1), .mutedBetween(0.4), .mutedBetween(1),
                ] as [Microphone] {
                    seed += 1
                    let meeting = Meeting(
                        minutes: minutes, share: share, hiss: hiss, quietDrop: quietDrop, mixed: mixed, bleed: bleed, microphone: microphone)
                    let wrong = Self.wrongWords(meeting, user: user, remote: remote, seed: seed)
                    results["\(microphone)", default: []].append(wrong)
                    results["\(microphone), \(bleed.map { "speakers \(Int($0)) dB" } ?? "headphones")", default: []].append(wrong)
                }
            } } } }
        } } }
        for (name, wrong) in results.sorted(by: { $0.key < $1.key }) {
            let mean = String(format: "%.2f", wrong.reduce(0, +) / Double(wrong.count))
            print("\(name): \(wrong.count) meetings, \(mean) % wrong words, over 10 % in \(wrong.count { $0 > 10 })")
        }
    }
}
