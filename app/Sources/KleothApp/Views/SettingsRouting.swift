import Combine
import KleothCore
import SwiftUI

/// The ids of the Settings sections the Overview's buttons go to (design
/// 2026-12-08 §6): each section carries one with `.id(_:)`, and
/// `SettingsView` scrolls to it once its page shows.
enum SettingsAnchor {
    static func afterMeeting(_ action: AfterMeetingAction) -> String { "afterMeeting.\(action.rawValue)" }
    static let transcription = "meetings.transcription"
    static let summaries = "accounts.provider"
    static let elevenLabs = "accounts.credentials"
    static let liveCheck = "meetings.liveCheck"
    static let aiApps = "aiApps.list"
}

/// Where Settings should go next: a page and, on it, a section. Set by the
/// Overview's buttons, consumed by `SettingsView` (which switches the page,
/// then scrolls once the page's form is there).
@MainActor
final class SettingsRouting: ObservableObject {
    static let shared = SettingsRouting()

    struct Request: Equatable {
        var page: SettingsPage
        var anchor: String?
        /// Bumped per request: the same place twice still scrolls.
        var serial: Int
    }

    @Published private(set) var request: Request?
    /// A sheet with unsaved fields is open: requests wait until it closes.
    @Published var sheetIsOpen = false
    private var serial = 0
    /// The last request followed: each is followed once, so a later page
    /// switch by hand (or the window reopened) never goes back to it.
    private var handled = 0

    private init() {}

    func go(to page: SettingsPage, anchor: String? = nil) {
        serial += 1
        request = Request(page: page, anchor: anchor, serial: serial)
    }

    /// The request not followed yet, if any; none while a sheet is open.
    var pending: Request? {
        guard !sheetIsOpen, let request, request.serial > handled else { return nil }
        return request
    }

    func markHandled(_ request: Request) {
        handled = max(handled, request.serial)
    }
}
