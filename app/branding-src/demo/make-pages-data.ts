#!/usr/bin/env bun
// Invented meetings in every state, for the `pages` pictures: a stand-in for ~/Kleoth.
//
//   bun app/branding-src/demo/make-pages-data.ts <new folder>
//   bun app/branding-src/demo/make-pages-data.ts <new folder> --window     and what the `window` script needs besides:
//     meetings and dictations of the last weeks, counted from today, with groups that repeat
//   bun app/branding-src/demo/make-pages-data.ts <new folder> --readme     only what the README's pictures show: nine
//     meetings that went well, a dictation and a screen recording, counted from today (make-app-demos.sh runs it)
//   KLEOTH_DEMO_SCRIPT=pages KLEOTH_DEMO_FRAMES=<dir> bash app/branding-src/demo/make-app-demos.sh <the folder>
//
// Twelve meetings in January 2026, those a page rarely shows in December 2025, two dictations and a screen recording,
// written by hand: no network, no AI, nothing read from or written to your real ~/Kleoth. Needs ffmpeg; a few seconds.
import { $ } from "bun";
import { createHash } from "node:crypto";
import { copyFileSync, existsSync, lstatSync, mkdirSync, readdirSync, realpathSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";

const outArg = process.argv[2];
const forWindow = process.argv[3] === "--window";
const forReadme = process.argv[3] === "--readme";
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
  if (seconds > 600) {
    await tone(path + ".minute.m4a", 60);
    await $`ffmpeg -loglevel error -y -stream_loop -1 -i ${path + ".minute.m4a"} -t ${seconds} -c copy ${path}`.quiet();
    return rmSync(path + ".minute.m4a");
  }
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
type Check = { at: number; answer: string };
type Meeting = {
  /** Of January 2026; from 101 on of December 2025. Not used when `at` is there. */
  day: number;
  /** Begins then. */
  at?: Date;
  /** Its calendar series. */
  series?: string;
  title: string;
  seconds: number;
  turns?: Turn[];
  language?: string;
  names?: Record<string, string>;
  summary?: object;
  tier?: "local-whisper" | "sota-scribe";
  /** 16:9, 1:1, a file that is no picture, or `cover.jpg` beside this script, which Kleoth drew for "Lighthouse relaunch". */
  cover?: "wide" | "square" | "light" | "damaged" | "drawn";
  failure?: Failure;
  microphoneMissing?: boolean;
  outdatedSummary?: boolean;
  /** Tasks ticked in Kleoth, by their text. */
  ticked?: string[];
  checks?: Check[];
  codex?: boolean;
  sound?: false;
  /** Transcripts put away under `variants/`. */
  putAway?: ("local-whisper" | "sota-scribe")[];
  /** Files as they are, over what the rest writes. */
  files?: Record<string, string>;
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
/** The tasks a page can show: ticked and not, yours, somebody's and nobody's, with a due date and without. */
const harbourTasks = [
  { task: "Send the relaunch notice to the harbour office, with the fog signal", owner: "Wren", due: "Friday" },
  { task: "Order new filters and check the generator before the lens goes in", owner: "Tomas", due: "before the lens comes on Thursday morning" },
  { task: "Book the pier for Thursday morning", owner: "Wren" },
  { task: "Find someone who keeps the light on during the open day", owner: "unassigned" },
];
const harbourSummary = {
  ...relaunchSummary("Harbour office call"),
  overview: [
    "The three went through the last week before the relaunch. The lens is on its way and is due on Thursday.",
    "The generator needs new filters first. Tomas orders them today and checks it before the lens goes in.",
    "The harbour office has to hear about the light and the fog signal in time: the last notice went out a week late.",
  ].join("\n\n"),
  action_items: harbourTasks,
};
const harbourChecks: Check[] = [
  { at: 34, answer: "The harbour calendar has one entry that day, a ferry at 13:00.\n\nSay: The pier is free on Thursday until noon." },
  { at: 68, answer: "The last notice went out on 12 December, for a light that changed on 5 December." },
];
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
  { day: 5, title: "Lighthouse relaunch", ...complete, tier: "sota-scribe", summary: relaunchSummary("Lighthouse relaunch"), cover: "wide" },
  { day: 6, title: "Harbour office call", ...complete, summary: harbourSummary, ticked: [harbourTasks[0].task, harbourTasks[2].task], checks: harbourChecks, codex: true },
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

  // What a page rarely shows.
  { day: 101, title: "Ticks that can't be read", ...complete, summary: relaunchSummary("Ticks that can't be read"), files: { "tasks.json": "not JSON" } },
  {
    day: 102, title: "Lamp oil order", ...complete,
    files: { "summary.json": "not JSON", "summary.md": "# Lamp oil order\n\n## TL;DR\nThe oil comes on Monday.\n\n## Transcript\n**Wren:** Morning.\n" },
  },
  { day: 103, title: "Paint for the railing", ...complete, files: { "summary.json": "not JSON" } },
  {
    day: 104, title: "Keys to the tower", seconds: 95, tier: "local-whisper", summary: relaunchSummary("Keys to the tower"),
    files: { "transcript.json": "not JSON", "transcript.md": "**Wren** [0:00]: Morning.\n\n**Ines** [0:13]: The new lens arrives on Thursday.\n" },
  },
  { day: 105, title: "Nobody on the line", seconds: 40, turns: [], tier: "local-whisper" },
  {
    day: 106, title: "Note to self", seconds: 40, tier: "local-whisper", language: "",
    turns: [[0, "The fog signal is silent for twenty seconds between two blasts."]],
    summary: { title: "Note to self", tldr: "The fog signal is silent for twenty seconds between two blasts.", overview: "", action_items: [], per_speaker_highlights: [] },
  },
  { day: 107, title: "Pier inspection", seconds: 95, sound: false },
  { day: 108, title: "Storm damage", ...complete, summary: relaunchSummary("Storm damage"), sound: false },
  { day: 109, title: "Night watch", seconds: 95, sound: false, files: { "mic.recording.aac": "\0".repeat(2000) } },
  { day: 110, title: "Ferry timetable", ...complete, summary: relaunchSummary("Ferry timetable"), putAway: ["sota-scribe"] },
  { day: 111, title: "Winter storage", seconds: 95, putAway: ["sota-scribe"] },
  {
    day: 112, title: "Talk with the doctor", ...complete, summary: relaunchSummary("Talk with the doctor"), codex: true,
    files: { "cover.json": JSON.stringify({ state: "skipped", created_at: "2025-12-12T12:00:00Z" }) },
  },
  { day: 113, title: "An hour of planning", ...long(800, 3600) },
  { day: 114, title: "Three hours of planning", ...long(2400, 3 * 3600) },
  { day: 115, title: "An hour about the light", ...long(800, 3600), cover: "wide" },
  { day: 116, title: "Old paint", ...complete, summary: relaunchSummary("Old paint"), cover: "square" },
  {
    day: 117, title: "Three words with Ines", seconds: 40, names: twoNamed, tier: "local-whisper", cover: "wide",
    turns: [[0, "Is the pier free?"], [1, "It is."], [0, "Good."]],
  },
  { day: 118, title: "A picture that broke", ...complete, summary: relaunchSummary("A picture that broke"), cover: "damaged" },
  { day: 119, title: "White paint", ...complete, summary: relaunchSummary("White paint"), cover: "light" },
];

/** Every turn says which one it is, so a picture shows where the page is. */
function long(count: number, seconds: number) {
  const said = ["the lens needs new mounts before Thursday", "the generator runs evenly but the filters are old", "the harbour office wants the new dates in writing", "the volunteers meet at the pier at nine"];
  return {
    seconds, names: { speaker_0: "Wren", speaker_1: "Ines", speaker_2: "Tomas" }, tier: "sota-scribe" as const,
    turns: Array.from({ length: count }, (_, i): Turn => [i % 3, `Point ${i + 1}: ${said[i % 4]}, and ${said[(i * 7 + 1) % 4]}.`]),
    // With a Show All.
    summary: { ...relaunchSummary("Planning"), overview: harbourSummary.overview },
  };
}

const summaryOf = (title: string, tldr: string, tasks: [task: string, owner: string][], people: string[]) => ({
  title, tldr, overview: "They went through the open points one by one and agreed on what comes next.",
  action_items: tasks.map(([task, owner]) => ({ task, owner })),
  per_speaker_highlights: people.map((speaker) => ({ speaker, highlights: ["Said what is still open"] })),
});
/** `ago` days before today, at this Mac's own clock. */
function at(ago: number, hour: number, minute = 0) {
  const date = new Date();
  date.setDate(date.getDate() - ago);
  date.setHours(hour, minute, 0, 0);
  return date;
}
if (forWindow) {
  const five = { speaker_0: "Wren", speaker_1: "Ines", speaker_2: "Tomas", speaker_3: "Odile", speaker_4: "Bruno" };
  const said = (count: number): Turn[] => Array.from({ length: count * 4 }, (_, i): Turn => [i % count, relaunch[i % relaunch.length][1]]);
  type Recent = [ago: number, hour: number, minute: number, title: string, minutes: number, more?: Partial<Meeting>];
  const weekly = (ago: number, open: boolean): Recent => [ago, 13, 30, "Harbour weekly", 42, {
    series: "invented-weekly", names: twoNamed,
    summary: summaryOf("Harbour weekly", "The lens is in place and the light holds. The ferry company wants the new timetable by Friday.",
      open ? [["Send the timetable to the ferry company", "Wren"], ["Order lamp oil", "Ines"]] : [["Order lamp oil", "Ines"]], ["Wren", "Ines"]),
  }];
  const recent: Recent[] = [
    weekly(0, true),
    [0, 11, 0, "Where the new lens goes and who carries it up the stairs of the old tower", 64, {
      names: five, turns: said(5), cover: "wide",
      summary: summaryOf("Where the new lens goes", "Five people carry the lens up on Thursday.", [["Measure the stairs", "Tomas"]], Object.values(five)),
    }],
    [0, 9, 15, "Call with Ines", 7, { names: twoNamed, summary: summaryOf("Call with Ines", "The pier is free on Thursday.", [], ["Ines"]) }],
    [1, 16, 0, "Volunteers and the open day", 35, {
      series: "invented-volunteers", names: five, turns: said(5),
      summary: summaryOf("Volunteers and the open day", "Twelve people come to the open day. Two are missing for the evening.", [["Ask the harbour office for two chairs", "unassigned"]], Object.values(five)),
    }],
    [1, 10, 0, "Paint for the winter", 21, { turns: undefined }],
    [2, 15, 0, "Смета на второй маяк", 28, {
      language: "ru", names: twoNamed, turns: longLines.map((line, i): Turn => [i % 2, line]),
      summary: summaryOf("Смета на второй маяк", "Смету на второй маяк покажут в понедельник. Топлива хватит на две недели.", [["Собрать смету", "Wren"]], ["Wren", "Ines"]),
    }],
    [2, 9, 30, "Ferry committee", 50, { series: "invented-ferry", names: twoNamed, summary: summaryOf("Ferry committee", "The ferry keeps its winter hours.", [], ["Ines"]) }],
    weekly(7, true),
    [8, 16, 0, "Volunteers and the open day", 33, { series: "invented-volunteers", names: twoNamed, summary: summaryOf("Volunteers and the open day", "The open day is on the first Saturday.", [], ["Ines"]) }],
    [9, 9, 30, "Ferry committee", 45, { series: "invented-ferry", turns: undefined }],
    weekly(14, false),
    [15, 16, 0, "Volunteers and the open day", 31, { series: "invented-volunteers", turns: undefined }],
    [40, 12, 0, "Old plans for the pier", 18, { names: twoNamed, summary: summaryOf("Old plans for the pier", "The pier waits for spring.", [["Draw the pier again", "Wren"]], ["Wren"]) }],
  ];
  for (const [ago, hour, minute, title, minutes, more] of recent) {
    meetings.push({ day: 0, at: at(ago, hour, minute), title, seconds: minutes * 60, turns: relaunch, tier: "local-whisper", names: {}, ...more });
  }
}
if (forReadme) {
  meetings.length = 0;
  const three = { speaker_0: "Wren", speaker_1: "Ines", speaker_2: "Tomas" };
  const add = (ago: number, hour: number, minute: number, title: string, minutes: number, more: Partial<Meeting> = {}) =>
    meetings.push({ day: 0, at: at(ago, hour, minute), title, seconds: minutes * 60, turns: relaunch, tier: "local-whisper", names: twoNamed, ...more });
  add(0, 10, 30, "Lighthouse relaunch", 42, { names: three, summary: { ...harbourSummary, title: "Lighthouse relaunch" }, ticked: [harbourTasks[2].task], cover: "drawn" });
  add(0, 9, 15, "Call with Ines", 7, { summary: summaryOf("Call with Ines", "The pier is free on Thursday until noon.", [], ["Ines"]) });
  add(1, 16, 0, "Open day planning", 35, {
    series: "invented-volunteers", names: three,
    summary: summaryOf("Open day planning", "Twelve people help on the open day. Two are missing for the evening.", [["Ask the harbour office for two chairs", "Tomas"]], Object.values(three)),
  });
  add(1, 10, 0, "Paint for the winter", 21, { turns: undefined });
  add(2, 15, 0, "Смета на второй маяк", 28, {
    language: "ru", turns: longLines.map((line, i): Turn => [i % 2, line]),
    summary: summaryOf("Смета на второй маяк", "Смету на второй маяк покажут в понедельник. Топлива хватит на две недели.", [["Собрать смету", "Wren"]], ["Wren", "Ines"]),
  });
  add(2, 9, 30, "Ferry committee", 50, { series: "invented-ferry", summary: summaryOf("Ferry committee", "The ferry keeps its winter hours.", [], ["Ines"]) });
  add(8, 16, 0, "Open day planning", 33, { series: "invented-volunteers", names: three, summary: summaryOf("Open day planning", "The open day is on the first Saturday.", [], ["Ines"]) });
  add(9, 9, 30, "Ferry committee", 45, { series: "invented-ferry", summary: summaryOf("Ferry committee", "The evening boat stays until March.", [], ["Ines"]) });
  add(15, 16, 0, "Open day planning", 31, { series: "invented-volunteers", names: three, summary: summaryOf("Open day planning", "Eight people have signed up so far.", [], ["Tomas"]) });
}

const day = (n: number) => `${n > 100 ? "2025-12" : "2026-01"}-${String(n % 100).padStart(2, "0")}`;
/** `AfterMeetingReminders.itemKey`. */
const taskKey = (task: string) => createHash("sha256").update(task.toLowerCase().split(/\s+/).filter(Boolean).join(" ")).digest("hex").slice(0, 16);
const two = (n: number) => String(n).padStart(2, "0");
for (const m of meetings) {
  const local = m.at && [`${m.at.getFullYear()}-${two(m.at.getMonth() + 1)}-${two(m.at.getDate())}`, `${two(m.at.getHours())}${two(m.at.getMinutes())}00`];
  const dir = join(OUT, `meeting-${local ? local.join("-") : `${day(m.day)}-100000`}`);
  rmSync(dir, { recursive: true, force: true });
  mkdirSync(dir);
  if (m.sound !== false) await tone(join(dir, "meeting.m4a"), m.seconds);
  json(join(dir, "meta.json"), {
    title: m.title,
    date: local ? local[0] : day(m.day),
    started_at: m.at ? m.at.toISOString().slice(0, 19) + "Z" : `${day(m.day)}T10:00:00Z`,
    participants: [],
    consent_acknowledged: true,
    ...(m.series && { context: { calendar_series_key: m.series } }),
    ...(m.tier && m.turns && { transcript_tier: m.tier, language_code: m.language === "" ? undefined : m.language ?? "en" }),
    ...(m.summary && (m.codex ? { model: "invented-model", summary_provider: "codex" } : { model: "z-ai/glm-5.3-flash", summary_provider: "openrouter" })),
    cost: { transcription_cost: 0, summary_cost: 0, audio_duration_secs: m.seconds },
  });
  if (m.turns) {
    json(join(dir, "transcript.json"), transcript(m.turns, m.seconds, m.language ?? "en"));
    json(join(dir, "speakers.json"), { names: m.names ?? {} });
  }
  if (m.summary) json(join(dir, "summary.json"), m.summary);
  if (m.cover) {
    const picture = join(ROOT, "docs/assets/social-preview.png");
    const size = m.cover === "square" ? "1024:1024" : "1536:864";
    if (m.cover === "drawn") copyFileSync(join(import.meta.dir, "cover.jpg"), join(dir, "cover.jpg"));
    else if (m.cover === "damaged") writeFileSync(join(dir, "cover.jpg"), "not a picture");
    else if (m.cover === "light") {
      const boxes = "drawbox=x=0:y=640:w=1536:h=224:color=0xD9E4E2:t=fill,drawbox=x=700:y=250:w=136:h=390:color=0xD98C5F:t=fill";
      await $`ffmpeg -loglevel error -y -f lavfi -i color=c=0xF1EAD7:s=1536x864 -vf ${boxes} -frames:v 1 ${join(dir, "cover.png")}`.quiet();
    }
    else await $`ffmpeg -loglevel error -y -i ${picture} -vf ${`scale=${size}:force_original_aspect_ratio=increase,crop=${size}`} -frames:v 1 ${join(dir, "cover.png")}`.quiet();
  }
  if (m.failure || m.microphoneMissing || m.outdatedSummary) {
    json(join(dir, "status.json"), {
      version: 1,
      ...(m.failure && { failure: { ...m.failure, at: `${day(m.day)}T13:00:00Z` } }),
      ...(m.microphoneMissing && { missing_lanes: ["mic"] }),
      ...(m.outdatedSummary && { outdated_summary: true }),
    });
  }
  if (m.ticked) {
    json(join(dir, "tasks.json"), { version: 1, tasks: m.ticked.map((task) => ({ key: taskKey(task), done_at: `${local?.[0] ?? day(m.day)}T14:00:00Z` })) });
  }
  if (m.checks) {
    json(join(dir, "live-help.json"), {
      version: 1, meeting_id: basename(dir), threads: [],
      checks: m.checks.map((check, i) => ({
        kind: "press", asked_at: `${day(m.day)}T10:0${i + 1}:00Z`, number: i + 1, window_start: 0, window_end: check.at, new_from: 0,
        audio_seconds: check.at, characters_sent: 400, outcome: "answered", answer: check.answer, started_thread: i === 0, is_retry: false,
      })),
    });
  }
  if (m.cover) {
    json(join(dir, "cover.json"), { state: "drawn", engine: "codex", style: "film-poster", created_at: `${local?.[0] ?? day(m.day)}T12:00:00Z`, subject: "the lighthouse relaunch" });
  }
  for (const tier of m.putAway ?? []) {
    const version = join(dir, "variants", tier);
    mkdirSync(version, { recursive: true });
    json(join(version, "transcript.json"), transcript(relaunch, m.seconds, "en"));
    json(join(version, "variant.json"), { tier });
  }
  for (const [name, text] of Object.entries(m.files ?? {})) writeFileSync(join(dir, name), text);
  // As old as the meeting: a failure counts only when it is newer than the files.
  const written = m.at ? new Date(m.at.getTime() + m.seconds * 1000) : new Date(`${day(m.day)}T12:00:00Z`);
  for (const name of readdirSync(dir)) utimesSync(join(dir, name), written, written);
  utimesSync(dir, written, written);
}

// One dictation that went in, and one whose transcription failed (its audio is kept); for the README only the first.
const audio = join(OUT, "dictations/audio");
mkdirSync(audio, { recursive: true });
await tone(join(audio, "pages-failed.m4a"), 12);
const entry = { app_bundle_id: "com.apple.TextEdit", app_name: "TextEdit", used_raw_fallback: false, duration_seconds: 12 };
const said = "The lens arrives on Thursday, and I will be at the pier from nine in the morning.";
const saidAt = forReadme ? at(0, 11, 20) : new Date(`${day(14)}T09:10:00Z`);
const fileOf = (when: Date) => `${when.getFullYear()}-${two(when.getMonth() + 1)}-${two(when.getDate())}`;
json(join(OUT, "dictations", `${fileOf(saidAt)}.json`), [
  { ...entry, id: "pages-done", timestamp: saidAt.toISOString(), language: "en", raw_text: said, polished_text: said, transcription_model: "scribe_v2", insert_method: "paste" },
  { ...entry, id: "pages-failed", timestamp: `${day(14)}T09:20:00Z`, raw_text: "", polished_text: "", insert_method: "none", audio_file_name: "pages-failed.m4a", transcription_error: "ElevenLabs did not answer within 31 s. Tried twice." },
].slice(0, forReadme ? 1 : 2));
if (forWindow) {
  const lines = [
    "The lens is on its way and arrives on Thursday morning, so please keep the pier free until noon.",
    "I moved the talk about the budget to Monday. Everybody who was in the last one has the new time, and the harbour office knows about it as well. If somebody can't come, tell me by Friday and we find another hour in the same week.",
    "Yes, five is fine.",
    "Линза приезжает в четверг утром, поэтому, пожалуйста, оставьте пирс свободным до полудня.",
    "Could you check the third paragraph again? The generator needs new filters before the winter, not after it.",
  ];
  const apps = [["com.apple.Safari", "Safari"], ["com.apple.mail", "Mail"], ["com.tinyspeck.slackmacgap", "Slack"], ["com.apple.Notes", "Notes"], ["com.apple.TextEdit", "TextEdit"]];
  const files = new Map<string, object[]>();
  for (let i = 0; i < 30; i++) {
    const text = lines[i % lines.length], [id, name] = apps[(i * 2 + 1) % apps.length], when = at([0, 1, 2, 9][i % 4], 9 + (i % 9), (i * 7) % 60);
    const short = text.split(" ").length < 24 || name === "Slack";
    const raw = short ? text : `uh ${text[0].toLowerCase()}${text.slice(1).replace("Everybody", "um everybody")}`;
    const file = fileOf(when);
    const failed = i === 4 || i === 9, merged = i === 1 || i === 16;
    const more = failed
      ? { raw_text: "", polished_text: "", insert_method: "none", audio_file_name: i === 4 ? "pages-failed.m4a" : "pages-gone.m4a", transcription_error: "ElevenLabs did not answer within 31 s. Tried twice." }
      : { raw_text: raw, polished_text: text, used_raw_fallback: short, insert_method: i === 7 ? "clipboard" : "paste", transcription_model: "scribe_v2",
          ...(!short && { polish_model: "google/gemini-3.5-flash-lite" }), ...(merged && { field_context: "merged", replaced_text: "The talk is on Friday." }) };
    files.set(file, [...(files.get(file) ?? []), { ...entry, id: `window-${two(i)}`, timestamp: when.toISOString(), language: i % 5 === 3 ? "ru" : "en", app_bundle_id: id, app_name: name, duration_seconds: 4 + text.length / 14, ...more }]);
  }
  // Oldest first, as the app writes them.
  for (const [name, entries] of files) json(join(OUT, "dictations", `${name}.json`), entries.sort((a: any, b: any) => a.timestamp.localeCompare(b.timestamp)));
}

// A silent screen recording with a timed transcript, for `viewer`.
const recordings = join(OUT, "screen-recordings");
mkdirSync(recordings, { recursive: true });
const film = join(recordings, forReadme ? `screen-${fileOf(at(0, 11, 45))}-114500` : `screen-${day(14)}-110000`);
await $`ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=1280x720:rate=30:duration=20 -f lavfi -i anullsrc=r=48000:cl=stereo -shortest -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -movflags +faststart ${film + ".mp4"}`.quiet();
json(`${film}.json`, {
  schema_version: 1, title: "How the harbour map works", duration_secs: 20, language_code: "en", transcript_tier: "local-whisper", note: forReadme ? undefined : "The microphone was gone for 1.2 s at 0:12.",
  words: "This is the harbour map. The lighthouse is in the corner and the pier is right below it. Click the pier to see which boats come in today and when the tide turns."
    .split(" ").map((text, i) => ({ text, start: +(0.5 + i * 0.55).toFixed(2), end: +(0.95 + i * 0.55).toFixed(2) })),
});
console.log(`${meetings.length} meetings in ${OUT}`);
