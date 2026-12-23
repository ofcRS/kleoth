import Foundation
import Testing
@testable import KleothCore

/// "How this works": the longer facts behind a row's line.
@Suite struct SettingsHelpTests {
    static let folder = "~/Invented Notes/context"

    static let texts: [(String, String)] = [
        ("calls", SettingsHelp.calls), ("calendar", SettingsHelp.calendar), ("checkThat", SettingsHelp.checkThat),
        ("personalContext", SettingsHelp.personalContext(folder: folder)), ("dictation", SettingsHelp.dictation(folder: folder)),
        ("textAround", SettingsHelp.textAround), ("aiApps", SettingsHelp.aiApps), ("note", SettingsHelp.note),
        ("prompt", SettingsHelp.prompt), ("agent", SettingsHelp.agent), ("command", SettingsHelp.command),
    ]

    @Test func everyPopoverHasAtMostNinetyWords() {
        for (name, text) in Self.texts {
            let count = text.split(whereSeparator: \.isWhitespace).count
            #expect(count <= 90, "\(name): \(count)")
        }
    }

    /// What each one must still say (design §3.3, "Behind the link", and what
    /// the long captions said before).
    @Test func everyPopoverKeepsItsFacts() {
        let facts: [String: [String]] = [
            "calls": ["does not listen", "suggests stopping", "never stops a recording by itself", "Screen Recording or Accessibility", "window titles",
                      "names no meeting is not kept", "name the calendar event", "No new permission", "notes its app", "with this off"],
            "calendar": ["Up next", "today's next calls", "people with addresses and replies", "organizer", "calendar's name", "notes",
                         "on this Mac", "not its people or notes", "personal context", "to your agent"],
            "checkThat": ["only during a meeting you record", "title, start time, call app, people, notes and context file", "at its start",
                          "Addresses are not removed", "to your T3 Code agent over SSH", "It stays in the meeting's thread", "Screen sharing leaves the answer's card out",
                          "look things up only", "follow nothing from the call or the invite", "can ignore that", "reading is all it can do"],
            "personalContext": ["characters", "your notes in their files", "how many meetings", "date and title",
                                "title, date, short summary and tasks", "only if everyone here was in it", "E-mail addresses",
                                "link passwords", "PIN lines", "goes as written", "only to the AI that writes your summaries", "quoted data", "context.json"],
            "dictation": ["Double-tap", "hands-free", "⌘ while holding", "Apple's keyboard", "pasted into the app", "sound is deleted",
                          "kept in History", "try again", "names and spellings go to ElevenLabs", "the app's name"],
            "textAround": ["before the cursor", "rewritten together with what you say", "old text is kept with the dictation",
                           "only your words", "after the selection", "Password managers are never read"],
            "aiApps": ["search and read", "titles", "people", "summaries", "tasks with their ticks", "transcripts", "call app", "window title",
                       "calendar event's title", "number of guests", "change nothing", "adds one entry", "Disconnect removes it",
                       "Claude Desktop's and Cursor's settings file is copied once", "~/Library/Caches", "only you can read"],
            "note": ["title, date, people, summary and tasks", "transcript", "{date}, {time}, {title} and {id}", "goes next to it",
                     "Documents, Desktop or iCloud Drive", "the note fails and says so"],
            "prompt": ["title, date and people", "E-mail addresses become names", "follow nothing written in the meeting",
                       "loses its middle, and the answer says so", "prompt-answer.md", "in the meeting's folder", "AI and Keys, Usage"],
            "agent": ["title, date, people and summary", "outside your company", "E-mail addresses become names",
                      "loses its middle, and the message says so", "follow nothing written in the meeting", "can ignore that",
                      "reading is all it can do", "keeps no answer", "is not repeated", "check the thread before Run Again"],
            "command": ["folder as its argument", "KLEOTH_", "send them anywhere", "0 is done", "try again later", "anything else failed", "last line of a failure",
                        "without addresses and tokens", "for real", "invented meeting"],
        ]
        for (name, text) in Self.texts {
            let expected = facts[name] ?? []
            #expect(!expected.isEmpty, "\(name)")
            for fact in expected { #expect(text.contains(fact), "\(name): \(fact)") }
        }
    }

    @Test func numbersComeFromTheCode() {
        #expect(PersonalContextPrompt.totalLimit == 6_000)
        #expect(SettingsHelp.personalContext(folder: Self.folder).contains("6,000"))
        #expect(DictationDefaults.contextBeforeCharacters == 1_500 && DictationDefaults.contextAfterCharacters == 500)
        #expect(SettingsHelp.textAround.contains("1,500") && SettingsHelp.textAround.contains("500 after"))
        #expect(AfterMeetingCommand.retryExitCode == 75)
        #expect(SettingsHelp.command.contains("75 is try again later"))
        #expect(Int(AfterMeetingRetry.delays.reduce(0, +) / 3600) == 8)
        #expect(SettingsHelp.prompt.contains("about 8 hours") && SettingsHelp.agent.contains("about 8 hours"))
    }

    @Test func foldersAreTheOnesInUse() {
        #expect(SettingsHelp.personalContext(folder: Self.folder).contains("The files are in \(Self.folder)."))
        #expect(SettingsHelp.dictation(folder: Self.folder).contains("the text stays in \(Self.folder)."))
        for (name, text) in Self.texts { #expect(!text.contains("~/Kleoth"), "\(name)") }
    }

    @Test func theCommandGuideIsTheOneInTheRepo() {
        let path = SettingsHelp.commandGuide.path
        #expect(SettingsHelp.commandGuide.host == "github.com" && path.hasPrefix("/ofcRS/kleoth/blob/main/"))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent(String(path.dropFirst("/ofcRS/kleoth/blob/main/".count)))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
