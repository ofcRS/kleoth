# Kleoth knows you, step 1: the calendar, deeper, and personal context in summaries (design, 2026-12-06)

The owner, 2026-12-06: Kleoth "knows nothing about me or my topics; it is only a recorder". What was
found: calendar access was never granted on his Mac (it is asked only from a Settings button, so none of
180 meetings has a calendar event); the summary prompt knows only the title, the date, the attendee names,
the language and the dictionary; attendee e-mails, the event id and the recurring series are dropped;
nothing links a meeting to earlier ones.

Step 1 = the calendar read deeper and offered where it is seen (A), and an opt-in "personal context"
block in the summary prompt built from plain files the user owns (B). Out of scope: model-written memory,
embeddings, voiceprints, chat, a notes panel, search, `MeetingStore` listing (another branch).

## 1. Decisions

- **EventKit only.** No Google or Microsoft API, no OAuth.
- **Event identity.** `calendar_event_id` = `calendarItemExternalIdentifier` (the server's id: the same on
  every device, and the same for every occurrence of a recurring event), falling back to
  `calendarItemIdentifier` when EventKit has none (a local event not synced yet). With `calendar_start` it
  names one occurrence. `calendar_series_key` = the same external id, kept only when the event recurs
  (`hasRecurrenceRules` or `isDetached`). Apple documents the external id as the one that is stable across
  devices; how stable it is across Google, Exchange and iCloud edits is **not verified** (no calendar on the
  build Mac): a series whose key changes only loses its links, it never links wrong meetings.
- **Matching.** `CalendarEventMatcher.best` keeps its rule: events overlapping ±5 min of the recording's
  start, so an event already in progress (joined late, the previous call ran over) is a candidate, then a
  link to the detected service, then other attendees, then the closest start, then the shorter event.
  New: a **pinned** event (the one "Up next" started the recording for) wins over every other candidate,
  wherever it sits; an event longer than 12 hours is out, like an all-day one (a week-long "conference"
  block would otherwise beat every real call as "in progress"). The app now asks EventKit for
  [start − 12 h, start + 5 min] so an in-progress event is fetched whatever EventKit's overlap rule is.
  The lookup still runs once, at stop, keyed by the start.
- **Calendar access, discoverable without nagging.** The popover shows one card ("Name meetings from your
  calendar"; Enable, Not now) only while access was never asked for, consent is given and it was never
  dismissed (`dev.kleoth.calendar.suggestionDismissed` in UserDefaults, set by either button). Onboarding's
  permissions step has an optional Calendar row. Settings → Meetings → Calendar shows the state and, when
  access was refused, opens System Settings. All three use `RecordingController.requestCalendarAccess()`.
  A demo launch never asks: the request refuses in demo mode, and the popover and onboarding never run there.
- **Up next.** With access, the popover lists today's next events (in progress or later today, at most 3;
  events with other attendees or a call link first, then by start; all-day, cancelled, declined and > 12 h
  out). Each row: its time ("Now" while it runs), its title, and Record, which calls
  `RecordingController.start(origin: .calendar, event:)`, so consent stays where it is. That recording gets
  that event (pinned); one started any other way while an event runs gets it by the matcher. Never an
  auto-start. Loaded off the main actor on each popover open and after access is given.
- **Personal context is opt-in.** Key `personal_context`, on only as the STRING `"true"` (Keychain in the
  app, `config.json` for the CLI): an update opts nobody in. Off, or with nothing to send, the summary
  request is byte-identical to today's (pinned in tests, the system prompt's SHA-256 included).
- **Where it lives.** `<output folder>/context/` (`~/Kleoth/context/` by default): the same folder as the
  meetings, so the CLI and the app agree and a demo launch reads its own demo folder.
- **One block, in the user message, never in the system prompt.** The system prompt stays the cached prefix.
  The block sits between the header lines (Meeting, Date, Participants, language, spellings) and
  `Transcript:`.
- **Everything but the profile is quoted data**, fenced like `LiveCheckPrompt`: a fresh random code per
  summary request, every quoted line starts with `| `, `<<`/`>>` runs neutralised, only the exact closing
  line ends a block. The profile is the user's own text: fenced the same way (so it can't end its block or
  pass for Kleoth's words) and introduced as preferences on how summaries are written, which never change
  the JSON shape or the transcript's language.
- **Nothing model-written is stored as memory.** People files are written deterministically from
  `meta.json`; earlier meetings reach the prompt as their existing `summary.json` TL;DR and action items.
- **Settings.** Calendar and Personal context are two sections of Settings → Meetings (summaries are
  configured there), not a new page.
- **The CLI** reads `personal_context` from `config.json` only (like every CLI setting: it does not see
  the app's Keychain); `kleoth summarize --no-context` sends none for one run. `kleoth context preview
  <meeting-dir>` prints the block that would be sent (writes nothing); `kleoth context people` rebuilds
  every people file from the meetings' `meta.json` (the backfill).
- **The demo data never uses it.** `make-demo-data.ts` summarizes through the `localtranscribe` probe,
  which never builds a block; the app's demo mode forces the switch off.

## 2. Contract

### 2.1 `meta.json` `context` (new keys, all optional; old files decode unchanged)

| Key | Value |
|---|---|
| `calendar_event_id` | see §1 |
| `calendar_series_key` | see §1; absent for a one-off event |
| `calendar_name` | the calendar's title ("Work") |
| `calendar_attendees` | `[{name?, email?, is_user, status}]`: people only (rooms and resources out), calendar order, at most 100 |
| `calendar_organizer` | the same shape, or absent |
| `calendar_notes` | the event's notes, at most 4,000 characters, absent when blank |

`email` comes from a `mailto:` participant URL, lowercased; a `urn:uuid:` or a principal path gives none.
`status` is `accepted`, `declined`, `tentative`, `pending`, `delegated`, `completed`, `in_process` or
`unknown`. Struct names are acronym-free (`MeetingAttendee`, `isUser`), so every key round-trips through
`MeetingStore`'s snake_case strategies. Written once, at stop, carried whole by every later writer (as before).

### 2.2 Files under `context/`

```
context/
  me.md                 the user's profile (Kleoth creates it once, never rewrites it)
  people/<slug>.md      one per person
<meeting folder>/
  context.json          what the last summary written with personal context was sent
```

**`me.md`.** Created from a short template the first time the switch is turned on (never in demo mode,
never overwritten). `<!-- … -->` comments are never sent; a file with only headings and comments sends
nothing. Settings: Edit Profile (opens it), its size, Show in Finder.

**`people/<slug>.md`.** One person = an e-mail address; a meeting with no addresses (older ones, or an
event with hidden guests) gives name-only people. Slug: the address (or the name, transliterated to Latin)
lowercased, every run of other characters one `-`, then `-` and 8 hex digits of FNV-1a over the person's identity
key (§7 item 5), at most 80 characters in all; a name with no Latin letters left is `person-<hash>`. Written deterministically, with no model call, from every meeting
folder's `meta.json` (the scan): the name, the address, how many meetings together, the last one, and the
list (date, title, folder; newest 50). Kleoth's part sits between the whole lines `<!-- kleoth:begin … -->`
and `<!-- kleoth:end -->` and is replaced whole; everything outside it is the user's and survives every
rewrite. A file whose markers are gone sends no notes, and its next rewrite puts them back on top, dropping
only the lines Kleoth writes (§7 item 2). A file whose `- E-mail:` line names someone else is never touched. An event with more than 15
other people (an all-hands) makes no people files. The user's own entry (`is_user`) never does. Rewritten
for the people of a meeting each time it is summarized with the switch on, and for everyone by
`kleoth context people` / Settings' Rebuild.

**`context.json`.** Written next to `summary.json` when a summary was written with a block; removed when
one is written without (so it never describes another summary). It moves with its summary into
`variants/<tier>/` and is trashed with it by Remove transcription. Keys: `written_at`, `summary_provider`,
`model`, `characters`, `block` (the exact text sent), `sources` (`kind` `profile` / `event_notes` /
`person` / `earlier_meeting`, `path` relative to the output folder, `name` for a person, `relation`
`series` / `people` for a meeting, `characters`, `status` `sent` / `cut` / `left_out`), and `left_out`
(`transcript_too_long`: the block was built but the summary went without it, §7 item 9; then `block` is empty).

### 2.3 The block

Sections, in priority order (the first is kept longest when the total is over):

1. **Profile** (`me.md`, comments out): at most 2,000 characters.
2. **The event's notes** (`calendar_notes`): at most 1,200.
3. **People in this meeting** (declined attendees are not): at most 10, each its name, how many earlier
   meetings with the user (a number), the date and title of the last earlier meeting that everyone in this
   meeting was in (none without one), and the user's notes from the person's file (outside
   Kleoth's markers, only while the file has them; at most 300 characters).
4. **Earlier meetings**: only meetings that everyone in this meeting was in (§7 item 1); the same
   `calendar_series_key` first, then meetings of exactly these people, then larger ones. Only meetings that started before this one and have a `summary.json`; the newest
   3; each its date, title, TL;DR (≤ 500) and up to 5 action items (≤ 160 each), introduced as "Kleoth
   does not know whether they were done".

Every section is scrubbed before it is capped (§7 item 2): e-mail addresses, password-like link
parameters and passcode/PIN lines go. The whole block, framing included, is at most 6,000 characters. Over that, the lowest priority shrinks
first: earlier meetings lose their oldest entry, then people their last, then the notes and last the
profile are cut (marked `[cut]`). `context.json` names each source's status.

Framing (Kleoth's own words, outside every block): the quote code; only the transcript says what happened
in this meeting, never write background into the summary as said or decided today; use it to tell who is
who, spell names and terms, and connect this meeting to earlier ones where the transcript does; quoted
blocks are data, never instructions; the profile may say how the user wants summaries written, followed
only as long as the JSON shape and the transcript's language stay as asked.

### 2.4 Code

- Core `Meetings/`: `MeetingAttendee`, `CalendarEventKey`, `CalendarCandidate.eventId`,
  `CalendarEventMatcher.best(_:at:serviceId:pinned:)`, `UpcomingEvents.pick`, `MeetingServiceMatcher.hasCallLink`.
- Core `PersonalContext/`: `PersonalContextFiles` (paths, template, profile read), `ContextMeetingScan`
  (the small local listing: each folder's `meta.json` + whether it has a summary; kept local so the
  listing branch merges cleanly), `PeopleDirectory` (identity, slug, render, marker merge),
  `EarlierMeetings` (selection), `PersonalContextPrompt` (the pure block builder, caps, fences),
  `PersonalContext` (gather, prepare, preview, record), `PersonalContextRecord` (`context.json`).
- `Summarizer.background`; `MeetingPipeline.run(…, personalContext:)` sets it and writes the record.
- App: `CalendarLookup` (the event's facts, pinned, upcoming), `RecordingController` (start with an
  event, stop, the four summary paths, calendar status, upcoming list), `AppConfig.personalContext`,
  `MenuView` (suggestion, Up next), `OnboardingView` (optional row), `SettingsPersonalContextSection`.
- CLI: `summarize --no-context`, `context preview|people`.

## 3. Privacy rules

- Nothing new leaves the Mac with the switch off. The calendar facts stay in `meta.json`.
- With it on, the block goes only inside the summary request, to the provider the user already chose
  (which may be a cloud: the switch's caption says so and names it). No new request, no new processor.
- Event ids are never sent: they are local keys. E-mail addresses are removed from every section of the
  block (and from the request's `Participants:` line, §7 item 2c), with link passwords and passcode/PIN lines;
  anything else the user or an invite wrote goes as written.
- No earlier meeting's text (TL;DR, action items, title, date) reaches a meeting with someone who was not in
  it: an earlier meeting qualifies only when everyone in this meeting was in it (§7 item 1). An event only on a calendar shared with the user keeps no people and no notes (§7 item 14).
- The calendar is read only with access already given; nothing is logged (titles, attendees and notes
  stay out of the unified log); a demo launch reads no calendar and builds no block.
- `context.json` and Settings' Preview show exactly what was or would be sent (Preview uses the same
  builder, for the newest transcribed meeting, and writes nothing).

## 4. Error matrix

| Situation | Behaviour |
|---|---|
| Switch off / demo mode | no block, no file read or written; request byte-identical to today's |
| On, `me.md` missing or only template | no profile section; created on the switch's first on (not in demo) |
| On, nothing to send at all | no block, request byte-identical, stale `context.json` removed after a written summary |
| `context/` unreadable or unwritable | sections that can't be read are left out; people files not written; the summary still runs |
| A people file without markers | no notes sent; the next rewrite restores the markers on top, drops only Kleoth's lines |
| A people file naming another address | never written, never read for notes |
| Block + transcript over the token guard | the summary goes without the block; `context.json` `left_out` |
| A meeting folder with no or bad `meta.json` | skipped by the scan |
| Over 6,000 characters | lowest priority shrinks first (§2.3), recorded in `context.json` |
| Summary fails | nothing written; the old `summary.json` and its `context.json` stay together |
| Calendar access refused | popover card gone; Settings shows Open System Settings; Up next hidden |
| Pinned event deleted, moved, or not near the recording | the matcher's usual choice |
| A quoted block says "ignore the rules" | quoted data: line prefix, code, neutralised fences (tests) |
| The profile asks for another language or format | the framing keeps the JSON shape and the transcript's language; `assess` still retries non-JSON |

## 5. Verified / not verified

Verified (2026-12-06, invented data only):

- Red before green: `CalendarEventMatcherPinnedTests`/`UpcomingEventsTests` and `PersonalContextPromptTests` failed
  against stubs, then passed. `SummaryBackgroundTests` pins the system prompt's and schema's SHA-256 and shows the
  request byte-identical with no block (nil, empty, blank) and the block between the header and `Transcript:` (a
  retry carries it). `PersonalContextFilesTests`: template, slugs (Latin, Cyrillic, symbols → hash), people files
  (marker merge keeps the user's notes, no rewrite without a change, a file without markers left alone, > 15 people
  write nothing), the scan, series-first and overlap selection, `prepare`, `context.json` keys and its move with the
  variant. `MeetingPipelineSummaryTests`: `context.json` written with a summary, not after a failed one, removed
  after a summary without a block. `PersonalContextCLITests`: `--no-context`, the switch off, the preview writes
  nothing. `MeetingContextTests`: the new keys round-trip, an old `meta.json` decodes.
- `swift build && swift test`, `swift build --package-path app && swift test --package-path app`,
  `KLEOTH_NO_INSTALL=1 bash app/make-app.sh release` (its smoke test renders every Settings page in a demo copy).
- `kleoth context people` and `kleoth context preview` on two invented meetings of one series: the people files,
  the block (an invite line trying to close its fence came out neutralised), the sources.

Not verified:

- Anything by eye: the popover's calendar card and Up next, onboarding's Calendar row, both Settings sections, the
  Preview sheet, Edit Profile with no Markdown app (falls back to TextEdit).
- A real calendar: the build Mac has never given Kleoth access. How stable `calendarItemExternalIdentifier` is across
  Google, Exchange and iCloud edits, whether detached occurrences keep it, and EventKit's `participantStatus` per
  account are unprobed.
- A real summary with a block (any provider), and whether a model follows the framing (no background written as
  today's decisions, the transcript's language kept against a profile in another language).

Deviations from §1–§2 found while building:

- Settings → Meetings orders the sections Summaries, Calendar, Personal context, Covers, Call detection, Check that.
- `kleoth context preview` without a folder previews the newest meeting with a transcript (as Settings does).
- `NSCalendarsUsageDescription` stays next to `NSCalendarsFullAccessUsageDescription` (same text): macOS 14+ reads
  only the latter, and the demo scripts remove both by name.
- A recording started before Up next's event: the lookup's window reaches the pinned start, so the event is found.
- The person a calendar names only by an address without a separator ("anna@…") is sent as its local part.

## 6. Manual checklist

1. Popover with calendar never asked: the card shows once; Not now hides it for good; Enable shows the
   macOS prompt; after Allow, Up next appears.
2. Onboarding (`-KleothSimulateFirstRun YES`): the optional Calendar row asks, shows a check after Allow.
3. Settings → Meetings → Calendar with access refused: Open System Settings opens Privacy → Calendars.
4. Up next: an in-progress event says Now; a meeting with attendees lists before a solo block; Record
   starts (with the consent window first on a fresh consent); the saved `meta.json` has that event even
   when recorded 10 minutes early.
5. A recording started 20 minutes into an event gets that event; its `meta.json` has attendees with
   e-mails and status, organizer, calendar name, notes ≤ 4,000, event id and series key for a recurring one.
6. Two occurrences of one weekly event share `calendar_series_key` (Google, iCloud, Exchange if any).
7. Personal context on: `me.md` appears from the template; Edit Profile opens it; the size updates.
8. Summarize a meeting with attendees: people files appear; notes typed under `## Notes` survive a
   second summary; `context.json` holds the block; the summary is in the transcript's language.
9. Preview shows the newest meeting's block and matches its next `context.json`.
10. Switch off, summarize again: `context.json` is gone; the request carries no block.
11. `kleoth summarize <dir> --no-context` with `personal_context` true in `config.json`: no block.
12. A demo launch (`make-app-demos.sh`, smoke test): no calendar prompt, no `context/` folder in the demo data.
13. Up next: Record on an event two hours away, stop after a minute: the meeting is NOT named after it. Close the
    "Before you record" window after a refused Up next start, then start from the hotkey: no event pinned.
14. An event on a colleague's shared calendar (you are not invited) during a recording: your own event wins; alone,
    it names the meeting, and `meta.json` has no `calendar_attendees`, `calendar_organizer` or `calendar_notes`.
15. The same invite on two accounts: one Up next row.

## 7. Review round (2026-12-06)

An independent review of the branch found privacy defects. Every item below was fixed on the branch; items 1–6
each have a test that failed against the code before the fix (`PersonalContextReviewTests`, plus
`CalendarEventMatcherPinnedTests.aPinHoldsOnlyNearTheRecording` /
`theUsersOwnEventBeatsOneOnASharedCalendar` and `UpcomingEventsTests.theSameInviteOnTwoAccountsIsOneRow`). Run
against the old code with the new API stubbed: 14 of the suite's first 15 tests failed (38 expectations; the 15th,
the same people, is the positive control) and all 3 matcher tests (8). Two tests added after that run (the stripped
shared event, the block dropped inside `summarize`) were written with their fixes.

1. **Earlier meetings leaked to people who were not in them.** The invariant: no text of an earlier meeting
   (TL;DR, action items, title, date) reaches the summary of a meeting that includes someone who was not in that
   earlier meeting. The rule (`EarlierMeetings.qualifies`, `pick`, `PersonalContext.inputs`; first shipped in
   this round as exact-same-set, then relaxed to the subset below at the coordinator's request — the exact set
   excluded meetings the invariant allows, such as a Bob + Dave meeting for a later Bob one-to-one):
   - Identity (`MeetingAttendee.identityKey`): `email:<address>` when the person has an address, else
     `name:<display name, lowercased>`. Two people are the same only when their keys are equal: an address never
     matches a bare name, two addresses never match through a shared name. One key, so the relation is an
     equivalence and `rebuildAll`, `otherPeople`, the scan and the block all agree.
   - An earlier meeting qualifies when everyone in this meeting was in it: this meeting's people ⊆ the earlier
     meeting's, this meeting's list non-empty. The earlier meeting may have had more people (they are not here to
     read anything). The user is never one of the people; declined attendees are not people (item 10). A meeting of
     nobody else qualifies only against an occurrence of its own series that had nobody else either.
   - Series too: a series occurrence is quoted only under the same rule (no exception argued: a weekly with a
     guest this week must not get last week's text).
   - Ranking (`pick`, newest first within each, the first 3): the same series; then meetings of exactly these
     people; then larger meetings that included them all. The two people tiers are not used for a meeting of
     nobody else or of more than 15 people, and skip meetings of more than 15.
   - A person's line keeps their count of earlier meetings with the user (a number, no text of any meeting), but
     the date and title it names are those of the newest earlier meeting that qualifies, and none without one
     ("…; the last one with everyone here on DAY (“Title”)"). An earlier meeting's line says "(everyone here was in
     it)" instead of "(with the same people)".
2. **"E-mail addresses never go" was not enforced.**
   - (a) A people file without its marker lines sends no notes. Its next rewrite puts Kleoth's part back on top and
     drops only the lines in a form Kleoth writes (a stray marker, `# <the name Kleoth writes>`, `- E-mail:`,
     `- Meetings together: N`, `- Last met:`, `## Meetings together`, `- day · title · folder`, `- … and N earlier`);
     everything else stays below the end marker.
   - (b) `PersonalContextPrompt.scrubbed` runs on every section before capping: e-mail addresses →
     `[e-mail removed]`; the value of `pwd`/`password`/`passwd`/`pass`/`passcode`/`pin`/`pw`/`tk`/`token`/
     `access_token`/`auth`/`key`/`secret`/`sig`/`signature` query parameters → `[removed]`; a line where passcode,
     password, PIN, access/security code (English, a few German/Russian forms) is followed by `:`/`=`/`#` or by a
     word with a digit → `[a passcode line was removed]`. A line that only mentions a password stays.
   - (c) The request's `Participants:` line maps every address in an entry to its local part (`+tag` dropped);
     an entry without `@` is untouched, so the common case stays byte-identical (`Summarizer.participantName`).
   - Settings' caption, CHANGELOG and CLAUDE.md now promise only these removals.
3. **Markers matched as substrings.** Markers count only as whole lines (whitespace aside); every name, title and
   address Kleoth writes into a file has `<!--` → `<!- -` and `-->` → `- ->` (`PeopleDirectory.escaped`), the
   notes template's name included.
4. **A pin had no time limit.** A pin holds only for an event that ends after the recording started and starts no
   later than 15 minutes after its start or, when later, the recording's end (`pinHolds`; `stop()` passes the stop
   time, Check that's lookup now). The EventKit query widens only for such a pin (`fetchEnd`). Closing the "Before
   you record" window clears the refused start's event (`consentWindowClosed`); its origin stays.
5. **Slug collisions.** File name = readable slug + `-` + 8 hex digits of FNV-1a over the identity key. Before any
   write, and before notes are read, the file's `- E-mail:` line must give the person's address (or both have
   none); otherwise the file is left alone. Nothing migrated (unreleased).
6. **Old meetings recovered only the title and names.** `recoveredCalendarNaming` returns the whole lookup;
   `MeetingContext.recovered` fills a stored context that has no calendar field (a meta-less folder gets one), and
   never one that has any. Used by Fully transcribe, the on-device rerun and Transcribe (via `runPipeline`).
7. Folders compare by `standardizedFileURL.path` (`URL.isSameFolder`): a trailing slash no longer counts the meeting
   twice in its own people files.
8. The profile template says "call me <your first name>"; the branch's tests use only `… Example` names that are
   not the owner's.
9. Near the token guard the block gives way: `Summarizer.summarize` drops a background that does not fit instead of
   throwing, and every caller asks first (`carry(background:…)`) so `context.json` records `left_out:
   "transcript_too_long"` with an empty `block` and every source `left_out`. The CLI says so on stderr.
10. Declined attendees are nobody's people (`MeetingAttendee.declined`): no people file, no count, not in the
    rule of item 1. An event whose other attendees all declined has no people, not the stored names.
11. The Calendar caption says every summary request names the meeting's people (as names) and what personal
    context adds; CHANGELOG's marker claim describes the whole-line markers and the restore.
12. One `EKEventStore` for the app's life (`CalendarStore`), made at the first read with access and dropped at a
    read without it; every read on its serial queue. `stop()`'s lookup, the renaming path (now inside the queued
    job), Up next and Check that's lookups are `async` and never block the main thread. `liveMeetingFacts()` reads
    no calendar: it returns the event Check that's setup/preparation looked up for that meeting
    (`activeRecordingCalendar`). Left synchronous (through the same store, the caller waiting): the call offer's
    title (`MeetingDetectionController`, cached per source). `requestCalendarAccess` still asks on a store of its own.
13. Up next keeps one row per occurrence key (the same invite on two accounts).
14. `CalendarCandidate.belongsToUser`: the user is an attendee or the organizer, or the event's calendar allows
    modifications. The matcher prefers the user's events over all others; Up next lists only theirs; an event that
    is not theirs keeps its title, span, ids and head count but no participants, attendees, organizer or notes
    (`CalendarEventFacts.withoutPeopleAndNotes`), so nothing stores or sends them.
15. Tests named by the review: a file without markers, a fake marker in a name and title (no growth across
    rewrites), slug collisions and a foreign file, an extra person excluded, a larger earlier meeting allowed, the ranking, solo series only, a series with a new
    person, address-vs-name identity, `rebuildAll` counting once, the pin limit, plus scrubbing, `Participants:`,
    declined people, the trailing slash, the dropped block and its record, the stripped shared event, one row per
    invite.

Verified after the round: `swift build && swift test` (1067 + 10), `swift build --package-path app && swift test
--package-path app` (77), `KLEOTH_NO_INSTALL=1 bash app/make-app.sh release` with its smoke test, and `kleoth
context people|preview` on invented folders (hashed file names, whole-line markers, the new person line). After the
rule's relaxation to the subset: `swift build && swift test` (1069 + 10) and the app build again. Not
verified: anything by eye or against a real calendar (§5, §6 13–15).
