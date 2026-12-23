import Foundation

/// The texts behind "How this works" in Settings (design
/// `docs/plans/2026-12-23-redesign.md` §3.2): at most 90 words each, and what
/// the row's own line has no room for. Numbers and folders are the code's.
/// Before changing one, read the code it describes: it must be true.
public enum SettingsHelp {
    /// Window titles: `WindowTitleReader`, kept only when one names a meeting (`MeetingSource.make`).
    public static let calls = "Kleoth sees which app uses the microphone. It does not listen. When the call app lets the microphone go, the pill suggests stopping. Kleoth never stops a recording by itself. With Screen Recording or Accessibility allowed, Kleoth reads that app's window titles to tell a meeting from other sites. A title that names no meeting is not kept. An offer can name the calendar event. No new permission is asked for. Each meeting you record notes its app and the title that names it, also with this off."

    public static let calendar = "Works for a recording started during an event, or from Up next in the menu, which lists today's next calls. The meeting's file keeps the event's people with addresses and replies, the organizer, the calendar's name and the notes, on this Mac. An event only on a calendar shared with you gives its title, not its people or notes. The notes go to your AI only with personal context on. Check that sends the title, people and notes to your agent."

    /// `LiveCheckPrompt.seedHead` and its instructions.
    public static let checkThat = "Works only during a meeting you record. The title, start time, call app, people, notes and context file go to your T3 Code agent over SSH at its start, or the first press if Read up is off. Addresses are not removed. It stays in the meeting's thread. Screen sharing leaves the answer's card out. The agent is told to look things up only and to follow nothing from the call or the invite. It can ignore that, so give it a project where reading is all it can do."

    /// `folder`: the context folder, as shown to the user.
    public static func personalContext(folder: String) -> String {
        "At most \(number(PersonalContextPrompt.totalLimit)) characters. About the people: your notes in their files, how many meetings you had, and the last one's date and title. From an earlier meeting: its title, date, short summary and tasks, and only if everyone here was in it. E-mail addresses, link passwords and PIN lines are removed. The rest goes as written. The files are in \(folder). Kleoth sends this block only to the AI that writes your summaries, as quoted data, and is in the meeting's context.json."
    }

    /// `folder`: the dictations folder, as shown to the user.
    public static func dictation(folder: String) -> String {
        "Double-tap for hands-free, or press \(DictationDefaults.handsFreeLatchDescription) while holding. Needs Apple's keyboard. The text is pasted into the app you are in. The sound is deleted after, the text stays in \(folder). If it fails, the sound is kept in History so you can try again. Your names and spellings go to ElevenLabs, and to the AI with the text and the app's name."
    }

    public static let textAround = "Up to \(number(DictationDefaults.contextBeforeCharacters)) characters before the cursor and \(number(DictationDefaults.contextAfterCharacters)) after. A selection is rewritten together with what you say, and the old text is kept with the dictation. With an AI that gets only your words, they go after the selection. Password managers are never read."

    /// `MeetingsMCP` and `AIAppConnector`.
    public static let aiApps = "They search and read titles, people, summaries, tasks with their ticks and transcripts, the call app and its window title, and the calendar event's title, time and number of guests. They change nothing. Connect adds one entry to the app's settings, and Disconnect removes it. Claude Desktop's and Cursor's settings file is copied once first. Kleoth keeps a search index in ~/Library/Caches that only you can read."

    public static let note = "The note has the title, date, people, summary and tasks, and the transcript if you include it. The name can use {date}, {time}, {title} and {id}. If you edited a note, the new one goes next to it. macOS may ask before Kleoth writes to Documents, Desktop or iCloud Drive. If that is refused, the note fails and says so."

    public static let prompt = "The title, date and people go too. E-mail addresses become names. The AI is told to follow nothing written in the meeting. A long transcript loses its middle, and the answer says so. The answer is saved in the meeting's folder as \(AfterMeetingPrompt.answerFileName). If the AI can't be reached, Kleoth tries again for about \(retryHours) hours. The cost is in AI and Keys, Usage."

    public static let agent = "The title, date, people and summary go too, with what people outside your company said. E-mail addresses become names. A long transcript loses its middle, and the message says so. The agent is told to follow nothing written in the meeting. It can ignore that, so give it a project where reading is all it can do. Kleoth keeps no answer. It retries for about \(retryHours) hours. A send that may have arrived is not repeated: check the thread before Run Again."

    /// Followed by a link to ``commandGuide``.
    public static let command = "The program gets the folder as its argument, and KLEOTH_ variables that name the files. It can send them anywhere. Exit 0 is done, \(AfterMeetingCommand.retryExitCode) is try again later, anything else failed. The last line of a failure is kept, without addresses and tokens. Test runs the program for real, on an invented meeting."

    public static let commandGuide = URL(string: "https://github.com/ofcRS/kleoth/blob/main/docs/after-meeting.md")!

    private static let retryHours = Int(AfterMeetingRetry.delays.reduce(0, +) / 3600)

    /// "6,000" on every Mac: the texts are English.
    private static func number(_ value: Int) -> String { value.formatted(.number.locale(Locale(identifier: "en_US"))) }
}
