import Foundation

/// `context/people/<slug>.md`, one file per person (design §2.2), written
/// deterministically from the meetings' `meta.json`: no model call, no
/// timestamp, so a rewrite with nothing new changes no byte. Kleoth's part
/// sits between its two marker lines and is replaced whole; everything
/// outside them is the user's and survives every rewrite. A file whose
/// markers are gone is left alone.
public struct PeopleDirectory: Sendable {
    public let files: PersonalContextFiles

    public init(files: PersonalContextFiles) { self.files = files }

    static let beginPrefix = "<!-- kleoth:begin"
    static let beginLine = "<!-- kleoth:begin · Kleoth rewrites everything down to the kleoth:end line from your meetings' calendar events. Write your own notes below that line: they are kept. -->"
    static let endLine = "<!-- kleoth:end -->"
    /// The meetings a file lists, newest first.
    public static let listLimit = 50
    public static let slugLimit = 80

    // MARK: - Identity

    /// The file name's stem: the address, else the name transliterated to
    /// Latin; lowercased, every run of other characters one `-`, at most
    /// `slugLimit` characters. A name with no Latin letter or digit left
    /// falls back to `person-<hash>`.
    public static func slug(for person: MeetingAttendee) -> String {
        let source = person.email ?? person.displayName ?? ""
        let latin = (source.applyingTransform(.toLatin, reverse: false) ?? source)
            .applyingTransform(.stripDiacritics, reverse: false) ?? source
        var slug = ""
        for scalar in latin.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty, slug.last != "-" {
                slug.append("-")
            }
        }
        while slug.last == "-" { slug.removeLast() }
        if slug.count > slugLimit {
            slug = String(slug.prefix(slugLimit))
            while slug.last == "-" { slug.removeLast() }
        }
        return slug.isEmpty ? "person-" + stableHash(source.lowercased()) : slug
    }

    /// FNV-1a, hex: the same on every run and every Mac (Swift's `hashValue` is seeded per process).
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }

    public func url(for person: MeetingAttendee) -> URL {
        files.peopleDirectory.appendingPathComponent(Self.slug(for: person) + ".md")
    }

    // MARK: - Reading

    /// The user's notes in a person's file: everything outside Kleoth's
    /// markers, comments out, the `## Notes` heading out; nil when empty.
    public func notes(for person: MeetingAttendee) -> String? {
        guard let text = try? String(contentsOf: url(for: person), encoding: .utf8) else { return nil }
        return Self.userNotes(in: text)
    }

    static func userNotes(in text: String) -> String? {
        var outside = text.replacingOccurrences(of: "\r\n", with: "\n")
        if let range = generatedRange(in: outside) { outside.removeSubrange(range) }
        let lines = PersonalContextFiles.withoutComments(outside).components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces).lowercased() != "## notes" }
        return PersonalContextPrompt.clean(lines.joined(separator: "\n"))
    }

    /// The range from the begin marker's line to the end of the end marker; nil without both.
    static func generatedRange(in text: String) -> Range<String.Index>? {
        guard let begin = text.range(of: beginPrefix) else { return nil }
        let lineStart = text[..<begin.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        guard let end = text.range(of: endLine, range: begin.upperBound..<text.endIndex) else { return nil }
        return lineStart..<end.upperBound
    }

    // MARK: - Writing

    /// Kleoth's part of a person's file: their name, address, the meetings
    /// together (newest first) and the last of them.
    public func generated(for person: MeetingAttendee, meetings: [ContextMeeting]) -> String {
        let name = person.displayName ?? person.email ?? "Someone"
        let together = ContextMeetingScan.sortedNewestFirst(meetings)
        var lines = [Self.beginLine, "# \(LiveCheckPrompt.singleLine(name))", ""]
        if let email = person.email { lines.append("- E-mail: \(email)") }
        lines.append("- Meetings together: \(together.count)")
        if let last = together.first { lines.append("- Last met: \(last.day) · \(LiveCheckPrompt.singleLine(last.title))") }
        if !together.isEmpty {
            lines += ["", "## Meetings together", ""]
            for meeting in together.prefix(Self.listLimit) {
                lines.append("- \(meeting.day) · \(LiveCheckPrompt.singleLine(meeting.title)) · \(files.relativePath(meeting.folder))")
            }
            if together.count > Self.listLimit { lines.append("- … and \(together.count - Self.listLimit) earlier") }
        }
        lines.append(Self.endLine)
        return lines.joined(separator: "\n")
    }

    /// A new file: Kleoth's part, then the user's section.
    static func newFile(generated: String, name: String) -> String {
        generated + "\n\n## Notes\n\n<!-- Your notes about \(LiveCheckPrompt.singleLine(name)). Kleoth never changes anything below the kleoth:end line. With personal context on, the first 300 characters go to your summary provider when this person is in a meeting. -->\n"
    }

    /// `existing` with Kleoth's part replaced by `generated`; a new file when
    /// there is none; nil when the markers are gone (the file is the user's now).
    static func merged(existing: String?, generated: String, name: String) -> String? {
        guard let existing else { return newFile(generated: generated, name: name) }
        guard let range = generatedRange(in: existing) else { return nil }
        var text = existing
        text.replaceSubrange(range, with: generated)
        return text
    }

    /// Rewrites the files of `people` from `scan` (only meetings of at most
    /// `ContextMeeting.largeMeeting` other people count). A meeting too large
    /// writes nothing. Returns the files written; an unwritable folder writes none.
    @discardableResult
    public func update(people: [MeetingAttendee], scan: [ContextMeeting]) -> [URL] {
        guard !people.isEmpty, people.count <= ContextMeeting.largeMeeting else { return [] }
        let counted = scan.filter { !$0.isLarge }
        var written: [URL] = []
        for person in people where person.displayName != nil {
            if let url = write(person, meetings: counted.filter { $0.has(person) }) { written.append(url) }
        }
        return written
    }

    /// Every person of every meeting (the backfill: `kleoth context people`,
    /// Settings' Rebuild). People are merged by address, or by name when either
    /// side has none; the newest meeting's spelling of the name wins.
    @discardableResult
    public func rebuildAll(scan: [ContextMeeting]) -> [URL] {
        let counted = ContextMeetingScan.sortedNewestFirst(scan.filter { !$0.isLarge })
        var everyone: [MeetingAttendee] = []
        for meeting in counted {
            for person in meeting.people where person.displayName != nil {
                if let index = everyone.firstIndex(where: { $0.isSamePerson(as: person) }) {
                    if everyone[index].email == nil, let email = person.email { everyone[index].email = email }
                } else {
                    everyone.append(person)
                }
            }
        }
        return everyone.compactMap { person in write(person, meetings: counted.filter { $0.has(person) }) }
    }

    /// Writes one file when its content changes; nil when nothing was written.
    private func write(_ person: MeetingAttendee, meetings: [ContextMeeting]) -> URL? {
        let url = url(for: person)
        let existing = try? String(contentsOf: url, encoding: .utf8)
        let name = person.displayName ?? person.email ?? "Someone"
        guard let text = Self.merged(existing: existing, generated: generated(for: person, meetings: meetings), name: name),
              text != existing else { return nil }
        do {
            try FileManager.default.createDirectory(at: files.peopleDirectory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
