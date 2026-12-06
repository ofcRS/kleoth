import Foundation

/// Where personal context lives (design §2.2): `<output folder>/context/`,
/// next to the meetings, so the app, the CLI and a demo launch's own folder
/// each read their own. Plain files the user owns and edits.
public struct PersonalContextFiles: Sendable {
    /// The meetings' folder (`Settings.outputDir`).
    public let outputDir: URL

    public init(outputDir: URL) { self.outputDir = outputDir }

    public var directory: URL { outputDir.appendingPathComponent("context", isDirectory: true) }
    public var profileURL: URL { directory.appendingPathComponent("me.md") }
    public var peopleDirectory: URL { directory.appendingPathComponent("people", isDirectory: true) }

    /// The folder's name inside the output folder: the meeting scan skips it.
    public static let folderName = "context"
    /// A meeting's record of what its summary was sent.
    public static let recordFileName = "context.json"

    /// `url` relative to the output folder (`context/me.md`, `meeting-…`), as
    /// `context.json` names its sources; the last component when it is elsewhere.
    public func relativePath(_ url: URL) -> String {
        let base = outputDir.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(base.count + 1))
    }

    // MARK: - Profile

    /// What a new `me.md` holds: headings and comments only, so it sends
    /// nothing until the user writes something.
    public static let profileTemplate = """
    <!--
    Your profile for Kleoth's meeting summaries. With "Use personal context in summaries"
    on, what you write here goes to your summary provider with each meeting's summary
    (at most 2,000 characters). Text inside comment marks like these is never sent.
    Write in any language; the summary stays in the meeting's language.
    -->

    # About me

    <!-- Your name as people say it, your role and your company. -->

    ## Projects

    <!-- One line each: the name, and what it is. -->

    ## Words we use

    <!-- Terms, codenames and abbreviations, with what they mean. -->

    ## How I want summaries

    <!-- For example: "Keep the TL;DR to two sentences." "In action items, call me <your first name>." -->

    """

    /// Creates `me.md` from the template when there is none; never overwrites.
    /// Returns whether it created one.
    @discardableResult
    public func createProfileIfMissing() throws -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: profileURL.path) else { return false }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(Self.profileTemplate.utf8).write(to: profileURL, options: .withoutOverwriting)
        return true
    }

    /// `me.md` as it is sent (`profileText`), nil when missing, unreadable or empty.
    public func readProfile() -> String? {
        guard let raw = try? String(contentsOf: profileURL, encoding: .utf8) else { return nil }
        return Self.profileText(raw)
    }

    /// A profile file as it is sent: `<!-- … -->` comments out, trailing
    /// spaces trimmed, runs of blank lines made one, trimmed. Nil when nothing
    /// but headings is left (the template alone sends nothing).
    public static func profileText(_ raw: String) -> String? {
        let text = withoutComments(raw.replacingOccurrences(of: "\r\n", with: "\n"))
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            var trimmed = line
            while trimmed.last?.isWhitespace == true { trimmed.removeLast() }
            if trimmed.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(trimmed)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        let content = lines.filter { !$0.isEmpty && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        guard !content.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    /// `text` without its `<!-- … -->` comments; an unclosed one runs to the end.
    static func withoutComments(_ text: String) -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.range(of: "<!--") {
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].range(of: "-->") else { return out }
            rest = rest[close.upperBound...]
        }
        return out + rest
    }
}
