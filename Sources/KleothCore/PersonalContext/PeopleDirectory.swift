import Foundation

/// `context/people/<slug>.md`, one file per person (design §2.2), written
/// deterministically from the meetings' `meta.json`: no model call, no
/// timestamp, so a rewrite with nothing new changes no byte. Kleoth's part
/// sits between its two marker LINES (whole lines only: a name or title can't
/// end it, and every `<!--`/`-->` Kleoth writes is broken up first) and is
/// replaced whole; everything outside them is the user's and survives every
/// rewrite. A file whose markers are gone sends no notes; the next rewrite
/// drops the lines Kleoth wrote there, puts the markers back on top, and keeps
/// everything else below them. A file whose `- E-mail:` line names someone
/// else is never written to and never read for notes.
public struct PeopleDirectory: Sendable {
    public let files: PersonalContextFiles

    public init(files: PersonalContextFiles) { self.files = files }

    static let beginPrefix = "<!-- kleoth:begin"
    static let beginLine = "<!-- kleoth:begin · Kleoth rewrites everything down to the kleoth:end line from your meetings' calendar events. Write your own notes below that line: they are kept. -->"
    static let endLine = "<!-- kleoth:end -->"
    static let emailPrefix = "- E-mail: "
    /// The meetings a file lists, newest first.
    public static let listLimit = 50
    public static let slugLimit = 80
    /// Hex digits of the identity hash in a file name.
    static let hashLength = 8

    // MARK: - Identity

    /// The file name's stem: the address, else the name transliterated to
    /// Latin; lowercased, every run of other characters one `-`; then `-` and
    /// a short stable hash of the person's whole identity
    /// (`MeetingAttendee.identityKey`), so two addresses or names that read
    /// alike ("j.smith@…", "j_smith@…") never share a file. At most
    /// `slugLimit` characters. A name with no Latin letter or digit left is
    /// `person-<hash>`.
    public static func slug(for person: MeetingAttendee) -> String {
        let source = person.email ?? person.displayName ?? ""
        let hash = shortHash(person.identityKey ?? source.lowercased())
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
        let room = slugLimit - hashLength - 1
        if slug.count > room {
            slug = String(slug.prefix(room))
            while slug.last == "-" { slug.removeLast() }
        }
        return (slug.isEmpty ? "person" : slug) + "-" + hash
    }

    /// FNV-1a, hex: the same on every run and every Mac (Swift's `hashValue` is seeded per process).
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }

    /// `stableHash`, zero-padded, its first `hashLength` digits.
    static func shortHash(_ text: String) -> String {
        let hex = stableHash(text)
        return String((String(repeating: "0", count: max(0, 16 - hex.count)) + hex).prefix(hashLength))
    }

    public func url(for person: MeetingAttendee) -> URL {
        files.peopleDirectory.appendingPathComponent(Self.slug(for: person) + ".md")
    }

    // MARK: - Reading

    /// The user's notes in a person's file: everything outside Kleoth's
    /// markers, comments out, the `## Notes` heading out; nil when empty, when
    /// the markers are gone (the file may still hold Kleoth's lines), and when
    /// the file names another address.
    public func notes(for person: MeetingAttendee) -> String? {
        guard let text = try? String(contentsOf: url(for: person), encoding: .utf8),
              Self.belongs(text, to: person) else { return nil }
        return Self.userNotes(in: text)
    }

    static func userNotes(in text: String) -> String? {
        var outside = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard let range = generatedRange(in: outside) else { return nil }
        outside.removeSubrange(range)
        let lines = PersonalContextFiles.withoutComments(outside).components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces).lowercased() != "## notes" }
        return PersonalContextPrompt.clean(lines.joined(separator: "\n"))
    }

    /// From the start of the first line that is a begin marker to the end of
    /// the first line after it that is exactly the end marker; nil without
    /// both. Whole lines only (whitespace around them aside).
    static func generatedRange(in text: String) -> Range<String.Index>? {
        var begin: String.Index?
        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[lineStart..<lineEnd].trimmingCharacters(in: .whitespacesAndNewlines)
            if begin == nil {
                if isBeginLine(line) { begin = lineStart }
            } else if line == endLine, let begin {
                return begin..<lineEnd
            }
            lineStart = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
        }
        return nil
    }

    static func isBeginLine(_ line: String) -> Bool { line.hasPrefix(beginPrefix) && line.hasSuffix("-->") }

    /// The address a file's `- E-mail:` line gives (Kleoth's part when it has
    /// markers, else the whole file), lowercased; nil without one.
    static func fileAddress(in text: String) -> String? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let scope = generatedRange(in: normalized).map { String(normalized[$0]) } ?? normalized
        for line in scope.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(emailPrefix) {
                return trimmed.dropFirst(emailPrefix.count).trimmingCharacters(in: .whitespaces).lowercased()
            }
        }
        return nil
    }

    /// The file is this person's: its `- E-mail:` line gives their address,
    /// or neither has one (review round item 5: checked before every merge).
    static func belongs(_ text: String, to person: MeetingAttendee) -> Bool {
        let own = person.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return fileAddress(in: text) == (own?.isEmpty == true ? nil : own)
    }

    // MARK: - Writing

    /// Text as Kleoth writes it into a file: one line, every `<!--` and `-->`
    /// broken up, so a name or title can neither end a comment nor pass for a marker.
    static func escaped(_ text: String) -> String {
        LiveCheckPrompt.singleLine(text)
            .replacingOccurrences(of: "<!--", with: "<!- -")
            .replacingOccurrences(of: "-->", with: "- ->")
    }

    /// Kleoth's part of a person's file: their name, address, the meetings
    /// together (newest first) and the last of them.
    public func generated(for person: MeetingAttendee, meetings: [ContextMeeting]) -> String {
        let name = person.displayName ?? person.email ?? "Someone"
        let together = ContextMeetingScan.sortedNewestFirst(meetings)
        var lines = [Self.beginLine, "# \(Self.escaped(name))", ""]
        if let email = person.email { lines.append(Self.emailPrefix + Self.escaped(email)) }
        lines.append("- Meetings together: \(together.count)")
        if let last = together.first { lines.append("- Last met: \(last.day) · \(Self.escaped(last.title))") }
        if !together.isEmpty {
            lines += ["", "## Meetings together", ""]
            for meeting in together.prefix(Self.listLimit) {
                lines.append("- \(meeting.day) · \(Self.escaped(meeting.title)) · \(files.relativePath(meeting.folder))")
            }
            if together.count > Self.listLimit { lines.append("- … and \(together.count - Self.listLimit) earlier") }
        }
        lines.append(Self.endLine)
        return lines.joined(separator: "\n")
    }

    /// A new file: Kleoth's part, then the user's section.
    static func newFile(generated: String, name: String) -> String {
        generated + "\n\n## Notes\n\n<!-- Your notes about \(escaped(name)). Kleoth never changes anything below the kleoth:end line. With personal context on, the first 300 characters go to your summary provider when this person is in a meeting (e-mail addresses, link passwords and passcode lines are removed first). -->\n"
    }

    /// `existing` with Kleoth's part replaced by `generated`; a new file when
    /// there is none. Markers gone: the lines Kleoth wrote are dropped
    /// (`withoutKleothLines`), `generated` goes on top and the rest stays
    /// below it.
    static func merged(existing: String?, generated: String, name: String) -> String? {
        guard let existing else { return newFile(generated: generated, name: name) }
        let text = existing.replacingOccurrences(of: "\r\n", with: "\n")
        if let range = generatedRange(in: text) {
            var merged = text
            merged.replaceSubrange(range, with: generated)
            return merged
        }
        guard let rest = PersonalContextPrompt.clean(withoutKleothLines(text, name: name)) else {
            return newFile(generated: generated, name: name)
        }
        return generated + "\n\n" + rest + "\n"
    }

    /// A file without its markers, minus every line in a form only Kleoth
    /// writes: a stray marker, the `# name` heading Kleoth gives this person
    /// (the first one), the `- E-mail:`, `- Meetings together:`, `- Last met:`
    /// lines, the `## Meetings together` heading and its `- day · title ·
    /// folder` list. Anything else stays, the user's own heading included.
    static func withoutKleothLines(_ text: String, name: String) -> String {
        let heading = "# " + escaped(name)
        var headingSeen = false
        let kept = text.components(separatedBy: "\n").filter { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if isBeginLine(line) || line == endLine { return false }
            if !headingSeen, line == heading { headingSeen = true; return false }
            if line.hasPrefix(emailPrefix) || line.hasPrefix("- Last met: ") || line == "## Meetings together" { return false }
            if line.range(of: #"^- Meetings together: \d+$"#, options: .regularExpression) != nil { return false }
            if line.range(of: #"^- \d{4}-\d{2}-\d{2} · .* · \S+$"#, options: .regularExpression) != nil { return false }
            if line.range(of: #"^- … and \d+ earlier$"#, options: .regularExpression) != nil { return false }
            return true
        }
        // Runs of blank lines left behind: one.
        var out: [String] = []
        for line in kept where !(line.trimmingCharacters(in: .whitespaces).isEmpty && out.last?.isEmpty == true) {
            out.append(line.trimmingCharacters(in: .whitespaces).isEmpty ? "" : line)
        }
        return out.joined(separator: "\n")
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
    /// Settings' Rebuild), one file per `MeetingAttendee.identityKey` — the
    /// same rule `update` and the block use, so a person is counted once and
    /// in one file; the newest meeting's spelling of the name wins.
    @discardableResult
    public func rebuildAll(scan: [ContextMeeting]) -> [URL] {
        let counted = ContextMeetingScan.sortedNewestFirst(scan.filter { !$0.isLarge })
        var everyone: [MeetingAttendee] = []
        var seen = Set<String>()
        for meeting in counted {
            for person in meeting.people where person.displayName != nil {
                guard let key = person.identityKey, seen.insert(key).inserted else { continue }
                everyone.append(person)
            }
        }
        return everyone.compactMap { person in write(person, meetings: counted.filter { $0.has(person) }) }
    }

    /// Writes one file when its content changes and it is this person's
    /// (`belongs`); nil when nothing was written.
    private func write(_ person: MeetingAttendee, meetings: [ContextMeeting]) -> URL? {
        let url = url(for: person)
        let existing = try? String(contentsOf: url, encoding: .utf8)
        if let existing, !Self.belongs(existing, to: person) { return nil }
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
