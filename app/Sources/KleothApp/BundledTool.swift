import Foundation
import os

/// The `kleoth` tool inside the app (`Contents/Helpers/kleoth`), which AI
/// apps start for the meetings MCP server (meetings-MCP design §8, §10).
///
/// A Kleoth downloaded as a DMG arrives quarantined, every file in it. The
/// user approves the app when they first open it, but an AI app starting the
/// helper on its own is a separate launch of a quarantined, self-signed,
/// un-notarized program, which Gatekeeper refuses (`spctl` rejects the
/// helper of a quarantined copy). So at launch the running app, already
/// approved, takes the quarantine flag off that one file: only it, only when
/// the flag is there, logged. Sparkle's updates arrive without the flag.
enum BundledTool {
    private static let log = Logger(subsystem: "dev.kleoth", category: "MCP")
    static let quarantine = "com.apple.quarantine"

    /// The helper, when this build has it.
    static var url: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/kleoth")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Whether macOS runs the app from a randomized read-only copy (App
    /// Translocation: a quarantined app opened where it was downloaded). A
    /// path from there stops working after a relaunch, so Settings asks for
    /// the move to Applications first.
    static var isTranslocated: Bool {
        Bundle.main.bundleURL.path.contains("/AppTranslocation/")
    }

    /// Takes the quarantine flag off the helper if it has one.
    static func releaseQuarantine() {
        guard !isTranslocated, let url else { return }
        let path = url.path
        guard getxattr(path, quarantine, nil, 0, 0, XATTR_NOFOLLOW) >= 0 else { return } // no flag: nothing to do
        if removexattr(path, quarantine, XATTR_NOFOLLOW) == 0 {
            log.notice("Took the quarantine flag off the bundled kleoth tool")
        } else {
            let code = errno
            log.error("Could not take the quarantine flag off the bundled kleoth tool (errno \(code, privacy: .public))")
        }
    }
}
