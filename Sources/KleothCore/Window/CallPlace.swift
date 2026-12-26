import Foundation

/// Which call the window's page is about, and where the page goes when that call has ended. The window does what it is told and never
/// comes to the front for it.
public struct CallPlace: Sendable, Equatable {
    public struct Listed: Sendable, Equatable {
        public var id: String, path: String
        /// `path`: the folder's standardized one.
        public init(id: String, path: String) {
            self.id = id
            self.path = path
        }
    }

    public enum Event: Sendable, Equatable {
        /// The strip was clicked.
        case opened(String, isSaving: Bool)
        /// Stopped, being saved.
        case saving(String)
        /// Saved or failed, and the list was read. Nil: a stop that found nothing recording.
        case ended(String?, folderIsThere: Bool)
        case listChanged
        /// Two seconds after `ended`.
        case waited
        /// A meeting, a link or a found row.
        case picked
        case sectionChanged, filterChanged, renamed
        case windowClosed
    }

    public enum Step: Sendable, Equatable {
        case stay
        /// That meeting instead of the call.
        case open(String)
        /// What was there before the call page.
        case back
    }

    enum Phase: Sendable, Equatable { case recording, saving, looking, elsewhere }

    /// The folder's standardized path; nil: no call page.
    public private(set) var folder: String?
    private(set) var phase = Phase.recording

    public init() {}

    /// It has ended and isn't in the meetings folder: the page says where it is.
    public var isElsewhere: Bool { folder != nil && phase == .elsewhere }
    /// Whether to look again (`waited`) later.
    public var isLooking: Bool { folder != nil && phase == .looking }

    public mutating func on(_ event: Event, listed: @autoclosure () -> [Listed] = []) -> Step {
        switch event {
        case .opened(let folder, let isSaving):
            self.folder = folder
            phase = isSaving ? .saving : .recording
            return .stay
        case .saving(let folder):
            if folder == self.folder { phase = .saving }
            return .stay
        case .ended(nil, _):
            return phase == .recording ? leave() : .stay
        case .ended(let folder?, let folderIsThere):
            guard folder == self.folder else { return .stay }
            phase = .looking
            return find(in: listed()) ?? (folderIsThere ? .stay : leave())
        case .listChanged:
            guard phase == .looking || phase == .elsewhere else { return .stay }
            return find(in: listed()) ?? .stay
        case .waited:
            guard isLooking else { return .stay }
            if let found = find(in: listed()) { return found }
            phase = .elsewhere
            return .stay
        case .picked, .windowClosed:
            folder = nil
            return .stay
        case .sectionChanged, .filterChanged, .renamed:
            return .stay
        }
    }

    private mutating func leave() -> Step {
        guard folder != nil else { return .stay }
        folder = nil
        return .back
    }

    /// By path, then by the folder's name: the meeting can have been moved into another meetings folder.
    private mutating func find(in listed: [Listed]) -> Step? {
        guard let folder else { return nil }
        let name = (folder as NSString).lastPathComponent
        guard let meeting = listed.first(where: { $0.path == folder }) ?? listed.first(where: { ($0.path as NSString).lastPathComponent == name })
        else { return nil }
        self.folder = nil
        return .open(meeting.id)
    }
}
