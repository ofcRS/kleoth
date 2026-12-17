# Covers: six looks, a rating, and the owner's taste

Status: binding. Branch `feature/cover-looks`, 2026-12-16.

Supersedes parts of `2026-09-24-meeting-illustrations.md` (marked there): the scene step (its §3.3
and prompt revisions 4–5), the four styles and the image prompt (§3.4), the style setting (§4.5).
Everything else in that document stands: the order of a draw, the engines, the queues, the sensitive
skip, the Trash rule, the band and the tile.

## 1. Why

The covers drew a gentle metaphor with cute animals, whatever the meeting was about. Nobody could look
at one and say which meeting it belonged to. The old scene step was told to leave out every product,
brand and place, so the pictures could not show them.

The owner looked at three rounds of experiments and asked for three things:

- pictures that say what the meeting was about, with several of its topics and not one keyword;
- all the looks they saw, one picked at random per meeting;
- to be asked what they think of a cover, and to have the answer used.

## 2. The looks

`CoverStyle`, six cases. The raw value is the stored id (`cover_style`, `cover.json`'s `style`,
`--style`).

| Id | Name | Topics | Lettering | What it is |
|---|---|---|---|---|
| `free-hand` | Free hand | one | none | one impossible object or scene, a different artist every time |
| `one-set` | One set | 2–5 | none | the main topic in a centre square, the others on smaller pieces beside it |
| `one-set-words` | One set with words | 2–5 | one word per topic | the same set, each piece with its keyword |
| `one-story` | One story | 2–5 | none | one event in which the other topics act on the main one |
| `film-poster` | Film poster | one | one title word | one icon, printed as a film poster |
| `brand-world` | Brand world | one | real logos only | the subject at giant scale in a real place, the brands built into it |

`animation`, `illustration`, `sketch` and `clay` are no longer choices. A record that carries one keeps
decoding, showing and being named (`CoverStyle.displayName(forStored:)`); as a setting each reads as
Random. No existing cover is ever redrawn by itself.

### 2.1 Which look a cover gets

1. A look named in New Cover ▸, or with `--style`, wins.
2. Else the look pinned in Settings → Covers.
3. Else Random: `CoverStylePicker.pick`, a pure function of what was drawn, what was rated, and one
   injected number in 0..<1.

Random:

- **Left out:** the looks of the last two covers drawn in this meetings folder (by `created_at`), the
  look of the cover this one replaces, and every look the owner disliked on this same meeting (§4.3).
  If nothing is left, the last-two rule gives way first, then the disliked looks; the look being
  replaced is left out as long as any other exists. Every rule leaves out a whole family: One set and
  One set with words are one picture but for the words, so either leaves out both (§11). A set whose
  words could not be lettered is recorded as One set, which is what was drawn.
- **Weight:** `2^(m − 3)`, where `m` is the mean of the look's stars with two imaginary 3-star ratings
  added, so one rating nudges and ten decide. A look rated 5 many times weighs up to 4, one rated 1 many
  times down to 1/4. No ratings: every weight is 1.
- **Floor:** each look still in the draw keeps at least 5 % whatever its stars, so no look disappears.

Ratings are read from every meeting's feedback file (§4.2), for all covers ever rated, replaced and
removed ones included.

## 3. The scene step

One call to the summary provider per cover, as before, with a longer brief. `CoverPlanner.plan` does
the whole step: read the meeting, read its neighbours, pick the look, ask, check the names. `draw` and
`kleoth illustrate --dry-run` both go through it.

### 3.1 The prompts

`CoverScenePrompts` holds the experiments' texts as Swift string literals (never `Bundle.module`):
a shared part for the one-topic looks and one for the many-topic looks, plus one block per look. The
words are the experiments' with these changes: every example inside them is invented; a poster's word has
at most seven letters when there is a choice, and is never a piece cut from a longer word; an icon that
drew a name stands for nothing but that name (the first live run put one on a neighbour's unrelated
topic). One set and One set with words share a prompt; only the image prompt differs.

The answer is strict JSON, its fields in working order: `sensitive` first, then the thinking
(`subject` + `associations`, or `topics` + `stage`), `idea`, `hero`, and last `scene` and `look`. The
one-topic schema also has `word`.

The user message, in order:

1. `Title:` — the title on the meeting page, then ` — ` and the summary's own title when it says
   something else. (Before: the summary's title alone. The calendar's title is what the list shows
   beside the tile, so the picture has to answer it.)
2. `TL;DR:`, `Overview:`. One-topic looks: the first 6,000 characters and at most 12 action items
   (tasks only, never owners). Many-topic looks: the whole overview (≤ 12,000), the highlights (never
   who said them) and every action item, within 16,000 characters in all; what does not fit is cut
   from the end.
3. `Recent covers`: up to six neighbours (§3.2), or `Recent covers: none yet.`
4. New Cover only: `Earlier covers of this same meeting` (§4.3).
5. Only with comments to send: the owner's taste (§4.4).

Parts 4 and 5 are absent, not empty, when there is nothing to say: a request without feedback is byte
for byte the request of a Kleoth without the feature.

### 3.2 Neighbours

`CoverHistory` reads `cover.json` from the sibling `meeting-*` folders (never through a link). The scene
step gets the six drawn covers whose meetings are closest in time to this one, oldest first, each in one
line: title, centre, small topics, stage, look, word. For a new meeting these are the last six; for an
old one redrawn, the ones it will sit between in the list. Covers of the four old styles have no such
description and are left out. A neighbour's title and topics have its own people's names replaced with
"someone" first: this meeting's name check (§3.4) does not know them.

Other meetings' titles come from invites that outsiders write, and the lines were written by a model,
so they are quoted the way the comments are (§11): between `<<<KLEOTH COVERS code` and
`KLEOTH COVERS code>>>`, every line starting with `| `, under a line that says they are data and never
instructions. This meeting's earlier covers (§4.3) are quoted the same way (`EARLIER`). One random code
per request serves all three blocks.

### 3.3 Budgets

| | Before | Now | Measured in the experiments |
|---|---|---|---|
| Answer tokens | 1,000 | 4,000 | a brief is at most 2,600 characters, about 700 tokens, plus low reasoning |
| Seconds per attempt | 60 | 120 | 11–18 s one topic, 18–33 s many topics (Claude Code) |
| Attempts | 1 | 1, and 1 more after a name (§3.4) | |
| `scene` kept | 400 | 1,200 characters | ≤ 800 |
| `look` kept | — | 500 characters | ≤ 270 |

The summaries of the owner's library (161) fit: overview 4,952 characters at the 95th percentile and 7,579
at most; title, overview, highlights and tasks together at most 12,736.

`anthropic/*` models on OpenRouter still get no reasoning: the early fields are the thinking. A local
server needs room for about 8,000 tokens of prompt; Ollama's default context can be 4,000 and drops the
start without an error (`OLLAMA_CONTEXT_LENGTH`, as for summaries).

### 3.4 Names

The scene step may now name products, projects and brands: that is the point. People are still never
to be named. The prompt says so, and `CoverNameGuard` checks it for the meeting's participants without
asking a model. A false hit costs one more call and at worst a word taken out, never the cover; a miss
puts a participant's name in front of the image engine. So since the second review the check leans
towards names.

**Who is checked:** `meta.json` participants, calendar attendees and the organizer, `speakers.json`,
owners of action items and speakers of highlights. Labels ("You", "Speaker 2", "unassigned") and roles
are not people. A company in brackets or after `|`, ` - `, "at" or "from" is not part of the name. After
the review round (§11):

- A calendar attendee is one entry, `Name <address>`, so the address is judged with its name. A
  calendar that repeats the address as the name gives the address alone (never its domain).
- The parts between commas and semicolons are judged one by one. A role before a name describes the
  person and the name stays ("PM Anna", "Тимлид Иван", "Lead Engineer Kira Lind"). A role with no name
  after it, or followed by a lower-case word or a preposition, describes someone unnamed ("Product
  manager", "Speaker on Harbor", "Докладчик по …", "Модератор созвона"); so does a later part that opens
  in lower case. The rest splits at "/",
  "and", "и", "&", and a piece holding a team, a list, a bot, a room or a plural role (engineers) is
  left out: "Anna Petrova, Team Lead" is Anna Petrova, "Мила и команда" Мила, "Petrova, Anna" both
  words. A word of two to four capitals beside lower case is an initialism (QA, KPI), not a name; a
  longer one is a surname (Jean DUPONT). A display name
  with no person in it (iOS Team, Release managers, a notetaker, Claude Code) is nobody, and so is its
  address.
- Summaries and renamed speakers put names in brackets after a label ("Them (Kira)", "QA (Mila and the
  team)"): there the brackets are read as people. In participants and calendar names they hold a
  company and are dropped.
- An address counts beside a display name only when one of its parts agrees with the name, or when the
  name is in a script that can't be compared with it (王伟 <wei.wang@…> gives both). Alone, it counts
  when it reads like a person's (anna@, anna.petrova@, joao.da.silva@ without "da"). Parts under three
  letters never count (ml@, ai@). A team, a list, a reply service or any service or tool word anywhere
  makes the address a list, and nobody (support.team@, no-reply@, ios@, info@, lighthouse-eng@,
  acme-support@, support.acme@): a list named after a product never makes the product a name. A
  person's role in it is dropped (kira.cto@ gives Kira). Only a service word that is also a given name
  may open a person's address (dev.patel@ gives Dev and Patel; lighthouse-dev@ is a list). A display
  name holding a team or service word is nobody too ("Acme Support", "Lighthouse Engineering").

**Where:** everything the image engine would get — scene, look, the words to letter and the icons they
are lettered on.

**How:** whole words, so "Annapurna" is not Anna; a name inside a compound with its own capital counts
("AnnaBot", the someoneBot when taken out). Possessives and accents do not matter. A Cyrillic name is
compared in its usual Latin spellings and a Latin one with a Cyrillic word (Юлия: Yulia, Yuliya, Iuliia,
Julia; from two letters, so Макс is Max and Ян is Yan, Ian or Jan). Within Latin, spellings of one name
are matched from four letters (Yulia and Julia, Sasha and Sacha), so Ian is never Jan and Kat never Cat.
A word is let through only where it plainly reads as a word:

- In lower case, a name of six letters or more counts when spelled exactly so or in the other script
  ("a jar labelled petrova"), never when it is also a word ("aloe vera", "a gene map", "destiny",
  "роман" the novel); a shorter one is too often a word ("rice", "sunny", "anna").
- A surname that is also a word does not count where a sentence opens ("Stone steps lead up"); a first
  name does ("Max holds a lamp", "Rose petals fall" with a Rose in the meeting).
- A given name that is also a place or an adjective (Roman, Victoria, Milan, Jordan, Asia) is a name,
  except where it reads as the place or the adjective: after "a", "the" and the like ("a Roman mosaic",
  "the Roman Empire", "the Milan skyline"), before a noun it so often goes with ("Roman numerals",
  "Victoria Station"), or, for a place, after "of", "in", "over", "across" and the like ("a map of
  Asia", "a sunset over Milan"). "By Roman", "for Victoria", "Roman holds…" are names.
- Two letters in a sentence count only written as a name is (Li, never LI or AI).
- The days, the holidays and the months' short forms that are nobody's name are matched only as
  written.

Lettered words have no sentence around them, so every spelling counts there, a place or an ordinary
word included (ROMAN for Роман, MAX for Макс, AI for a participant called Ai).

**On a hit:** one more call with a line that names the rule and the words; its own 120 s; both calls'
costs are added. If the second answer names someone too, or the second call fails, the names are taken
out of what is drawn: "someone" in the scene and the look, and a lettered name not lettered (a poster
then has no title; a set loses all its words and is One set). Lettering is never turned into
"someone": the clause that names it goes with it ("titled ANNA", "with the word ANNA in huge letters
across the top", "; its title, ANNA, glows in neon", "“ANNA” in huge letters"), a sign or a banner
stays without its word, and a quoted name goes wherever it is. The image prompt then says no text. A
plain mention ("Anna holds a lamp") becomes "someone". The cover is drawn. A false hit so costs
one more call at most, never the cover, and a real name still never reaches the image engine. A
cancel still cancels.

**Not sent but stored** (`subject`, `topics`, `stage`, `hero`): a hit there is replaced with "someone".

Known limits: a nickname that is not in any list (Sasha for Alexander), a person talked about who was
not there, names in scripts other than Latin and Cyrillic as the model would spell them, a surname that
opens a sentence and is also an ordinary word ("Stone steps…" with an Anna Stone), a name in lower case
that is also a word ("vera"), a given name that is also a place used after "of" ("a portrait of
Victoria"), a short surname in capitals beside lower case ("Jean KIM" reads as an initialism), and a
person of another meeting named in one of the owner's comments. The prompt rule is the only guard for
these. Leaning towards names has its own cost: a meeting about AI with a participant called Ai loses
the lettered AI, and "Rose petals fall" with a Rose in the meeting asks once more.

### 3.5 Lettering

Only two looks draw words. A word is made upper case, Latin, letters and digits only, 2–12 characters.
One set with words needs one usable, different word for every topic; otherwise the cover is drawn
without words and recorded as `one-set`, which is what it is. A poster without a usable word is drawn
without a title.

### 3.6 Sensitive

As before, for every look: the first field is `sensitive`, "when unsure: true", the rest is empty, no
image call is made, and `cover.json` says `skipped` when there was no picture. The look picked for a
skipped meeting is not recorded and does not count as drawn.

### 3.7 The image prompt

`CoverPrompt.imagePrompt(for:)`: the experiments' template (`A wide 16:9 picture that fills the whole
frame. ‹scene›`, `Look:`, `Composition:`, then the lettering rule). The composition depends on the look
(one subject, set, story), and so does the rule (none, the poster's word, real logos only, one word per
thing). It never contains the owner's comments. Codex is asked for 1536×864, as in the experiments
(before: 1536×1024, and the crop took a fifth of the picture's height).

## 4. Rating and feedback

### 4.1 The row

Under the cover on the meeting page: "Rate this cover", five stars, then, once a star is chosen, "What
do you like?" and "What don't you like?", both optional, with Save and Not now.

- Shown for a `drawn` cover in one of the six looks, whose picture is `cover.jpg`, while covers are on.
  Never for skipped or removed covers, covers from before this version, a dropped-in `cover.png`, or in
  demo mode.
- Stars alone are enough. After Save the row shrinks to the stars, with Edit.
- Not now hides it for that cover; "Rate This Cover…" in the cover's menu brings it back.
- New Cover while a star is chosen but not saved saves it first.
- Never a notification, an alert, or a question in the pill.
- Keyboard: the stars are one control, arrow keys and 1–5 set it; Return in a field saves; Escape is Not
  now (Cancel while editing). VoiceOver: an adjustable "Rating" with "3 of 5 stars".
- The caption: "Kept with this meeting. Stars decide which looks come up more often; what you write goes
  to your summary provider with the next covers, never to the image engine."

### 4.2 `cover-feedback.json`

In the meeting's folder, beside `cover.json`, so it moves, syncs and goes to the Trash with the meeting.
Not inside `cover.json`: New Cover rewrites that file, and the rating belongs to the old picture.

```json
{
  "version": 1,
  "ratings": [
    {
      "cover_created_at": "2026-12-16T10:15:00Z",
      "style": "film-poster",
      "subject": "the lighthouse release",
      "hero": "a striped lighthouse",
      "look": "two-colour lithograph, black and orange",
      "stars": 2,
      "liked": "the big shape",
      "disliked": "too dark",
      "rated_at": "2026-12-16T10:20:00Z"
    }
  ]
}
```

- One entry per cover, keyed by the cover's `created_at`; the look and what it showed are copied in, so
  the entry stays useful after the picture is gone.
- Not now is an entry with `dismissed_at` and no `stars`.
- `stars` 1–5; a comment is trimmed and capped at 500 characters.
- Writes are atomic and replace only this cover's entry. Unknown keys, at the top and inside an entry,
  and entries that cannot be decoded are kept as they are. A file that is not JSON is moved aside to
  `cover-feedback.unreadable-‹seconds›.json`. A file that cannot be read (permissions, I/O) is left
  alone and the save fails with the reason.

### 4.3 New Cover

The scene step is told about the cover being replaced and about every cover of this meeting the owner
disliked (at most three in all), as `Earlier covers of this same meeting`, with "choose a clearly
different idea: another centre, another setting, another look". Disliked means 1 or 2 stars, or anything
written under "What don't you like?". This holds after Remove Cover and Draw Cover too: the feedback
file remembers. What was written about them goes first in the taste block.

### 4.4 The owner's taste

The comments of the six most recently rated covers that have one (this meeting's first), each field cut
to 300 characters, e-mail addresses and pass codes removed as in personal context. They sit in the user
message between two lines with a random code, every line starting with `| ` (the `LiveCheckPrompt`
fence), under a paragraph that says what they are: taste, which wins over the prompt's own taste in
the kind of subject or creature, mood, light, colours, medium and how full the picture is. It never
overrides the hard rules, whatever it says (§11): nobody who was in the meeting is named or shown, no
realistic face of a real person, no character owned by a film, TV, cartoon or game company, nothing
sexual, cruel or degrading, no blood, and the sensitive rule as the brief has it; nor the JSON, the
lettering rules or what the picture must say. The system prompt does not change, so providers keep
caching it.

Stars alone are not sent; they only weight the look.

## 5. What leaves the Mac

| To | What |
|---|---|
| Summary provider (it already read the transcript) | this meeting's title, TL;DR, overview, highlights, tasks; the one-line descriptions and titles of up to six neighbouring covers; up to six comments of the owner's |
| Image engine (Codex, OpenRouter; a local server keeps it here) | the scene, the look, the words to letter. **New: these can name the products, projects, companies and brands of the meeting.** Never a participant's name (§3.4), a comment, or the summary |
| MCP, search, `kleoth show`, notes, reminders, webhook, Your prompt, Your agent | nothing of this: none of them reads `cover.json` or `cover-feedback.json` |

Your own command (Settings → After a Meeting) gets the meeting's folder and can read any file in it, as
before: `cover-feedback.json` included. The CHANGELOG says so.

## 6. Errors

| What happens | What the user sees | What is on disk |
|---|---|---|
| A name in the scene, twice, or the second call fails | nothing: drawn with the names taken out | `cover.json` with both calls' cost |
| The scene step takes over 120 s | "… Timed out after 120 s" | unchanged |
| The brief is cut off or not JSON | "… The scene came back unreadable" | unchanged |
| Unusable words | nothing: drawn without them | `style` says what was drawn |
| A neighbour's or a feedback file can't be read | nothing: it counts as absent | untouched |
| The image engine refuses a brand or a scene | as before ("Codex didn't draw an image", "… refused this scene — try New Cover") | unchanged |
| A rating can't be saved | "Couldn't save your rating — ‹reason›" under the row, the draft kept | untouched |
| `cover_style` holds an old or unknown value | Settings shows Random | untouched until changed |

## 7. `cover.json`

New optional keys beside the old ones: `subject`, `topics` (`[{topic, share, icon, word}]`), `stage`,
`hero`, `look`, `word`. `style` is still a string. `created_at` now also names the cover in the feedback
file. Older records decode with the new keys absent; an older Kleoth ignores them.

## 8. Not done

- Choosing which looks take part in Random. Ratings do it, and one can be pinned.
- A place to read or delete all comments at once. They are in the meeting folders, and each is edited on
  its meeting's page.
- Learning from New Cover without a rating. It may mean "again", not "bad".

## 9. Checklist by hand

1. Settings → Meetings → Covers: the Look menu has Random and six looks; the captions say what goes
   where; VoiceOver reads the menu.
2. A new meeting with automatic covers on: the picture says what the meeting was about.
3. Five meetings in a row: no look comes twice within three.
4. The row: stars by mouse, by arrow keys, by 1–5; Save with Return; Edit; Cancel; Not now; "Rate This
   Cover…".
5. New Cover on a cover with "too dark": another look, another idea, lighter.
6. The row is absent for an old cover, a skipped one, a `cover.png`, and in demo mode.
7. A narrow window, light and dark, larger text.
8. A meeting called after a person ("1:1 with …"): no name in the scene (the cover's tooltip).
9. A personal meeting in each look: no picture.
10. A meeting whose invite has a team or a mailing list (iOS Team, ios@…): the cover is drawn at once, and
    `log stream` shows no second scene call.
11. The rating row while a meeting transcribes: typing stays smooth; a cover drawn by `kleoth illustrate`
    shows its own question after the app comes forward.

## 10. Measured (2026-12-16)

Codex draws, Claude Code (sonnet) writes the scenes, on copies of twelve real meetings outside the repo;
every picture was looked at.

- **Thirteen covers, no failure:** 47–94 s of drawing each, and 14–43 s more for the scene and the rest.
  Every look at least twice. Every letter right: thirteen words on three sets, two poster titles.
- **Random:** seven meetings in a row gave one set, free hand, film poster, one story, brand world, one set,
  free hand; no look twice within three.
- **The gate and the names:** a meeting of a sensitive kind came back `sensitive`, nothing drawn; a meeting
  with a person's name in its title got a scene that names nobody.
- **A comment, text only** ("too dark, I like animals", 2 stars, on another meeting's cover), two scenes
  without it and two with it: free hand went from one animal in two to two in two, both in sunlight; film
  poster from black and violet grounds to sunny yellow and sky blue in both, one of the two with an
  animal as the hero. Two scenes a side show a direction, not a rate.
- **New Cover on the disliked cover itself** (a dark one): One set with words in all three
  tries (four looks were in the draw: chance), an animal in the centre each time, on saturated colour
  instead of near-black. One of the three was drawn.
- **The row:** drawn in every state, light and dark, wide and narrow, without a window on screen
  (`KLEOTH_DEMO_SCRIPT=rating`). Driven by key events in a window that was never shown: Tab reaches the
  stars, arrows and 1–5 set them, other digits do nothing, Tab goes on to both fields, Return saves,
  Escape is Not now. Not seen: a click, the focus ring, VoiceOver, the running app.

## 11. Review round (2026-12-17)

An independent review of PR #57 found nothing that lost data or broke old files. What it found, and
what changed, each proved by a test that failed first and by mutation:

1. **The name check blocked ordinary words.** A mailing list in the invite ("iOS Team", ios@…) made
   "iOS" a name and failed every cover about iOS; Max blocked "Macs", Ian "Jan", Ася "Asia", Роман
   "Roman mosaic" and even "roman numerals"; ml@ and ai@ blocked "ML" and "AI". Now: §3.4's rules, and
   a hit never fails a cover (§3.4 "On a hit"). `CoverError.namedSomeone` is gone.
2. **It missed people.** One group word anywhere dropped the whole entry ("Anna Petrova, Team Lead"),
   and Latin variants were only caught inside a sentence ("Julia holds a giant lamp." for Yulia;
   "Sacha" for Sasha). Now: parts are judged one by one, and variants count where a sentence opens.
   Read locally over the owner's own library (nothing of it in the repo), the first fix still took
   products from summaries' descriptions ("the speaker on ‹product›") and a calendar's domain when the
   name was the address, and missed people in brackets ("Them (‹name›)") and one-word addresses. Those
   are fixed too, with invented cases in the tests.
3. **Neighbours were not quoted.** Now fenced (§3.2). The request without neighbours, earlier covers,
   comments or a name is pinned by SHA-256 against the PR's first version, per look.
4. **The two sets followed each other.** Now one family (§2.1).
5. **Comments could override "never".** Now only taste (§4.4).
6. **The rating row read two files on the main thread on every redraw**, and saved there. Now
   `CoverController` reads each meeting's rating state once, off the main actor, keeps it until it
   changes the cover itself or the app comes forward (a cover drawn by `kleoth illustrate`), and saves
   off the main actor; a job waits for a pending save before it plans. `record(for:)` still reads
   `cover.json` on the main actor: kept, because a cached record would show a band without its cover
   for a frame and miss a cover drawn by the CLI until the app came forward.
7. **Usage missed a paid call** when the second ask failed or a name came twice. Both now end in a
   drawn cover whose `cost` has every call. Still unrecorded, as before this PR: the scene's cost when
   the image call then fails, since a failed cover writes nothing (§6).
8. **Docs:** the CHANGELOG now says that a command of the owner's can read `cover-feedback.json`.
9. **`--style`** takes a look's name as Settings shows it, in any case.

**Decided (the owner, 2026-12-17): tell, don't ask.** The review asked whether owners who already had
covers on should confirm once before product, project, customer and brand names start going to the
image engine. The owner's answer: "Just tell them". No pause and no one-time confirmation: the
CHANGELOG's first entry says it, and Settings → Meetings → Covers opens its Codex and OpenRouter
captions with "Product, project, customer and brand names from your meetings go to …. Kleoth checks each
scene for the names of the meeting's participants and takes out any it finds." (The second review asked
for that wording: only participants are checked, and the check has gaps, so neither says people's
names never go there.) A local server keeps them on the Mac, as before.

### 11.1 Second review (2026-12-17)

A second independent review of the fixes, with the rule that a false hit now costs only one more call
and a dropped word, so the check should lean towards catching participants' names:

1. **Given names on the "proper words" list reached the engine** (Roman for Роман, Victoria, Jan,
   Milan, Jordan; ROMAN and MILAN lettered), and a first name that is also a word opening a sentence
   ("Max holds…" for Макс). Now: that list holds only days, holidays and the months' short forms; a
   place or an adjective is a word only where it reads as one; lettered words count in every spelling;
   a first name counts where a sentence opens. Also taken from the reviewer's probes, in the same
   spirit: a lower-case name that is no word, a name inside a compound ("AnnaBot"), Ян as Yan, and a
   surname in capitals (Jean DUPONT).
2. **Entries:** a role before a name kept nothing ("PM Anna", "Клиент … Сидоров"); an address lost
   everything to one particle or role (joao.da.silva@, dev.patel@); a display name in another script
   lost its address. All three keep the name now (§3.4).
3. **The rating cache** emptied on every activation (the row was torn down under a comment being
   typed), and a read that landed after a cover change was kept as the new cover's. Now
   `CoverRatingCache` (pure, tested): each state belongs to one cover's `created_at` and is checked
   against `cover.json` at every ask, so a cover drawn by `kleoth illustrate` while the page is open is
   read again instead of showing the old question; every change starts a generation and a late read is
   thrown away; activation re-reads in the background and keeps the row as it is until the read lands.
4. **Wording:** the CHANGELOG, README and the Settings caption no longer say people's names never go to
   the engine. They say Kleoth checks each scene for the names of the meeting's participants and takes
   out any it finds; the CHANGELOG adds that only participants are checked and the check can miss a
   spelling. The caption drops "now".
5. **A poster whose title was a name** lost the clause that named it, so the scene no longer reads
   "titled someone" (§3.4).
6. A test name that occurs in the owner's own meetings was replaced by an invented one; test names are
   now checked against the owner's transcripts too (locally, read only).

Not taken: the probe that lettered AI and MAX should not count for participants called Ai and Max. It
contradicts the probe that MAX counts for Макс and the rule of leaning towards names; lettered words
count in every spelling.

### 11.2 Final review (2026-12-17)

Ready to merge, with two fixes, both made with tests that failed first:

1. **A mailing list named after a product made the product a name again** (lighthouse-eng@,
   acme-support@, support.acme@). Now a service or tool word anywhere in an address makes it a list,
   and so does one in a display name ("Acme Support"); a person's role is dropped (kira.cto@); only
   "dev" may open a person's address (dev.patel@). Read over the owner's 225 calendar attendee entries
   (28 distinct, every one with its address as its name, so all through the address-only path):
   nothing reads differently from the round before.
2. **Taking a lettered name out left text an engine may letter** ("its title, someone, glows in
   neon"; "A poster in huge letters across the top."). Now the clause about the lettering goes whole
   (§3.4), and the prompt says no text.

From the reviewer's probes, also: "the Roman Empire" and "Roman numerals ring…" read as the adjective,
and a lower-case name counts from six letters ("rice", "sunny" are words).

