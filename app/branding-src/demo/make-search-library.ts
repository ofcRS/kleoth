// Invented one-hour meetings, to time the search: bun app/branding-src/demo/make-search-library.ts <dir> [count, 1000]
// Then: KLEOTH_SEARCH_LIBRARY=<dir> swift test -c release --filter MeetingSearchSpeedTests
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const out = process.argv[2], count = Number(process.argv[3] ?? 1000);
if (!out || !(count > 0)) throw new Error("usage: make-search-library.ts <dir> [count]");
if (existsSync(out)) throw new Error(`${out} is there already`);

// The same meetings every time.
let seed = 7;
function random() {
  seed = (seed + 0x6d2b79f5) | 0;
  let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
}
const pick = <T,>(all: T[]) => all[Math.floor(random() * all.length)];
const list = (words: string) => words.split(" ");

const nouns = list("встреч задач команд систем кнопк страниц ошибк проверк доставк корзин оплат заявк сборк версии таблиц карт недел среда пятниц");
const nounEnds = ["а", "у", "ой", "е", "и", "ам", "ами", "ах", "ы", ""];
const verbs = list("сдела провер посмотр обсуди напис закрыва открыва покаж отправ запуска собира показыва меня добавля");
const verbEnds = list("ли ем ть ют ла л ешь ет йте");
const small = list("и в на что мы это не я с он как но по то у за так вот да бы же если уже ещё для только ну там тут когда где потом сейчас");
const english = list("release build deploy budget onboarding backend frontend dashboard metric ticket review sprint feature customer invoice pipeline token cache design");
const rare = ["слоты", "слота", "слотов", "слот", "launch", "launches", "ёлка", "елки", "бюджет запуска", "бюджета запуска", "harbour"];
const people = ["Wren", "Ines", "Tomas", "Odile", "Bruno", "Мира", "Леонид", "Злата"];
const titles = ["Планёрка", "Launch check-in", "Design sync", "Kickoff", "Обзор задач", "Ferry committee", "Разбор отзывов", "Winter plan"];

// One meeting in seven has the rare words.
let hasRare = false;
function word() {
  const kind = random();
  if (kind < 0.42) return pick(small);
  if (kind < 0.68) return pick(nouns) + pick(nounEnds);
  if (kind < 0.9) return pick(verbs) + pick(verbEnds);
  if (kind < 0.96) return pick(english);
  if (kind < 0.9606 && hasRare) return pick(rare);
  return pick(nouns) + pick(verbs) + pick(nounEnds);
}
const words = (length: number) => {
  const all = Array.from({ length }, word);
  return [all[0][0].toUpperCase() + all[0].slice(1), ...all.slice(1, -1), `${all.at(-1)}.`];
};
const sentence = (length: number) => words(length).join(" ");
const round = (seconds: number) => Number(seconds.toFixed(3));

for (let index = 0; index < count; index++) {
  hasRare = random() < 0.15;
  const stamp = new Date(Date.UTC(2023, 0, 2, 9) + index * 86_400_000 * 1.05).toISOString().slice(0, 19);
  const dir = join(out, `meeting-${stamp.slice(0, 10)}-${stamp.slice(11).replaceAll(":", "")}`);
  mkdirSync(dir, { recursive: true });
  const three = [pick(people), pick(people), pick(people)];
  const spoken: object[] = [], texts: string[] = [];
  for (let time = 0; time < 3600; time += random() * 0.6) {
    const speaker_id = `speaker_${Math.floor(random() * 3)}`, turn = words(2 + Math.floor(random() * 22));
    texts.push(turn.join(" "));
    for (const text of turn) {
      spoken.push(
        { text, start: round(time), end: round(time + 0.3), type: "word", speaker_id },
        { text: " ", start: round(time + 0.3), end: round(time + 0.42), type: "spacing", speaker_id },
      );
      time += 0.42;
    }
  }
  const write = (name: string, value: unknown) => writeFileSync(join(dir, name), JSON.stringify(value));
  const title = `${pick(titles)} ${index}`;
  write("meta.json", { title, date: stamp.slice(0, 10), started_at: `${stamp}Z`, participants: three, consent_acknowledged: true, transcript_tier: "sota-scribe", language_code: "ru" });
  write("transcript.json", { language_code: "ru", audio_duration_secs: 3600, text: texts.join(" "), words: spoken });
  write("speakers.json", { names: { speaker_0: three[0], speaker_1: three[1], speaker_2: three[2] } });
  write("summary.json", {
    title, tldr: sentence(30), overview: [sentence(60), sentence(60), sentence(50)].join("\n\n"),
    action_items: Array.from({ length: 5 }, () => ({ task: sentence(10), owner: pick(three) })),
    per_speaker_highlights: three.map((speaker) => ({ speaker, highlights: [sentence(12), sentence(12)] })),
  });
}
console.log(`${count} meetings in ${out}`);
