import Foundation

/// Keeps the meeting's people out of a cover (covers looks and rating design
/// §3.4). The scene step is told never to name a participant; this checks it,
/// without asking a model, before anything reaches the image engine.
///
/// Whole words only, whatever the case, accents or possessive: "Annapurna" is
/// not Anna. A Cyrillic name is compared with its usual Latin spellings, and a
/// Latin one with a Cyrillic word, through one canonical spelling
/// (`canonical(_:)`). A name that is also an ordinary English word counts only
/// where the word would not have a capital.
public struct CoverNameGuard: Sendable, Equatable {
    /// What a name is replaced with in text that is kept but never drawn.
    public static let stand = "someone"

    private struct Name: Sendable, Hashable {
        /// Lower case, no accents, letters only.
        var folded: String
        var canonical: Set<String>
        var isCyrillic: Bool
    }

    private let names: Set<Name>

    public init(names: [String]) {
        self.names = Set(names.flatMap(Self.nameWords).map { word in
            let folded = Self.folded(word)
            return Name(folded: folded, canonical: Self.canonical(folded), isCyrillic: Self.isCyrillic(folded))
        })
    }

    /// Everyone the meeting's own files name: participants, the calendar's
    /// attendees and organizer, renamed speakers, owners and highlights.
    public init(meetingDir: URL) {
        self.init(names: Self.names(in: meetingDir))
    }

    public var isEmpty: Bool { names.isEmpty }

    // MARK: - Checking

    /// The names found in a piece of prose, as written there, each once.
    public func hits(in text: String) -> [String] {
        var seen = Set<String>()
        return ranges(in: text).map { String(text[$0]) }.filter { seen.insert($0).inserted }
    }

    /// Whether a word to be lettered into the picture is somebody's name. It
    /// has no sentence around it to tell a word from a name by, so here an
    /// ordinary word that is also a name counts.
    public func isHit(word: String) -> Bool {
        let folded = Self.folded(word)
        guard !folded.isEmpty else { return false }
        let canonical = Self.canonical(folded)
        return names.contains { $0.folded == folded || !$0.canonical.isDisjoint(with: canonical) }
    }

    /// `text` with every name replaced by "someone".
    public func redacted(_ text: String) -> String {
        var out = text
        for range in ranges(in: text).reversed() { out.replaceSubrange(range, with: Self.stand) }
        return out
    }

    private func ranges(in text: String) -> [Range<String.Index>] {
        guard !names.isEmpty else { return [] }
        return Self.words(in: text).filter { isHit($0, in: text) }
    }

    private func isHit(_ range: Range<String.Index>, in text: String) -> Bool {
        let word = text[range]
        let folded = Self.folded(String(word))
        guard folded.count > 1 else { return false }
        let canonical = Self.canonical(folded)
        // A capital in the middle of a sentence is how a name is written.
        let reads = word.first?.isUppercase == true && !Self.opensSentence(range.lowerBound, in: text)
        if reads || Self.isCyrillic(folded) {
            return names.contains { $0.folded == folded || !$0.canonical.isDisjoint(with: canonical) }
        }
        // Anywhere else an ordinary word is that word, and only the name's own
        // spelling counts (for a Cyrillic name: any Latin spelling of it).
        guard folded.count > 2, !Self.ordinaryWords.contains(folded) else { return false }
        return names.contains { $0.folded == folded || ($0.isCyrillic && !$0.canonical.isDisjoint(with: canonical)) }
    }

    // MARK: - Words

    /// Runs of letters, inner apostrophes included ("O’Brien"), without a
    /// possessive ending.
    static func words(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        var index = text.startIndex
        func close(_ end: String.Index) {
            guard let from = start else { return }
            start = nil
            var upper = end
            for ending in ["'s", "’s"] where text[from..<end].lowercased().hasSuffix(ending) {
                upper = text.index(end, offsetBy: -2)
            }
            if from < upper { ranges.append(from..<upper) }
        }
        while index < text.endIndex {
            let next = text.index(after: index)
            let character = text[index]
            if character.isLetter {
                if start == nil { start = index }
            } else if !(start != nil && "'’".contains(character) && next < text.endIndex && text[next].isLetter) {
                close(index)
            }
            index = next
        }
        close(text.endIndex)
        return ranges
    }

    private static func opensSentence(_ index: String.Index, in text: String) -> Bool {
        let before = text[..<index].last { !$0.isWhitespace && !"\"“”«»(‘".contains($0) }
        guard let before else { return true }
        return ".!?:…".contains(before)
    }

    // MARK: - Spelling

    static func folded(_ word: String) -> String {
        String(word.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                            locale: Locale(identifier: "en_US_POSIX")).filter(\.isLetter))
    }

    private static func isCyrillic(_ folded: String) -> Bool {
        folded.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    /// One spelling for the many a name has: Юлия, Yulia, Yuliya, Iuliia and
    /// Julia all become `iulia`; Александр and Alexander, `aleksander`. More
    /// than one for a Cyrillic word with е: it may be a ё, written without its
    /// dots or folded away, and that is spelled both ways (Petr, Pyotr).
    static func canonical(_ folded: String) -> Set<String> {
        guard isCyrillic(folded) else { return [canonicalLatin(folded)] }
        var spellings = [""]
        for letter in folded {
            let plain = cyrillic[letter] ?? String(letter)
            spellings = letter == "е" && spellings.count < 8
                ? spellings.flatMap { [$0 + plain, $0 + "io"] } : spellings.map { $0 + plain }
        }
        return Set(spellings.map(canonicalLatin))
    }

    private static func canonicalLatin(_ word: String) -> String {
        var text = word
        for (from, to) in [
            ("shch", "sh"), ("sch", "sh"), ("tch", "ch"), ("kh", "h"), ("ph", "f"), ("ck", "k"), ("tz", "ts"),
            ("x", "ks"), ("w", "v"),
        ] { text = text.replacingOccurrences(of: from, with: to) }
        var out = ""
        let letters = Array(text)
        for (index, letter) in letters.enumerated() {
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            var mapped = letter
            switch letter {
            case "c" where next != "h": mapped = next.map { "eiy".contains($0) } == true ? "s" : "k"
            // "Julia", "Nikolaj"; never "Jira", which is not Ira.
            case "j" where next != "i" && next != "y": mapped = "i"
            case "y": mapped = "i"
            default: break
            }
            if out.last != mapped { out.append(mapped) }
        }
        out = out.replacingOccurrences(of: "ie", with: "e")
        // Aleksandr, Petr → Aleksander, Peter.
        if out.count > 3, out.hasSuffix("r"), let before = out.dropLast().last, !"aeiou".contains(before) {
            out = out.dropLast() + "er"
        }
        return out
    }

    private static let cyrillic: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "ґ": "g", "д": "d", "е": "e", "ё": "e", "є": "e", "ж": "zh", "з": "z",
        "и": "i", "й": "i", "і": "i", "ї": "i", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r",
        "с": "s", "т": "t", "у": "u", "ў": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sh", "ъ": "",
        "ы": "i", "ь": "", "э": "e", "ю": "iu", "я": "ia",
    ]

    // MARK: - Who is a person

    /// The words of one entry that name a person: a display name without its
    /// company, or an address's local part; nothing for a label, a role, a
    /// group or a room.
    static func nameWords(_ entry: String) -> [String] {
        var text = entry
        if let at = text.firstIndex(of: "@"), at > text.startIndex, !text.contains(" ") {
            text = String(text[..<at])
        }
        text = text.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(\s[-–—·•@]\s|\||\s(at|from|из)\s).*$"#, with: "",
                                         options: [.regularExpression, .caseInsensitive])
        let words = words(in: text).map { String(text[$0]) }
        if words.contains(where: { groups.contains($0.lowercased()) }) { return [] }
        let capitalized = words.filter { $0.first?.isUppercase == true }
        return (capitalized.isEmpty ? words : capitalized)
            .filter { $0.count > 1 && !roles.contains($0.lowercased()) }
    }

    /// Reads the names out of `meta.json`, `speakers.json` and `summary.json`,
    /// each on its own and tolerantly: an unreadable file costs its own names.
    static func names(in meetingDir: URL) -> [String] {
        func object(_ name: String) -> [String: Any] {
            guard let data = MeetingFiles.read(meetingDir.appendingPathComponent(name), maxBytes: 16 << 20) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        func people(_ value: Any?) -> [String] {
            ((value as? [Any]) ?? [value].compactMap { $0 }).compactMap { $0 as? [String: Any] }
                .flatMap { [$0["name"] as? String, $0["email"] as? String].compactMap { $0 } }
        }
        let meta = object("meta.json"), summary = object("summary.json")
        let context = meta["context"] as? [String: Any] ?? [:]
        var names = (meta["participants"] as? [Any] ?? []).compactMap { $0 as? String }
        names += people(context["calendar_attendees"]) + people(context["calendar_organizer"])
        names += (object("speakers.json")["names"] as? [String: Any] ?? [:]).values.compactMap { $0 as? String }
        names += (summary["action_items"] as? [[String: Any]] ?? []).compactMap { $0["owner"] as? String }
        names += (summary["per_speaker_highlights"] as? [[String: Any]] ?? []).compactMap { $0["speaker"] as? String }
        return names
    }

    private static func set(_ words: String) -> Set<String> {
        Set(words.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// An entry with one of these is a group or a room, not a person.
    private static let groups = set("""
        team teams group room rooms everyone everybody all staff department board committee conference meeting crew squad
        participants attendees команда команды группа все всем отдел переговорка переговорная комната участники коллеги
        """)

    /// Labels, roles and particles that stand in or beside a name.
    private static let roles = set("""
        you me them they speaker unassigned unknown none nobody user host guest participant attendee organizer manager product
        project engineer developer designer design lead head chief officer director founder ceo cto coo cfo cpo cmo vp qa hr pm
        po intern analyst consultant recruiter interviewer interviewee candidate customer client agent assistant bot sales
        support marketing finance legal ops office admin info hello contact mail help noreply reply calendar booking backend
        frontend mobile web data infra platform docs security analytics content growth devops dr mr mrs ms miss prof sir jr sr
        phd the and von van de der den di da la le el al bin ibn вы ты он она они собеседник докладчик спикер ведущий ведущая
        участник участница менеджер разработчик дизайнер тимлид руководитель директор клиент заказчик кандидат интервьюер
        рекрутер аналитик тестировщик инженер неизвестно назначен назначено не
        """)

    /// English words that are also names, or are spelled like one. In a
    /// sentence they count only with a capital a word would not have.
    private static let ordinaryWords = set("""
        abbey ace alder amber angel apple april archer arrow ash aspen august aurora autumn baker bank banks barber barn
        baron basil bass bay beach bear beck bell berg berry bill bird birch bishop black blade bloom blossom blue bond
        booth bow bowl box branch brand brave bright brook brooks brown buck bud bull burn burns bush butcher butler camp
        cannon carol carpenter carter case cash castle chance chase cherry chip christian church clay cliff cloud coal cole
        constant cook cooper coral corn cotton court cove crane cross crow crown crystal dale daisy dash dawn day dean deer
        den diamond dick dove drake dub duke dune eagle earl ember emerald english faith falcon farmer fern field fields
        finch fir fire fisher flint flora flower forest ford forge fox frank free french frost gale garden gardener gate
        gates gem ginger glass glen gold golden good grace grant grave graves gray green grey grove guy hall hammer harbor
        hardy harper hart haven hawk hay hazel heath heather hill hills holly home honey hook hope horn house hunt hunter
        ion iris iron isle ivory ivy jack jade jasmine jasper jay jean jet jewel joker joy judge june juniper key kid king
        kit kitty knight lake lamb lance land lane lark laurel leaf levy lily lion little lock long love lucky lynx major
        man maple marble march marina mark marsh martin mason master max may maya mayor melody merry mill miller mills mint
        mist moon moor moss mould myrtle nick nickel noble north nova oak ocean olive opal page painter palm pan park parker
        pat pearl penny pepper pike pine piper plum pole pond pool poppy porter potter power price prince prior queen ray
        read red reed reef rich ridge ring river rivers rob robin rock rocky rod rose rosemary rowan ruby rush rust sable
        sage sailor sand sands sandy savage scarlet seal set shark sharp shaw shell shepherd shore short silver singer skip
        sky slate small smith snow sol son song south sparrow spear spring star starling steel stein stern stone storm
        strong sue summer sun swan swift tanner temple ten terra thorn tiger timber tower town trinity turner vale van venus
        victor victory viola violet wade walker wall walls ward warren water waters weaver wells west wheat wheeler white
        will willow wilder winter winters wise wolf wood woods worth young
        """)
}
