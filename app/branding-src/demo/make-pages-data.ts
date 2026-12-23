#!/usr/bin/env bun
// Invented meetings in every state, for the `pages` pictures: a stand-in for ~/Kleoth.
//
//   bun app/branding-src/demo/make-pages-data.ts <new folder>
//   KLEOTH_DEMO_SCRIPT=pages KLEOTH_DEMO_FRAMES=<dir> bash app/branding-src/demo/make-app-demos.sh <the folder>
//
// Twelve meetings, two dictations and a screen recording, written by hand: no network, no AI, nothing read from or written
// to your real ~/Kleoth. Needs ffmpeg; a few seconds.
import { $ } from "bun";
import { existsSync, lstatSync, mkdirSync, readdirSync, realpathSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";

const outArg = process.argv[2];
if (!outArg || outArg.startsWith("--")) {
  console.error("usage: bun make-pages-data.ts <new folder>");
  process.exit(2);
}
/** Links resolved as far as the path exists, so no link leads into the real folder. */
function real(path: string): string {
  if (existsSync(path)) return realpathSync(path);
  const parent = dirname(path);
  return parent === path ? path : join(real(parent), basename(path));
}
const OUT = real(resolve(outArg));
const ROOT = resolve(dirname(new URL(import.meta.url).pathname), "../../..");
const REAL = real(resolve(process.env.HOME ?? "", "Kleoth")).toLowerCase();
if (OUT.toLowerCase() === REAL || OUT.toLowerCase().startsWith(REAL + "/")) {
  throw new Error("refusing to write demo data into your real ~/Kleoth");
}
// Ours only if it is new, empty, or carries the marker: never overwrite anything else.
const MARKER = join(OUT, ".kleoth-demo");
if (existsSync(OUT)) {
  if (!statSync(OUT).isDirectory()) throw new Error(`${OUT} is not a folder`);
  if (readdirSync(OUT).length > 0 && !(existsSync(MARKER) && lstatSync(MARKER).isFile())) {
    throw new Error(`${OUT} is not empty and was not made by this script (no .kleoth-demo); pick a new folder`);
  }
}
mkdirSync(OUT, { recursive: true });
writeFileSync(MARKER, "Demo data from app/branding-src/demo/make-pages-data.ts — fictional, safe to delete.\n");

const json = (path: string, value: unknown) => writeFileSync(path, JSON.stringify(value, null, 2) + "\n");

/** A quiet tone, `seconds` long. */
async function tone(path: string, seconds: number) {
  await $`ffmpeg -loglevel error -y -f lavfi -i ${`sine=frequency=220:sample_rate=16000:duration=${seconds}`} -af volume=0.02 -ac 1 -c:a aac -b:a 24k ${path}`.quiet();
}

type Turn = [speaker: number, text: string];

/** Scribe's shape: one entry per word, the turns spread over the meeting. */
function transcript(turns: Turn[], seconds: number, language: string) {
  const step = seconds / turns.length;
  const words = turns.flatMap(([speaker, text], i) => {
    const said = text.split(" ");
    const each = Math.min(0.45, (step * 0.9) / said.length);
    return said.flatMap((word, j) => {
      const start = +(i * step + j * each).toFixed(3);
      const end = +(start + each * 0.8).toFixed(3);
      const id = `speaker_${speaker}`;
      return [
        { text: word, start, end, type: "word", speaker_id: id, logprob: -0.1 },
        { text: " ", start: end, end, type: "spacing", speaker_id: id },
      ];
    });
  });
  return { language_code: language, audio_duration_secs: seconds, transcription_id: "pages-fixture", text: turns.map((t) => t[1]).join(" "), words };
}

type Failure = { step: "transcription" | "summary"; message: string; engine?: "cloud" | "on_device"; not_sent?: true };
type Meeting = {
  day: number;
  title: string;
  seconds: number;
  turns?: Turn[];
  language?: string;
  names?: Record<string, string>;
  summary?: object;
  tier?: "local-whisper" | "sota-scribe";
  cover?: boolean;
  failure?: Failure;
  microphoneMissing?: boolean;
  outdatedSummary?: boolean;
};

// speaker_2 is Tomas, whom nobody has named yet.
const twoNamed = { speaker_0: "Wren", speaker_1: "Ines" };
const relaunch: Turn[] = [
  [0, "Morning. Are we still on for the lighthouse relaunch on Friday?"],
  [1, "Yes. The new lens arrives on Thursday, so Friday works for Northwind Lighthouses."],
  [2, "I can check the generator before the lens goes in."],
  [0, "Good. I'll send the notice to the harbour office today."],
  [1, "Ask them about the fog signal as well, the last one went out a week late."],
  [2, "The generator needs new filters. I'll order them this afternoon."],
  [0, "Then we have a plan: the lens on Thursday, the light on Friday at sunset."],
];
const relaunchSummary = (title: string) => ({
  title,
  tldr: "Northwind Lighthouses relights the lighthouse on Friday at sunset. The new lens arrives on Thursday.",
  overview:
    "The three went through the last week before the relaunch. The lens is on its way, the generator needs new filters first, and the harbour office has to hear about the light and the fog signal in time.",
  action_items: [
    { task: "Send the relaunch notice to the harbour office, with the fog signal", owner: "Wren" },
    { task: "Order new filters and check the generator before the lens goes in", owner: "speaker_2" },
    { task: "Be at the pier on Thursday to take the lens", owner: "Ines" },
  ],
  per_speaker_highlights: [
    { speaker: "Wren", highlights: ["Confirmed Friday at sunset", "Writes to the harbour office"] },
    { speaker: "Ines", highlights: ["The lens arrives on Thursday", "The last notice went out a week late"] },
    { speaker: "speaker_2", highlights: ["The generator needs new filters"] },
  ],
});
const complete = { seconds: 95, turns: relaunch, names: twoNamed, tier: "local-whisper" as const };

const longLines = [
  "Начнём с маяка: линза приехала, но крепления к ней пришли от старой модели, и ставить её пока не на что.",
  "Я написала на склад. Обещают прислать новые крепления в четверг утром, вместе с фильтрами для генератора.",
  "Генератор я проверил вчера. Он работает ровно, только топлива осталось на две недели.",
  "Тогда зажигаем свет в пятницу на закате, а испытания сирены переносим на субботу.",
  "Да, и портовой службе надо сказать об этом заранее: в прошлый раз письмо ушло на неделю позже.",
  "Хорошо.",
];
// 90 characters.
const longTitle = "Подготовка к открытию маяков: линзы, генераторы, портовая служба и планы Northwind на зиму";
const longTasks = [
  ["Написать портовой службе о пятнице и о сирене", "Wren"],
  ["Получить новые крепления для линзы", "Ines"],
  ["Заказать топливо для генератора на зиму", "Tomas"],
  ["Проверить сирену в субботу утром и записать, сколько секунд она молчит между сигналами", "Tomas"],
  ["Составить список гостей на открытие", "Ines"],
  ["Договориться о лодке для оператора", "Wren"],
  ["Напечатать указатели для лестницы", "Ines"],
  ["Покрасить перила до четверга", "Tomas"],
  ["Проверить страховку на зимний сезон", "Wren"],
  ["Собрать смету на второй маяк", "Wren"],
  ["Обновить расписание дежурств", "Ines"],
  ["Отправить итоги всем участникам", "unassigned"],
];

const meetings: Meeting[] = [
  { day: 3, title: "Rope and buoys", ...complete, summary: relaunchSummary("Rope and buoys"), outdatedSummary: true },
  { day: 4, title: "Open day talk", ...complete, failure: { step: "summary", not_sent: true, message: "The transcript would go to Codex. Try Again sends it." } },
  { day: 5, title: "Lighthouse relaunch", ...complete, tier: "sota-scribe", summary: relaunchSummary("Lighthouse relaunch"), cover: true },
  { day: 6, title: "Harbour office call", ...complete, summary: relaunchSummary("Harbour office call") },
  {
    day: 7, title: "Quick check with Ines", seconds: 40, names: twoNamed, tier: "local-whisper",
    turns: [[0, "Is the pier free on Thursday?"], [1, "It is, from nine in the morning."]],
    summary: { title: "Quick check with Ines", tldr: "The pier is free on Thursday from nine.", overview: "", action_items: [], per_speaker_highlights: [] },
  },
  { day: 8, title: "Budget for the winter season", seconds: 95 },
  {
    day: 9, title: "Lens delivery with Ines", seconds: 95,
    failure: { step: "transcription", engine: "on_device", message: "The speech model could not be downloaded: no internet connection." },
  },
  { day: 10, title: "Generator check", ...complete, failure: { step: "summary", message: "OpenRouter has no credit left. Add some at openrouter.ai." } },
  {
    day: 11, title: "Supplier review", ...complete, summary: relaunchSummary("Supplier review"),
    failure: { step: "transcription", engine: "cloud", message: "ElevenLabs did not answer (HTTP 503)." },
  },
  { day: 12, title: "Call with Tomas", ...complete, summary: relaunchSummary("Call with Tomas"), microphoneMissing: true },
  { day: 13, title: "Volunteers and the open day", ...complete },
  {
    day: 14, title: longTitle, seconds: 70 * 60, language: "ru", tier: "sota-scribe",
    names: { speaker_0: "Wren", speaker_1: "Ines", speaker_2: "Tomas" },
    turns: Array.from({ length: 200 }, (_, i): Turn => [i % 3, longLines[i % longLines.length]]),
    summary: {
      title: longTitle,
      tldr: "Маяк зажигают в пятницу на закате, сирену проверяют в субботу. Креплений для линзы ждут в четверг, топлива хватит на две недели.",
      overview:
        "Линза приехала с креплениями от старой модели, новые обещают в четверг утром вместе с фильтрами. Генератор работает, но топлива осталось на две недели. Испытания сирены перенесли на субботу, а портовой службе решили написать заранее. В конце обсудили гостей, лодку для оператора и смету на второй маяк.",
      action_items: longTasks.map(([task, owner]) => ({ task, owner })),
      per_speaker_highlights: [
        { speaker: "Wren", highlights: ["Пишет портовой службе", "Собирает смету на второй маяк"] },
        { speaker: "Ines", highlights: ["Ждёт крепления в четверг", "Отвечает за гостей и указатели"] },
        { speaker: "Tomas", highlights: ["Генератор работает ровно", "Топлива осталось на две недели"] },
      ],
    },
  },
];

const day = (n: number) => `2026-01-${String(n).padStart(2, "0")}`;
for (const m of meetings) {
  const dir = join(OUT, `meeting-${day(m.day)}-100000`);
  rmSync(dir, { recursive: true, force: true });
  mkdirSync(dir);
  await tone(join(dir, "meeting.m4a"), m.seconds);
  json(join(dir, "meta.json"), {
    title: m.title,
    date: day(m.day),
    started_at: `${day(m.day)}T10:00:00Z`,
    participants: [],
    consent_acknowledged: true,
    ...(m.turns && { transcript_tier: m.tier, language_code: m.language ?? "en" }),
    ...(m.summary && { model: "z-ai/glm-5.3-flash", summary_provider: "openrouter" }),
    cost: { transcription_cost: 0, summary_cost: 0, audio_duration_secs: m.seconds },
  });
  if (m.turns) {
    json(join(dir, "transcript.json"), transcript(m.turns, m.seconds, m.language ?? "en"));
    json(join(dir, "speakers.json"), { names: m.names ?? {} });
  }
  if (m.summary) json(join(dir, "summary.json"), m.summary);
  if (m.cover) {
    const picture = join(ROOT, "docs/assets/social-preview.png");
    await $`ffmpeg -loglevel error -y -i ${picture} -vf ${"scale=1536:864:force_original_aspect_ratio=increase,crop=1536:864"} -frames:v 1 ${join(dir, "cover.png")}`.quiet();
  }
  if (m.failure || m.microphoneMissing || m.outdatedSummary) {
    json(join(dir, "status.json"), {
      version: 1,
      ...(m.failure && { failure: { ...m.failure, at: `${day(m.day)}T13:00:00Z` } }),
      ...(m.microphoneMissing && { missing_lanes: ["mic"] }),
      ...(m.outdatedSummary && { outdated_summary: true }),
    });
  }
  // As old as the meeting: a failure counts only when it is newer than the files.
  const written = new Date(`${day(m.day)}T12:00:00Z`);
  for (const name of readdirSync(dir)) utimesSync(join(dir, name), written, written);
  utimesSync(dir, written, written);
}

// One dictation that went in, and one whose transcription failed (its audio is kept).
const audio = join(OUT, "dictations/audio");
mkdirSync(audio, { recursive: true });
await tone(join(audio, "pages-failed.m4a"), 12);
const entry = { app_bundle_id: "com.apple.TextEdit", app_name: "TextEdit", used_raw_fallback: false, duration_seconds: 12 };
const said = "The lens arrives on Thursday, and I will be at the pier from nine in the morning.";
json(join(OUT, "dictations", `${day(14)}.json`), [
  { ...entry, id: "pages-done", timestamp: `${day(14)}T09:10:00Z`, language: "en", raw_text: said, polished_text: said, transcription_model: "scribe_v2", insert_method: "paste" },
  { ...entry, id: "pages-failed", timestamp: `${day(14)}T09:20:00Z`, raw_text: "", polished_text: "", insert_method: "none", audio_file_name: "pages-failed.m4a", transcription_error: "ElevenLabs did not answer within 31 s. Tried twice." },
]);

// A silent screen recording with a timed transcript, for `viewer`.
const recordings = join(OUT, "screen-recordings");
mkdirSync(recordings, { recursive: true });
const film = join(recordings, `screen-${day(14)}-110000`);
await $`ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=1280x720:rate=30:duration=20 -f lavfi -i anullsrc=r=48000:cl=stereo -shortest -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -movflags +faststart ${film + ".mp4"}`.quiet();
json(`${film}.json`, {
  schema_version: 1, title: "How the harbour map works", duration_secs: 20, language_code: "en", transcript_tier: "local-whisper",
  words: "This is the harbour map. The lighthouse is in the corner and the pier is right below it. Click the pier to see which boats come in today and when the tide turns."
    .split(" ").map((text, i) => ({ text, start: +(0.5 + i * 0.55).toFixed(2), end: +(0.95 + i * 0.55).toFixed(2) })),
});
console.log(`${meetings.length} meetings in ${OUT}`);
