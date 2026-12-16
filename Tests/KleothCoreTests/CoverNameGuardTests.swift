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
        #expect(hits(["Anna Petrova"], in: "the petrova logo") == ["petrova"])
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
        #expect(!hits(["Пётр Хромов"], in: "the khromov tower").isEmpty)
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
        #expect(hits(["Rose Fox"], in: "Rose petals fall on a fox. Fox fur and a rose window.").isEmpty)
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
            "Vera Lind (Lighthouse)", "Oleg Marin | Northwind", "Ivan Grom, CEO",
        ])
        let free = "You product design Everest Lighthouse Northwind support manager them speaker CEO team"
        #expect(names.hits(in: "the sign says \(free)").isEmpty)
        for name in ["Vera", "Lind", "Oleg", "Marin", "Ivan", "Grom"] {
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
                tldr: "x", actionItems: [("Oleg", "paint it", nil), ("unassigned", "lamp", nil)], highlights: ["Vera": ["y"]]),
            speakers: ["speaker_0": "Ivan Grom", "speaker_1": "Them"],
            context: [
                "calendar_attendees": [["name": "Zoe Quill", "email": "z.q@example.com", "is_user": false]],
                "calendar_organizer": ["email": "nils.holm@example.com"],
            ])
        let names = CoverNameGuard(meetingDir: dir)
        for name in ["Anna", "Petrova", "Oleg", "Vera", "Ivan", "Grom", "Zoe", "Quill", "Nils", "Holm"] {
            #expect(!names.hits(in: "a boat with \(name) on it").isEmpty, "\(name)")
        }
        #expect(names.hits(in: "a boat with them on it and an unassigned lamp").isEmpty)

        try Data("not json".utf8).write(to: dir.appendingPathComponent("meta.json"))
        let fewer = CoverNameGuard(meetingDir: dir)
        #expect(fewer.hits(in: "a boat with Anna").isEmpty)
        #expect(!fewer.hits(in: "a boat with Vera").isEmpty)
    }
}
