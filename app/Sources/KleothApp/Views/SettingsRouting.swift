import Combine
import KleothCore
import SwiftUI

/// Where Settings should go next: a page and, on it, a section. Set by the
/// Overview's buttons, a meeting without an AI and the pill; consumed by
/// `SettingsView` (which switches the page, then scrolls to the section whose
/// `.id(_:)` is the anchor, once the page's form is there). And the one sheet
/// Settings has open.
@MainActor
final class SettingsRouting: ObservableObject {
    static let shared = SettingsRouting()

    struct Request: Equatable {
        var page: SettingsPage
        var anchor: SettingsAnchor?
        /// Bumped per request: the same place twice still scrolls.
        var serial: Int
    }

    @Published private(set) var request: Request?
    /// The sheet asked for, from the click on. `SettingsView` shows it.
    @Published var sheet: Sheet?
    /// Its fields are not saved yet: requests wait until it closes.
    var sheetIsOpen: Bool { sheet != nil }
    /// How often Settings was closed: what a click started must not open a
    /// sheet at the next opening.
    private(set) var closings = 0
    private var serial = 0
    /// The last request followed: each is followed once, so a later page
    /// switch by hand (or the window reopened) never goes back to it.
    private var handled = 0

    private init() {}

    struct Sheet: Identifiable {
        let id = UUID()
        let content: AnyView
    }

    /// Opens a sheet over Settings. The pages open theirs only this way, never
    /// with `.sheet`: macOS 26 crashes when the view that opened a sheet goes
    /// away while the sheet is still coming down, and a page can.
    func open(_ sheet: some View) {
        guard self.sheet == nil else { return }
        self.sheet = Sheet(content: AnyView(sheet))
    }

    func windowClosed() {
        closings += 1
        sheet = nil
    }

    func go(to page: SettingsPage, anchor: SettingsAnchor? = nil) {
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
