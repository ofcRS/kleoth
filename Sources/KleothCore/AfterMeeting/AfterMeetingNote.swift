import CryptoKit
import Foundation

/// Action C — one Markdown note per meeting in a notes folder (Obsidian or any
/// vault; design §7). Never writes over a file Kleoth did not write unchanged,
/// and a title can never name a file outside the folder.
public enum AfterMeetingNote {
    /// What one write came to, plus the record's new note fields.
    public struct Result: Sendable, Equatable {
        public var outcome: AfterMeetingOutcome
        public var noteFile: String?
        public var noteHash: String?
    }

    /// The longest file name before `.md`, in characters.
    public static let nameLimit = 150
    /// The highest ` (n)` tried before giving up.
    public static let maximumNumber = 99

    // MARK: - The note

    /// Front matter, then the summary as `summary.md` has it (TL;DR, Summary,
    /// Action Items as `- [ ]`, highlights), the transcript only when asked,
    /// and a link back to the meeting.
    public static func render(_ meeting: AfterMeetingMeeting, includeTranscript: Bool) -> String {
        var out = "---\n"
        out += "title: \(yamlString(meeting.title))\n"
        if !meeting.date.isEmpty { out += "date: \(yamlString(meeting.date, bare: true))\n" }
        if let started = meeting.startedAtText?.trimmingCharacters(in: .whitespacesAndNewlines), !started.isEmpty {
            out += "started: \(yamlString(started, bare: true))\n"
        }
        let people = meeting.participants.map { AfterMeetingText.line($0, limit: 200) }.filter { !$0.isEmpty }
        if !people.isEmpty {
            out += "participants:\n" + people.map { "  - \(yamlString($0))\n" }.joined()
        }
        out += "tags:\n  - kleoth\n  - meeting\n"
        out += "kleoth_meeting: \(yamlString(meeting.id))\n"
        out += "---\n\n"
        var metadata = meeting.metadata
        metadata.title = meeting.title
        out += MarkdownRenderer.render(
            summary: meeting.summary,
            transcript: meeting.transcript ?? Transcript(utterances: []),
            metadata: metadata,
            includeTranscript: includeTranscript && meeting.transcript != nil
        )
        out += "[Open in Kleoth](\(meeting.link))\n"
        return out
    }

    /// A YAML scalar: double-quoted with `\` and `"` escaped and control
    /// characters dropped; `bare` leaves a plain date or time unquoted when it
    /// holds only safe characters.
    static func yamlString(_ text: String, bare: Bool = false) -> String {
        let value = AfterMeetingText.line(text, limit: 500)
        if bare, !value.isEmpty, value.allSatisfy({ $0.isNumber || "-:+TZ.".contains($0) }) { return value }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: - The file name

    /// The pattern's tokens filled in (`{date}` yyyy-MM-dd, `{time}` HH-mm,
    /// `{title}`, `{id}`), made one safe path component, plus `.md`.
    public static func fileName(pattern: String, meeting: AfterMeetingMeeting, timeZone: TimeZone = .current) -> String {
        var time = ""
        if let started = meeting.startedAt {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = "HH-mm"
            time = formatter.string(from: started)
        }
        let filled = pattern
            .replacingOccurrences(of: "{date}", with: meeting.date)
            .replacingOccurrences(of: "{time}", with: time)
            .replacingOccurrences(of: "{title}", with: meeting.title)
            .replacingOccurrences(of: "{id}", with: meeting.id)
        var name = safeComponent(filled)
        if name.lowercased().hasSuffix(".md") { name = safeComponent(String(name.dropLast(3))) }
        if name.isEmpty { name = safeComponent(meeting.id) }
        if name.isEmpty { name = "Meeting" }
        return name + ".md"
    }

    /// Characters a note's name never holds: path separators, what Windows and
    /// cloud sync refuse, and what breaks an Obsidian link (`# ^ [ ] |`).
    static let unsafeCharacters = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]")

    /// One path component: a run of ``unsafeCharacters`` becomes `-` (` - `
    /// when a space touches it: "Plan: Q1 / Q2" → "Plan - Q1 - Q2"), control
    /// characters go, whitespace collapses, leading dots and spaces and
    /// trailing dots and spaces go, at most ``nameLimit`` characters.
    static func safeComponent(_ text: String) -> String {
        var out = ""
        var pendingSpace = false
        var inUnsafeRun = false
        var unsafeRunTouchesSpace = false
        func closeUnsafeRun(spaceAfter: Bool) {
            // Nothing at the very start; at the end the run is dropped (never closed).
            if !out.isEmpty { out += (unsafeRunTouchesSpace || spaceAfter) ? " - " : "-" }
            inUnsafeRun = false
            unsafeRunTouchesSpace = false
        }
        for scalar in text.unicodeScalars {
            let isSpace = CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar)
            if unsafeCharacters.contains(scalar) {
                if !inUnsafeRun {
                    inUnsafeRun = true
                    unsafeRunTouchesSpace = pendingSpace
                    pendingSpace = false
                }
                continue
            }
            if isSpace {
                if inUnsafeRun { unsafeRunTouchesSpace = true } else { pendingSpace = true }
                continue
            }
            if inUnsafeRun { closeUnsafeRun(spaceAfter: false) }
            if pendingSpace, !out.isEmpty, !out.hasSuffix(" ") { out += " " }
            pendingSpace = false
            out.unicodeScalars.append(scalar)
        }
        out = out.replacingOccurrences(of: "  ", with: " ")
        var trimmed = Substring(out)
        while let first = trimmed.first, first == "." || first == " " { trimmed.removeFirst() }
        while let last = trimmed.last, last == "." || last == " " { trimmed.removeLast() }
        var name = String(trimmed)
        if name.count > nameLimit {
            name = String(name.prefix(nameLimit))
            while let last = name.last, last == "." || last == " " { name.removeLast() }
        }
        return name
    }

    /// `"<base> (n).md"` for `"<base>.md"` or `"<base> (m).md"`.
    public static func numbered(_ fileName: String, _ number: Int) -> String {
        var base = fileName.lowercased().hasSuffix(".md") ? String(fileName.dropLast(3)) : fileName
        if let open = base.range(of: " (", options: .backwards), base.hasSuffix(")"),
           Int(base[open.upperBound..<base.index(before: base.endIndex)]) != nil {
            base = String(base[..<open.lowerBound])
        }
        return "\(base) (\(number)).md"
    }

    // MARK: - Writing

    /// Writes `meeting`'s note into `settings.notesFolderURL` (design §7):
    /// - the file this action wrote last (`previousFile`), while it still
    ///   hashes to `previousHash`, is rewritten in place (its name kept);
    /// - one the user edited is kept, and the note goes next to it as `… (n).md`;
    /// - otherwise the pattern's name, or the next free ` (n)` when it is taken.
    public static func write(
        _ meeting: AfterMeetingMeeting, settings: AfterMeetingSettings,
        previousFile: String?, previousHash: String?, timeZone: TimeZone = .current
    ) -> Result {
        guard let folder = settings.notesFolderURL else {
            return Result(outcome: .permanent("No notes folder is set: choose one in Settings → After a Meeting."))
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return Result(outcome: .transient("The notes folder isn't there: \(folder.path)"))
        }
        let data = Data(render(meeting, includeTranscript: settings.notesTranscript).utf8)
        let hash = sha256(data)

        if let previous = previousFile, isPlainName(previous), let previousHash {
            let url = folder.appendingPathComponent(previous)
            switch kind(at: url) {
            case .regular:
                guard let existing = try? Data(contentsOf: url) else { break }
                if sha256(existing) == previousHash {
                    if existing == data {
                        return Result(outcome: .done("Note up to date: \(previous)"), noteFile: previous, noteHash: hash)
                    }
                    do {
                        try replace(url, with: data, in: folder)
                        return Result(outcome: .done("Updated \(previous)"), noteFile: previous, noteHash: hash)
                    } catch {
                        return Result(outcome: .permanent("Couldn't write \(previous): \(error.localizedDescription)"))
                    }
                }
                // Edited since Kleoth wrote it: kept, and the note goes next to it.
                return create(data, hash: hash, in: folder, names: (2...maximumNumber).map { numbered(previous, $0) },
                              detail: { "Your edited note was kept; wrote \($0)" })
            case .missing, .other:
                break
            }
        }

        let name = fileName(pattern: settings.notesFileName, meeting: meeting, timeZone: timeZone)
        return create(data, hash: hash, in: folder, names: [name] + (2...maximumNumber).map { numbered(name, $0) },
                      detail: { "Wrote \($0)" })
    }

    // MARK: - Private

    private enum Kind { case missing, regular, other }

    /// What is at `url`, without following a link at its end.
    private static func kind(at url: URL) -> Kind {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return .missing }
        return (attributes[.type] as? FileAttributeType) == .typeRegular ? .regular : .other
    }

    /// The first of `names` that is free, created with `O_EXCL`.
    private static func create(_ data: Data, hash: String, in folder: URL, names: [String], detail: (String) -> String) -> Result {
        for name in names where isPlainName(name) {
            let url = folder.appendingPathComponent(name)
            guard url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { continue }
            guard kind(at: url) == .missing else { continue }
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return Result(outcome: .done(detail(name)), noteFile: name, noteHash: hash)
            } catch CocoaError.fileWriteFileExists {
                continue    // taken between the check and the write
            } catch {
                return Result(outcome: .permanent("Couldn't write \(name): \(error.localizedDescription)"))
            }
        }
        return Result(outcome: .permanent("Every name up to “\(names.last ?? "")” is taken in the notes folder."))
    }

    /// Replaces Kleoth's own unchanged note: a temporary file, then `rename`.
    private static func replace(_ url: URL, with data: Data, in folder: URL) throws {
        let temporary = folder.appendingPathComponent(".kleoth-note-\(UUID().uuidString).tmp")
        try data.write(to: temporary, options: .withoutOverwriting)
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)])
        }
    }

    /// One path component: no separator, not empty, no leading dot.
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.hasPrefix(".")
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
