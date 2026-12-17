import Foundation

/// What the rating row under each meeting's cover shows, kept between redraws
/// (covers looks and rating design §11). The page asks on every redraw, and a
/// meeting being transcribed redraws it often, so the state is read once per
/// cover off the main actor and answered from memory after that.
///
/// Three rules keep the row honest:
/// - What is kept belongs to one cover (its `created_at`): asked about another
///   cover, the cache shows nothing and reads again. So a cover drawn by
///   `kleoth illustrate` while the page is open never gets the old cover's
///   question.
/// - Every change made here (`invalidate`, `saved`) starts a new generation,
///   and a read started before it is thrown away when it lands.
/// - `refreshAll` (the app comes forward) reads again in the background and
///   keeps showing what it has until the read lands: the row is never torn
///   down under a comment being typed.
///
/// Pure: the caller starts each read it is handed and passes back what it
/// found, with the `created_at` of the cover it read.
public struct CoverRatingCache: Sendable {
    /// A read to start, and the ticket to hand back with its result.
    public struct Read: Sendable, Equatable {
        public let path: String
        let generation: Int
    }

    private struct Entry: Sendable {
        var state: CoverRatingState
        /// The `created_at` of the cover the state was read for; nil when the
        /// meeting had no `cover.json`.
        var cover: String?
        var stale = false
    }

    private var entries: [String: Entry] = [:]
    private var generations: [String: Int] = [:]
    /// The generation of the read in flight, per meeting.
    private var reading: [String: Int] = [:]

    public init() {}

    /// What to show for the meeting at `path`, whose `cover.json` now names
    /// `cover` (its `created_at`; nil without one), and the read to start, if
    /// one is needed.
    public mutating func show(_ path: String, cover: String?) -> (state: CoverRatingState, read: Read?) {
        if let entry = entries[path], entry.cover == cover {
            return (entry.state, entry.stale ? startRead(path) : nil)
        }
        if entries[path] != nil {
            // Another cover than the one read: a read in flight may have seen
            // either, so it is thrown away too.
            entries[path] = nil
            newGeneration(path)
        }
        return (.none, startRead(path))
    }

    /// A read's result: kept only when nothing changed the meeting since the
    /// read started. Returns whether it was kept.
    @discardableResult
    public mutating func finish(_ read: Read, state: CoverRatingState, cover: String?) -> Bool {
        guard generations[read.path, default: 0] == read.generation else { return false }
        reading[read.path] = nil
        entries[read.path] = Entry(state: state, cover: cover)
        return true
    }

    /// The app changed the cover (drawn, removed) or the meeting is gone:
    /// what is kept is dropped, and a read in flight is thrown away.
    public mutating func invalidate(_ path: String) {
        entries[path] = nil
        newGeneration(path)
    }

    /// The app came forward: every meeting is read again at its next ask, and
    /// shows what it has until then.
    public mutating func refreshAll() {
        for path in entries.keys { entries[path]?.stale = true }
    }

    /// A rating or a Not now was saved: shown at once while the row still
    /// shows that cover, and a read in flight (which may have missed the
    /// write) is thrown away.
    public mutating func saved(_ path: String, state: CoverRatingState) {
        guard let cover = state.record?.createdAt, entries[path]?.cover == cover else { return }
        newGeneration(path)
        entries[path] = Entry(state: state, cover: cover)
    }

    private mutating func startRead(_ path: String) -> Read? {
        let generation = generations[path, default: 0]
        guard reading[path] != generation else { return nil }
        reading[path] = generation
        return Read(path: path, generation: generation)
    }

    private mutating func newGeneration(_ path: String) {
        generations[path, default: 0] += 1
        reading[path] = nil
    }
}
