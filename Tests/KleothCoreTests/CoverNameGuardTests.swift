import Foundation
import Testing
@testable import KleothCore

/// No participant's name reaches the image engine (covers looks and rating
/// design §3.4). Every name here is invented.
@Suite struct CoverNameGuardTests {
    private func hits(_ names: [String], in text: String) -> [String] {
        CoverNameGuard(names: names).hits(in: text)
    }

    @Test func aWholeWordIsAHitAndPartOfAWordIsNot() {
        #expect(hits(["Anna Petrova"], in: "A red kite held by Anna above the sea") == ["Anna"])
        #expect(hits(["Anna Petrova"], in: "the Petrova logo") == ["Petrova"])
        #expect(hits(["Anna Petrova"], in: "The white wall of Annapurna at dawn").isEmpty)
        #expect(hits(["Max Ivanov"], in: "a maximal tower of Maxwell jars").isEmpty)
        #expect(hits(["Ada"], in: "Cicada on an adapter in Nevada").isEmpty)
    }

    @Test func possessivesCaseAndAccentsDoNotHideAName() {
        #expect(hits(["José Núñez"], in: "JOSE rides a whale") == ["JOSE"])
        #expect(hits(["Zoe Quill"], in: "Zoë's boat") == ["Zoë"])
        #expect(hits(["Olga"], in: "a lighthouse, Olga’s lighthouse") == ["Olga"])
        #expect(hits(["O'Brien"], in: "a statue of O’Brien") == ["O’Brien"])
        #expect(hits(["Anna-Maria Stein"], in: "Maria stands there") == ["Maria"])
    }

    @Test func aCyrillicNameIsFoundInItsLatinSpellings() {
        for spelling in ["Yulia", "Yuliya", "Iuliia", "Julia", "YULIA", "Юлия"] {
            #expect(!hits(["Юлия Соколова"], in: "A giant owl and \(spelling) on a roof").isEmpty, "\(spelling)")
        }
        for spelling in ["Dmitry", "Dmitri", "Dmitriy", "Dmitrii"] {
            #expect(!hits(["Дмитрий"], in: "the statue of \(spelling) in snow").isEmpty, "\(spelling)")
        }
        for spelling in ["Alexander", "Aleksandr", "Alexandr"] {
            #expect(!hits(["Александр Жуков"], in: "a horse under \(spelling)").isEmpty, "\(spelling)")
        }
        for spelling in ["Sergey", "Sergei", "Sergej"] {
            #expect(!hits(["Сергей"], in: "a boat named \(spelling)").isEmpty, "\(spelling)")
        }
        #expect(!hits(["Пётр Хромов"], in: "a giant called Petr").isEmpty)
        #expect(!hits(["Пётр Хромов"], in: "a giant called Pyotr").isEmpty)
        #expect(!hits(["Пётр Хромов"], in: "the Khromov tower").isEmpty)
        #expect(!hits(["Щукин"], in: "the tower of Shchukin").isEmpty)
    }

    @Test func aLatinNameIsFoundInCyrillic() {
        #expect(!hits(["Yulia Sokolova"], in: "огромная сова и Юлия на крыше").isEmpty)
        #expect(!hits(["Sergei"], in: "лодка «Сергей»").isEmpty)
        #expect(hits(["Anna"], in: "вид на Аннаполис").isEmpty)
    }

    /// A name that is also a word (Rose, Mark, Fox) is a name only where a
    /// word would not have a capital.
    @Test func anOrdinaryWordIsNotAName() {
        #expect(hits(["Rose Fox"], in: "Fox fur and a rose window. A fox runs.").isEmpty)
        #expect(hits(["Rose Fox"], in: "a garden where Rose waits") == ["Rose"])
        #expect(hits(["Mark Stone"], in: "A question mark carved in stone").isEmpty)
        #expect(hits(["Mark Stone"], in: "a stone bust of Mark") == ["Mark"])
        #expect(hits(["Kat"], in: "A cat on a mat. Cat eyes.").isEmpty)
        #expect(hits(["Jon"], in: "an ion engine").isEmpty)
        // Products a letter away from a name.
        #expect(hits(["Ира Белова", "Ira"], in: "a tower of Jira tickets under the Vite logo").isEmpty)
        #expect(hits(["Витя"], in: "a lightning bolt, the Vite mark").isEmpty)
        #expect(hits(["Bo Li"], in: "a bo staff; a bonfire of lilies").isEmpty)
        #expect(hits(["Bo Li"], in: "a bonfire with Bo") == ["Bo"])
    }

    /// Lettered into the picture there is no sentence to tell a word from a
    /// name by, so a match always counts.
    @Test func aLetteredWordCountsAlways() {
        let names = CoverNameGuard(names: ["Rose Fox", "Анна"])
        #expect(names.isHit(word: "ROSE"))
        #expect(names.isHit(word: "ANNA"))
        #expect(!names.isHit(word: "ANNAPURNA"))
        #expect(!names.isHit(word: "LIGHTHOUSE"))
    }

    @Test func labelsRolesGroupsAndCompaniesAreNotPeople() {
        let names = CoverNameGuard(names: [
            "You", "Them", "Speaker 1", "speaker_0", "unassigned", "Докладчик 2", "Product manager",
            "Design team", "Meeting room Everest", "Команда поддержки", "", "  ", "…",
            "Vera Lind (Lighthouse)", "Ostap Marin | Northwind", "Ivan Grom, CEO",
        ])
        let free = "You product design Everest Lighthouse Northwind support manager them speaker CEO team"
        #expect(names.hits(in: "the sign says \(free)").isEmpty)
        for name in ["Vera", "Lind", "Ostap", "Marin", "Ivan", "Grom"] {
            #expect(!names.hits(in: "a portrait of \(name)").isEmpty, "\(name)")
        }
    }

    @Test func anAddressGivesItsLocalPart() {
        #expect(hits(["vera.lind@example.com"], in: "a ship called Lind") == ["Lind"])
        #expect(hits(["vera.lind@example.com"], in: "an example ship, com tower").isEmpty)
        #expect(hits(["info@example.com", "team@example.com"], in: "a team reads the info board").isEmpty)
    }

    @Test func redactionReplacesOnlyTheNames() {
        let names = CoverNameGuard(names: ["Anna Petrova", "Rose Fox"])
        #expect(names.redacted("Anna's roadmap for the fox shelter") == "someone's roadmap for the fox shelter")
        #expect(names.redacted("1:1 Anna / Petrova") == "1:1 someone / someone")
        #expect(names.redacted("Annapurna launch") == "Annapurna launch")
        #expect(CoverNameGuard(names: []).redacted("Anna") == "Anna")
    }

    /// The names come from every file that holds some, tolerantly: one file
    /// that does not decode costs only its own names.
    @Test func namesComeFromEveryFileOfTheMeeting() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        let dir = try fixture.meeting(
            "meeting-2026-12-01-100000", title: "Lighthouse", participants: ["Anna Petrova"],
            summary: LibraryFixture.summary(
                tldr: "x", actionItems: [("Ostap", "paint it", nil), ("unassigned", "lamp", nil)], highlights: ["Vera": ["y"]]),
            speakers: ["speaker_0": "Ivan Grom", "speaker_1": "Them"],
            context: [
                "calendar_attendees": [
                    ["name": "Zoe Quill", "email": "z.q@example.com", "is_user": false],
                    // A group's address is judged with its name, never alone.
                    ["name": "Night Owls Team", "email": "night.owls@example.com", "is_user": false],
                ],
                "calendar_organizer": ["email": "nils.holm@example.com"],
            ])
        let names = CoverNameGuard(meetingDir: dir)
        for name in ["Anna", "Petrova", "Ostap", "Vera", "Ivan", "Grom", "Zoe", "Quill", "Nils", "Holm"] {
            #expect(!names.hits(in: "a boat with \(name) on it").isEmpty, "\(name)")
        }
        #expect(names.hits(in: "a boat with them on it and an unassigned lamp").isEmpty)
        #expect(names.hits(in: "a poster of Night Owls").isEmpty)

        try Data("not json".utf8).write(to: dir.appendingPathComponent("meta.json"))
        let fewer = CoverNameGuard(meetingDir: dir)
        #expect(fewer.hits(in: "a boat with Anna").isEmpty)
        #expect(!fewer.hits(in: "a boat with Vera").isEmpty)
    }

    // MARK: - Review round (design §11): ordinary words never block

    /// A name is written with a capital, in both scripts: "roman numerals",
    /// "the petrova jar" and "роман" (a novel) are words.
    /// In lower case a name counts only spelled exactly so (or in the other
    /// script), and never where it is also a word (design §11, second review).
    @Test func aLowerCaseNameCountsWhenNoWordIsSpelledSo() {
        #expect(hits(["Роман Петров"], in: "roman numerals on a clock face").isEmpty)
        #expect(hits(["Anna Petrova"], in: "a jar labelled petrova") == ["petrova"])
        #expect(hits(["Анна Петрова"], in: "a jar labelled petrova") == ["petrova"])
        // Under six letters a lower-case word is too often a word: "sunny", "rice", "anna".
        #expect(hits(["Sunny Singh", "Anna Rice"], in: "a bowl of rice on a sunny beach, an anna bell").isEmpty)
        #expect(hits(["Destiny Lind"], in: "a door marked destiny").isEmpty)
        #expect(hits(["Вера Линд", "Gene Ross", "Mark Stone"], in: "aloe vera, a gene map, a question mark in stone").isEmpty)
        #expect(hits(["Kira Lind"], in: "a kirai lamp").isEmpty)
        #expect(hits(["Роман"], in: "толстый роман на столе").isEmpty)
        #expect(hits(["Роман"], in: "Роман держит лампу") == ["Роман"])
    }

    /// Words English always writes with a capital tell nothing by it.
    /// A given name that is also a place or an adjective (Roman, Victoria,
    /// Milan) is a name, except where it plainly reads as the place or the
    /// adjective: after "a"/"the" before a noun, or after "of"/"in"/"over"
    /// for a place (design §11, second review).
    @Test func aPlaceOrAdjectiveIsAWordOnlyWhereItReadsAsOne() {
        #expect(hits(["Роман Петров"], in: "a lighthouse built as a Roman mosaic").isEmpty)
        #expect(hits(["Roman Petrov"], in: "a lighthouse built as a Roman mosaic").isEmpty)
        #expect(hits(["Ася Ким"], in: "a paper map of Asia under a lamp").isEmpty)
        #expect(hits(["Ian Wu"], in: "a calendar page for Jan").isEmpty)
        #expect(hits(["Роман Петров"], in: "a lamp held by Roman on a pier") == ["Roman"])
        #expect(hits(["Роман Петров"], in: "Roman holds a brass lamp.") == ["Roman"])
        #expect(hits(["Виктория Смирнова"], in: "a lamp held high by Victoria on a pier") == ["Victoria"])
        #expect(hits(["Виктория Смирнова"], in: "a Victoria sponge on a plate").isEmpty)
        #expect(hits(["Роман Петров"], in: "a lamp in the Roman Empire").isEmpty)
        #expect(hits(["Роман Петров"], in: "a Roman Holiday poster").isEmpty)
        #expect(hits(["Роман Петров"], in: "Roman numerals ring a clock. Roman Columns rise.").isEmpty)
        #expect(hits(["Milan Horvat"], in: "a lamp held by Milan; the Milan skyline; a sunset over Milan") == ["Milan"])
        #expect(hits(["Ян Ли"], in: "a calendar page for Jan") == ["Jan"])
        #expect(hits(["Jan Novak"], in: "a lamp held by Jan on a pier") == ["Jan"])
        // Lettered: no sentence to tell by, so every spelling counts.
        #expect(CoverNameGuard(names: ["Ася Ким"]).isHit(word: "ASIA"))
        #expect(CoverNameGuard(names: ["Роман Петров"]).isHit(word: "ROMAN"))
        #expect(CoverNameGuard(names: ["Roman Petrov"]).isHit(word: "ROMAN"))
        #expect(CoverNameGuard(names: ["Милан Хорват"]).isHit(word: "MILAN"))
        #expect(CoverNameGuard(names: ["Ян Ли"]).isHit(word: "JAN"))
        #expect(!CoverNameGuard(names: ["Ян Ли"]).isHit(word: "MONDAY"))
    }

    /// A first name opens a sentence like any other word; only a surname that
    /// is also a word ("Stone steps") is let through there.
    @Test func aFirstNameCountsWhereASentenceOpens() {
        #expect(hits(["Max Ivanov"], in: "Max holds a giant lamp.") == ["Max"])
        #expect(hits(["Макс Петров"], in: "Max holds a brass lamp on a pier.") == ["Max"])
        #expect(hits(["Rose Fox"], in: "Rose petals fall.") == ["Rose"])
        for name in ["Mark", "Marina", "Victor", "Martin", "Grace"] {
            #expect(hits(["\(name) Lind"], in: "\(name) holds a lamp.") == [name], "\(name)")
        }
        #expect(hits(["Anna Stone", "Kira Fox"], in: "Stone steps lead up. Fox fur on a chair.").isEmpty)
        #expect(hits(["Max Ivanov"], in: "Two silver Macs glow on a stage.").isEmpty)
    }

    /// A name inside a product's name ("AnnaBot") is still the name.
    @Test func aNameInsideACompoundIsFound() {
        let names = CoverNameGuard(names: ["Anna Petrova", "Kira Lind"])
        #expect(names.hits(in: "the AnnaBot logo glows") == ["Anna"])
        #expect(names.redacted("the AnnaBot logo glows") == "the someoneBot logo glows")
        #expect(names.hits(in: "the Anna-Bot logo glows") == ["Anna"])
        #expect(names.hits(in: "a JavaScript mug, the PayPal coin, the YouTube logo, an iPhone, OpenAI").isEmpty)
    }

    /// Spelling variants only between names long enough to be one name, and
    /// across the scripts: three Latin letters are matched as written.
    @Test func variantsDoNotReachOtherWords() {
        #expect(hits(["Max Ivanov"], in: "Two silver Macs glow on a stage").isEmpty)
        #expect(hits(["Ian Wu"], in: "a calendar page for Jan with a lamp").isEmpty)
        #expect(hits(["Kat"], in: "a yellow Cat excavator").isEmpty)
        #expect(hits(["Макс"], in: "a statue of Max") == ["Max"])
        #expect(hits(["Ian Wu"], in: "a statue of Ian") == ["Ian"])
        #expect(hits(["Макс"], in: "Two silver Macs glow on a stage").isEmpty)
    }

    /// Two letters: only a name written exactly so, never an initialism.
    @Test func twoLettersAreANameOnlyAsWritten() {
        #expect(hits(["Bo Li"], in: "a lamp held by Li") == ["Li"])
        #expect(hits(["Ян Ли"], in: "a lamp held by Yan, then by Li") == ["Yan", "Li"])
        #expect(hits(["Bo Li", "Ai Mori"], in: "an AI chip; BO and LI on a box").isEmpty)
        #expect(hits(["ml@acme.example"], in: "an ML model as a glass brain").isEmpty)
        #expect(hits(["ai@acme.example"], in: "a huge AI chip on a beach").isEmpty)
        #expect(!CoverNameGuard(names: ["ai@acme.example"]).isHit(word: "AI"))
    }

    /// A team, a list or a bot is nobody, address included.
    @Test func groupsListsAndBotsAreNobody() {
        #expect(CoverNameGuard.nameWords("iOS Team").isEmpty)
        #expect(CoverNameGuard.nameWords("Mobile Engineers").isEmpty)
        #expect(CoverNameGuard.nameWords("Release managers").isEmpty)
        #expect(CoverNameGuard.nameWords("Jira Bot").isEmpty)
        #expect(CoverNameGuard.nameWords("Meeting Notetaker").isEmpty)
        #expect(hits(["iOS Team", "ios@acme.example"], in: "a giant iOS home screen made of jelly").isEmpty)
        #expect(hits(["Android Team <android@acme.example>"], in: "a green Android robot climbs a tower").isEmpty)
        #expect(hits(["Release managers", "release@acme.example"], in: "a rocket on the Release pad").isEmpty)
        #expect(hits(["jira@acme.example"], in: "a tower of Jira tickets").isEmpty)
        #expect(hits(["Platform Team <alex.kim@acme.example>"], in: "Alex and Kim on a boat").isEmpty)
    }

    /// An address alone counts when it reads like a person's (first or
    /// first.last), never a role, a team, a list or a tool; beside a display
    /// name, only when it agrees with it.
    @Test func anAddressCountsWhenItIsAPersonsName() {
        #expect(hits(["anna@acme.example"], in: "a statue of Anna") == ["Anna"])
        for list in ["ios", "android", "jira", "release", "deploy", "support", "hello", "billing", "design", "careers",
                     "info", "admin", "office", "sales", "no-reply", "do-not-reply", "calendar", "mailer-daemon"] {
            #expect(CoverNameGuard.nameWords("\(list)@acme.example").isEmpty, "\(list)")
        }
        #expect(hits(["bo.li@acme.example"], in: "a lamp held by Li").isEmpty)
        #expect(hits(["support.team@acme.example", "kim.noreply@acme.example"], in: "Support, Team and Kim signs").isEmpty)
        #expect(hits(["vera.lind@acme.example"], in: "a statue of Vera") == ["Vera"])
        #expect(hits(["Anna <anna.petrova@acme.example>"], in: "a statue of Petrova") == ["Petrova"])
        #expect(hits(["Anna Petrova <night.shift@acme.example>"], in: "a Night Shift poster").isEmpty)
        #expect(hits(["Anna Petrova <night.shift@acme.example>"], in: "a statue of Anna") == ["Anna"])
    }

    // MARK: - Review round (design §11): people are not missed

    /// A role or a team beside a name drops only itself.
    @Test func aRoleOrTeamBesideANameKeepsThePerson() {
        #expect(hits(["Anna Petrova, Team Lead"], in: "a lamp held by Anna above the sea") == ["Anna"])
        #expect(!hits(["Иван Петров, команда платформы"], in: "a ship called Ivan").isEmpty)
        #expect(hits(["Petrova, Anna"], in: "Anna and Petrova on a roof") == ["Anna", "Petrova"])
        #expect(hits(["Ivan Grom - Platform team"], in: "a ship called Grom") == ["Grom"])
    }

    /// A spelling variant at the start of a sentence is still the name.
    @Test func aVariantOpeningASentenceIsFound() {
        #expect(!hits(["Yulia Sokolova"], in: "Julia holds a giant lamp.").isEmpty)
        #expect(!hits(["Yulia Sokolova"], in: "The hero: Julia on a rock.").isEmpty)
        #expect(!hits(["Sasha Ivanova"], in: "a boat for Sacha").isEmpty)
        #expect(!hits(["Саша"], in: "Sacha waves from the pier.").isEmpty)
        #expect(hits(["Kat"], in: "A cat on a mat. Cat eyes.").isEmpty)
    }

    // MARK: - Real-world shapes (design §11): what calendars and summaries write

    /// A calendar entry whose name is its address: the domain is nobody.
    @Test func anAddressAsTheNameGivesNoDomain() {
        #expect(CoverNameGuard.nameWords("vera.lind@acme.example <vera.lind@acme.example>") == ["vera", "lind"])
        #expect(CoverNameGuard.nameWords("ostap@acme.example <ostap@acme.example>") == ["ostap"])
        #expect(hits(["vera.lind@acme.example <vera.lind@acme.example>"], in: "the Acme lighthouse").isEmpty)
        #expect(CoverNameGuard.nameWords("\"Vera Lind\" <vera.lind@acme.example>") == ["Vera", "Lind"])
    }

    /// A summary's owner or speaker written as a description ("the speaker
    /// on X", "a colleague who ran Y") names a product, not a person.
    @Test func aDescriptionIsNotAName() {
        for entry in [
            "Докладчик по Harbor/Beacon", "Коллега, чинивший Beacon", "Участник по новым KPI", "Модератор созвона",
            "Представитель заказчика", "Ответственный за релиз", "Speaker on Harbor", "Owner of Beacon", "Claude Code",
            "Новенькие", "Разработчик, который спрашивал про Beacon", "Them (Организатор/Ментор)",
        ] {
            #expect(CoverNameGuard.nameWords(entry).isEmpty, "\(entry)")
        }
        #expect(CoverNameGuard.nameWords("Dr Anna Petrova") == ["Anna", "Petrova"])
        #expect(CoverNameGuard.nameWords("Анна и Борис") == ["Анна", "Борис"])
        #expect(CoverNameGuard.nameWords("Vera / команда") == ["Vera"])
        #expect(CoverNameGuard.nameWords("петров, иван") == ["петров", "иван"])
        #expect(CoverNameGuard.nameWords("Kira / HRX") == ["Kira"])
        #expect(CoverNameGuard.nameWords("Nils, VPN") == ["Nils"])
        #expect(CoverNameGuard.nameWords("ANNA PETROVA") == ["ANNA", "PETROVA"])
        #expect(CoverNameGuard.nameWords("Jean DUPONT") == ["Jean", "DUPONT"])
    }

    /// A summary names people in brackets after a label ("Them (Kira)"); a
    /// calendar puts a company there ("Vera Lind (Lighthouse)").
    @Test func aSummaryNamesPeopleInBrackets() throws {
        let fixture = try LibraryFixture()
        defer { fixture.remove() }
        let dir = try fixture.meeting(
            "meeting-2026-12-01-100000", title: "Lighthouse", participants: ["Vera Lind (Lighthouse)"],
            summary: LibraryFixture.summary(
                tldr: "x",
                actionItems: [("Them (Kira/Nils)", "paint it", nil), ("QA (Мила, Тоня и команда)", "test it", nil),
                              ("Ostap (другой участник)", "lamp", nil), ("Участник (вопросы по бюджету)", "y", nil)],
                highlights: ["Them (Всеслав)": ["y"]]),
            speakers: ["speaker_0": "Ivan (со стороны Them/Context)", "speaker_1": "Them (Rolf)"])
        let names = CoverNameGuard(meetingDir: dir)
        for name in ["Kira", "Nils", "Mila", "Tonia", "Ostap", "Vseslav", "Ivan", "Rolf", "Vera", "Lind"] {
            #expect(!names.hits(in: "a boat with \(name) on it").isEmpty, "\(name)")
        }
        #expect(names.hits(in: "the Lighthouse, a KPI chart, a Context menu, a QA badge").isEmpty)
    }

    // MARK: - Second review (design §11)

    /// A role before a name describes the person, and the name stays.
    @Test func aRoleBeforeANameKeepsTheName() {
        #expect(CoverNameGuard.nameWords("PM Anna") == ["Anna"])
        #expect(CoverNameGuard.nameWords("Тимлид Иван") == ["Иван"])
        #expect(CoverNameGuard.nameWords("Клиент Бронислав Сидоров") == ["Бронислав", "Сидоров"])
        #expect(CoverNameGuard.nameWords("Guest Anna Petrova") == ["Anna", "Petrova"])
        #expect(CoverNameGuard.nameWords("Manager Olga") == ["Olga"])
        #expect(CoverNameGuard.nameWords("Lead Engineer Kira Lind") == ["Kira", "Lind"])
        for entry in ["Speaker on Harbor", "Owner of Beacon", "Product manager", "Модератор созвона", "Ответственный за релиз",
                      "Owner Of Beacon", "Speaker On Harbor", "Докладчик По Harbor"] {
            #expect(CoverNameGuard.nameWords(entry).isEmpty, "\(entry)")
        }
    }

    /// An address keeps its name parts beside a particle, and a first part
    /// that is also a word ("dev.patel"); a service stays nobody.
    @Test func anAddressKeepsItsNameBesideParticles() {
        #expect(CoverNameGuard.nameWords("joao.da.silva@client.example") == ["joao", "silva"])
        #expect(CoverNameGuard.nameWords("maria.de.la.cruz@client.example") == ["maria", "cruz"])
        #expect(CoverNameGuard.nameWords("jan.van.dijk@client.example") == ["jan", "dijk"])
        #expect(CoverNameGuard.nameWords("dev.patel@client.example") == ["dev", "patel"])
        #expect(CoverNameGuard.nameWords("Dev Patel") == ["Dev", "Patel"])
        #expect(CoverNameGuard.nameWords("Dev Patel <dev.patel@client.example>") == ["Dev", "Patel"])
        #expect(CoverNameGuard.nameWords("kira.cto@client.example") == ["kira"])
        #expect(CoverNameGuard.nameWords("pm.kira.lind@client.example") == ["kira", "lind"])
        for service in ["ios", "jira", "info", "no-reply", "do-not-reply", "support.team", "kim.noreply", "billing.ops", "mailer-daemon",
                        "lighthouse-eng", "acme-support", "support.acme", "lighthouse-dev", "beacon.release", "harbor-ops", "info.acme"] {
            #expect(CoverNameGuard.nameWords("\(service)@acme.example").isEmpty, "\(service)")
        }
    }

    /// A mailing list named after a product is a list: the product never
    /// becomes a name (design §11.2).
    @Test func aListNamedAfterAProductIsNobody() {
        #expect(hits(["lighthouse-eng@acme.example"], in: "A giant Lighthouse app icon glows.").isEmpty)
        #expect(hits(["Acme Support <acme-support@acme.example>"], in: "An Acme crate on a pier.").isEmpty)
    }

    /// A display name that can't be compared with a Latin address (another
    /// script) keeps the address's name too.
    @Test func aNameInAnotherScriptKeepsItsAddress() {
        let words = CoverNameGuard.nameWords("王伟 <wei.wang@acme.example>")
        #expect(words.contains("王伟") && words.contains("wei") && words.contains("wang"))
        #expect(CoverNameGuard.nameWords("Anna Petrova <night.shift@acme.example>") == ["Anna", "Petrova"])
    }
}
