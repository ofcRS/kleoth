import Foundation

/// Keeps the meeting's people out of a cover (covers looks and rating design
/// §3.4). The scene step is told never to name a participant; this checks it,
/// without asking a model, before anything reaches the image engine.
///
/// Whole words only, whatever the accents or possessive: "Annapurna" is not
/// Anna. A name is written with a capital, in both scripts, so a word in lower
/// case never counts ("roman numerals"). A Cyrillic name is compared with its
/// usual Latin spellings, and a Latin one with a Cyrillic word, through one
/// canonical spelling (`canonical(_:)`); within Latin, spellings of one name
/// (Yulia, Julia) are matched from four letters, so Ian is never Jan. A name
/// that is also an ordinary English word counts only where the word would not
/// have a capital, and a word English always capitalizes (Roman, Asia) never.
/// Two letters count only written exactly so (Li, never LI or AI).
///
/// The checker must never block an ordinary word: a hit costs one more scene
/// call, and a hit that stays has the word taken out of the picture (design
/// §11). So it errs towards words where a name would be ambiguous, and the
/// scene step's own rule covers the rest.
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
        guard folded.count > 1 else { return false }
        let proper = Self.properWords.contains(folded)
        return names.contains { $0.folded == folded || (!proper && Self.isVariant(of: $0, folded)) }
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
        guard word.first?.isUppercase == true else { return false }
        let folded = Self.folded(String(word))
        guard folded.count > 1 else { return false }
        // Li, Bo: as written, never an initialism (LI, AI) or a variant.
        if folded.count == 2 {
            guard word.dropFirst().allSatisfy({ !$0.isLetter || $0.isLowercase }) else { return false }
            return names.contains { $0.folded == folded }
        }
        if Self.properWords.contains(folded) { return false }
        // "Rose petals fall": a capital that opens a sentence tells nothing.
        if Self.ordinaryWords.contains(folded), Self.opensSentence(range.lowerBound, in: text) { return false }
        return names.contains { $0.folded == folded || Self.isVariant(of: $0, folded) }
    }

    /// Another spelling of the same name: across the scripts from three
    /// letters (Макс, Max), within one from four (Julia for Yulia, never Jan
    /// for Ian or Cat for Kat).
    private static func isVariant(of name: Name, _ folded: String) -> Bool {
        let shortest = min(name.folded.count, folded.count)
        guard shortest >= (name.isCyrillic != isCyrillic(folded) ? 3 : 4) else { return false }
        return !name.canonical.isDisjoint(with: canonical(folded))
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
        // Sacha, Micha: the French and German spelling of Sasha, Misha.
        text = text.replacingOccurrences(of: "(?<=[aeiouy])ch(?=[aeiouy])", with: "sh", options: .regularExpression)
        var out = ""
        let letters = Array(text)
        for (index, letter) in letters.enumerated() {
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            var mapped = letter
            switch letter {
            // Marc, Nicolai, Cyril; never the "cs" of Macs.
            case "c" where next != "h" && next != "s": mapped = next.map { "eiy".contains($0) } == true ? "s" : "k"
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
    /// company, role or team, and an address's local part when it is a
    /// person's (design §11). An entry is a display name, an address, or both
    /// as `Name <address>` (`names(in:)` writes a calendar attendee so).
    ///
    /// - The parts between commas and semicolons are judged one by one. A part
    ///   that opens with a role or a label ("Product manager", "Докладчик по
    ///   …", "Them") describes someone and names nobody, and so does a later
    ///   part that opens in lower case in an entry that has capitals (", who
    ///   ran the tests").
    /// - The rest splits at "/", "and", "и" and "&"; a piece that holds a
    ///   team, a list, a bot or a plural role is left out ("Anna Petrova, Team
    ///   Lead" is Anna Petrova, "Мила и команда" Мила). A word in capitals in an
    ///   entry that has lower case is an initialism (QA, KPI), not a name.
    /// - A display name with no person in it (iOS Team, Release managers) is
    ///   nobody, and so is its address.
    /// - Beside a display name, the address counts only when one of its parts
    ///   agrees with the name; alone, when it reads like a person's (anna@,
    ///   anna.petrova@). Parts under three letters never count, nor an address
    ///   with a role, a team, a list or a tool in it (ios@, jira@, release@).
    static func nameWords(_ entry: String) -> [String] {
        let (display, address) = parts(of: entry)
        let people = personWords(display)
        if people.isEmpty, display.contains(where: \.isLetter) { return [] }
        guard let address else { return people }
        let tokens = addressWords(address)
        if people.isEmpty { return tokens }
        let named = people.map(folded)
        let agrees = tokens.map(folded).contains { token in
            named.contains { name in
                name == token || (min(name.count, token.count) >= 3 && !canonical(name).isDisjoint(with: canonical(token)))
            }
        }
        return agrees ? people + tokens.filter { !named.contains(folded($0)) } : people
    }

    private static func parts(of entry: String) -> (display: String, address: String?) {
        let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        func isAddress(_ text: String) -> Bool { text.contains("@") && !text.contains(where: \.isWhitespace) }
        if let match = text.range(of: #"<[^<>\s]+@[^<>\s]+>$"#, options: .regularExpression) {
            // A calendar with no display name repeats the address there.
            let display = text[..<match.lowerBound].trimmingCharacters(in: .whitespaces)
            return (isAddress(display) ? "" : display, String(text[match].dropFirst().dropLast()))
        }
        return isAddress(text) ? ("", text) : (text, nil)
    }

    private static func personWords(_ display: String) -> [String] {
        var text = display.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(\s[-–—·•@]\s|\||\s(at|from|из)\s).*$"#, with: "",
                                         options: [.regularExpression, .caseInsensitive])
        let hasLowerCase = text.contains(where: \.isLowercase)
        let hasUpperCase = text.contains(where: \.isUppercase)
        var people: [String] = []
        for (index, part) in text.split(whereSeparator: { ",;".contains($0) }).map(String.init).enumerated() {
            guard let first = words(in: part).first.map({ String(part[$0]) }) else { continue }
            if describes(first.lowercased()) || isGroup(first.lowercased()) { continue }
            if index > 0, hasUpperCase, first.first?.isLowercase == true { continue }
            let pieces = part.replacingOccurrences(of: #"/|&|\s(and|и)\s"#, with: "\u{1}", options: .regularExpression)
            for piece in pieces.split(separator: "\u{1}").map(String.init) {
                let words = words(in: piece).map { String(piece[$0]) }
                    .filter { !(hasLowerCase && $0.count > 1 && $0 == $0.uppercased()) }
                if words.contains(where: { isGroup($0.lowercased()) }) { continue }
                let capitalized = words.filter { $0.first?.isUppercase == true }
                people += (capitalized.isEmpty ? words : capitalized).filter { $0.count > 1 && !roles.contains($0.lowercased()) }
            }
        }
        return people
    }

    /// A team, a list, a bot or a room, or a plural role (engineers).
    private static func isGroup(_ word: String) -> Bool {
        if groups.contains(word) { return true }
        guard !roles.contains(word) else { return false }
        for suffix in ["es", "s"] where word.hasSuffix(suffix) {
            if roles.contains(String(word.dropLast(suffix.count))) { return true }
        }
        return false
    }

    /// A word that opens a description of someone rather than a name: a role
    /// or a label, but not a title (Dr Anna Petrova) or a particle.
    private static func describes(_ word: String) -> Bool {
        roles.contains(word) && !titles.contains(word)
    }

    /// An address's local part as words: runs of three letters or more; none
    /// when a part is a role, a team, a list or a tool (support.team@, ios@).
    private static func addressWords(_ address: String) -> [String] {
        let local = address.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
        let parts = local.split(whereSeparator: { !$0.isLetter }).map(String.init)
        if parts.contains(where: { word in
            let lower = word.lowercased()
            return roles.contains(lower) || isGroup(lower) || notPeople.contains(lower)
        }) { return [] }
        return parts.filter { $0.count >= 3 }
    }

    /// Reads the names out of `meta.json`, `speakers.json` and `summary.json`,
    /// each on its own and tolerantly: an unreadable file costs its own names.
    static func names(in meetingDir: URL) -> [String] {
        func object(_ name: String) -> [String: Any] {
            guard let data = MeetingFiles.read(meetingDir.appendingPathComponent(name), maxBytes: 16 << 20) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        // Name and address as one entry, so the address is judged with its name.
        // A summary or a renamed speaker puts names in brackets after a label
        // ("Them (Kira)"); a calendar or a participant list, a company there.
        func bracketed(_ entry: String) -> String {
            entry.replacingOccurrences(of: "(", with: ", ").replacingOccurrences(of: "[", with: ", ")
                .replacingOccurrences(of: ")", with: "").replacingOccurrences(of: "]", with: "")
        }
        func people(_ value: Any?) -> [String] {
            ((value as? [Any]) ?? [value].compactMap { $0 }).compactMap { $0 as? [String: Any] }.compactMap { person in
                let name = (person["name"] as? String).map(LiveCheckPrompt.singleLine) ?? ""
                let email = (person["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !name.isEmpty, !email.isEmpty, !email.contains(where: \.isWhitespace) { return "\(name) <\(email)>" }
                return name.isEmpty ? (email.isEmpty ? nil : email) : name
            }
        }
        let meta = object("meta.json"), summary = object("summary.json")
        let context = meta["context"] as? [String: Any] ?? [:]
        var names = (meta["participants"] as? [Any] ?? []).compactMap { $0 as? String }
        names += people(context["calendar_attendees"]) + people(context["calendar_organizer"])
        names += (object("speakers.json")["names"] as? [String: Any] ?? [:]).values.compactMap { $0 as? String }.map(bracketed)
        names += (summary["action_items"] as? [[String: Any]] ?? []).compactMap { $0["owner"] as? String }.map(bracketed)
        names += (summary["per_speaker_highlights"] as? [[String: Any]] ?? []).compactMap { $0["speaker"] as? String }.map(bracketed)
        return names
    }

    private static func set(_ words: String) -> Set<String> {
        Set(words.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    /// A part of an entry with one of these is a group, a list, a bot or a
    /// room, not a person.
    private static let groups = set("""
        team teams group groups room rooms everyone everybody all staff department board committee conference meeting crew
        squad guild chapter tribe participants attendees list lists channel alias announcements notifications alerts bot bots
        notetaker recorder noreply claude codex chatgpt copilot gemini otter fireflies fathom granola команда команды группа
        все всем отдел переговорка переговорная комната участники коллеги разработчики менеджеры инженеры дизайнеры аналитики
        тестировщики новички новенькие рассылка бот
        """)

    /// Titles and particles inside a name: never a description's first word.
    private static let titles = set("dr mr mrs ms miss prof sir jr sr phd the and von van de der den di da la le el al bin ibn")

    /// Address parts that name a service, a list or a tool, never a person.
    private static let notPeople = set("""
        ios android jira confluence github gitlab bitbucket slack notion figma release releases deploy deploys build builds
        ci cd alert monitoring status billing invoice invoices payment payments payroll accounting accounts orders service
        services care community feedback press media events partners investors recruiting hiring talent careers jobs people
        engineering eng research products ux ui test tests testing dev devs prod staging it pr root postmaster webmaster
        bookings meet meetings zoom notification news newsletter digest updates privacy abuse compliance donotreply noreply
        reply mailer daemon bounce bounces robot system info admin office contact contacts sales marketing finance legal ops
        help helpdesk mail calendar reception general staff all everyone
        """)

    /// Labels, roles and particles that stand in or beside a name.
    private static let roles = set("""
        you me them they speaker unassigned unknown none nobody user host guest participant attendee organizer manager product
        project engineer developer designer design lead head chief officer director founder ceo cto coo cfo cpo cmo vp qa hr pm
        po intern analyst consultant recruiter interviewer interviewee candidate customer client agent assistant bot sales
        support marketing finance legal ops office admin info hello contact mail help noreply reply calendar booking backend
        frontend mobile web data infra platform docs security analytics content growth devops dr mr mrs ms miss prof sir jr sr
        phd the and von van de der den di da la le el al bin ibn owner moderator coordinator organiser representative mentor
        expert author reviewer member colleague someone somebody person tester architect stakeholder facilitator presenter
        panelist вы ты он она они я собеседник докладчик спикер ведущий ведущая участник участница менеджер разработчик
        разработчица дизайнер тимлид техлид лид руководитель руководство директор клиент заказчик заказчица кандидат
        интервьюер рекрутер аналитик тестировщик тестировщица инженер архитектор продакт продукт модератор координатор
        организатор ответственный представитель коллега наставник ментор стажёр стажер гость эксперт автор владелец
        неизвестно назначен назначено не
        """)

    /// Words English always writes with a capital that are also names, or a
    /// spelling of one (Роман, Ася, Ян): their capital tells nothing, so in a
    /// sentence they never count, and they are never matched as a variant.
    private static let properWords = set("""
        roman romans asia asian jan feb mar apr jun jul aug sep sept oct nov dec monday tuesday wednesday thursday friday
        saturday sunday christmas easter london paris berlin rome milan florence georgia virginia carolina florida victoria
        sydney adelaide chelsea jordan israel china india africa america europe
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
