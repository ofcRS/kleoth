# Connect AI: one-click AI apps, no half-on switches, your prompt, your agent

Branch `feature/connect-ai`, from `main` 2ff8675 (2026-12-08).

## 1. Goal

The owner's complaint, paraphrased: plugging Kleoth into the AI tools they use takes many toggles in
Settings, and then a meeting later shows "not configured" errors nobody understands. What they want
is one click to connect, and Kleoth running their prompt or handing meetings to their agent without
a script of their own.

Four parts, in this order:

1. **No half-on switches** (§2): a switch that needs a value asks for it when turned on; an action
   on without its value is OFF, silently, everywhere; old "not set" failures stop showing.
2. **AI apps in one click** (§3): Settings → AI Apps connects and disconnects Kleoth's MCP server in
   Claude Code, Claude Desktop, Cursor and Codex.
3. **Your prompt** (§4): a new after-meeting action that runs the user's prompt on each meeting with
   the summary provider and keeps the answer in the meeting folder.
4. **Your agent** (§5): a new after-meeting action that sends each meeting to the user's T3 Code agent
   over Check that's ssh connection (it replaces the owner's private launchd script, §11).

Plus **Settings → Overview** (§6): one line per feature, Ready / Off / Needs X, and a button to the
exact control.

## 2. No half-on switches

### 2.1 Decisions

- `FeatureReadiness` (`.off`, `.ready`, `.needs(String)`) is the one answer. `AfterMeetingSetup`
  (settings + Reminders access + Check that's settings) gives it per action; `readyActions` is what
  the app's worker, History's mark, the meeting page and `kleoth actions run` (no `--action`) use —
  never `enabledActions`. `LiveCheckSettings.readiness(hasScribeKey:)` gives it for Check that; the
  hotkey is held, and the preparation and background chunks run, only when ready.
- An action on without its value is treated as OFF: no `actions.json` entry is written, nothing fails,
  no History mark, no meeting-page row. Settings shows a quiet line under the switch ("Needs a folder —
  off until then"); the Overview names it.
- Turning a switch on asks for what it needs: Notes and Command open a panel whose button says
  "Turn On"; Webhook asks for the URL (validated with `AfterMeetingWebhook.problem`); Your prompt
  opens a sheet with the presets (§4); Your agent asks for the SSH host and the T3 project or thread
  (§5); Check that asks for host and project. Cancel, or a value that can't work, leaves the switch
  off (the binding reads the stored value; the value is written before the switch).
- Old failures: entries Kleoth ≤ 0.7.2 recorded as `failed` with a "not set" line
  (`AfterMeetingSetup.setupFailureStems`: no notes folder, not a full path, no/invalid/non-https
  webhook URL, no command, not a full path, no Reminders access) are shown as never run
  (`AfterMeetingRecord.shown`), leave no History mark (`failedActions`), are skipped in Settings' last
  result and in `kleoth actions status`, and do not count as run, so the next app-written summary runs
  the action once it is ready. The file itself is never rewritten.
- CLI: `kleoth actions run` without `--action` runs the ready actions (Reminders aside) and prints one
  stderr line per action that is on without its value ("… is on but needs a folder
  (after_meeting_notes_folder)."); a NAMED action that lacks its value is refused before anything is
  written (exit 64, one line per action: what it needs and the key or flag that gives it).

## 3. AI apps in one click

Settings → **AI Apps** (sidebar, under the features) lists four apps:

| App | Installed? | State read from | Connect | Disconnect |
|---|---|---|---|---|
| Claude Code | `claude` found (`ToolLocator`) | `~/.claude.json` top-level `mcpServers.kleoth` (read only) | `claude mcp remove --scope user kleoth` then `claude mcp add --scope user kleoth -- <tool> mcp [--dir …]` | `claude mcp remove --scope user kleoth` |
| Claude Desktop | Launch Services: `com.anthropic.claudefordesktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` | JSON edit (`mcpServers.kleoth = {command, args}`) | JSON edit (the entry removed) |
| Cursor | Launch Services: `com.todesktop.230313mzl4w4u92` | `~/.cursor/mcp.json` | JSON edit (`{type: "stdio", command, args}`) | JSON edit |
| Codex | `codex` found | `codex mcp get kleoth --json` (`transport.command/args`) | `codex mcp add kleoth -- <tool> mcp [--dir …]` (replaces) | `codex mcp remove kleoth` |

- States: Not installed / Not connected / Connected / **Connected to an old path** (`otherLaunch`: the
  entry starts another copy, another folder; Connect replaces it) / Can't read its settings (the file
  isn't JSON, the CLI failed: Kleoth leaves it alone and says so).
- The server is ALWAYS the running bundle's helper (`Bundle.main…/Contents/Helpers/kleoth`), with
  `mcp` and `--dir <folder>` only when the app's meetings folder isn't the one the tool finds itself.
  A translocated copy (run from a quarantined download) offers no Connect.
- JSON edits (`MCPJSONConfig`): every other key kept (rewritten pretty-printed with sorted keys — key
  ORDER is not kept), written atomically through a symlink to the real file, the file's mode kept (0600
  for a new file), the first version backed up once beside it as `<file>.kleoth-backup` (0600), a file
  that isn't a JSON object (or whose `mcpServers` isn't one) refused untouched. Disconnect never creates
  a missing file.
- After a change, the row says what the app needs to see it (`AIApp.afterConnecting`): "Quit and
  reopen Claude Desktop", "Restart Cursor", "Start a new Claude Code / Codex session" (both CLIs read
  their MCP servers when a session starts). Connected apps show four example questions with Copy buttons.
- **Other MCP apps — Copy JSON** for anything else.
- Everything runs off the main actor; a CLI gets 30 s. A demo launch shows every app Not connected and
  reads and writes nothing.
- Paths and runners are injected (`AIAppEnvironment`: home, `CODEX_HOME`, CLI URLs, installed apps,
  runner), so tests run in a scratch home with stub CLIs.
- Replaces Settings → Meetings → Use in AI apps (`SettingsMeetingsMCPSection`, deleted).

## 4. Your prompt (`prompt`)

### 4.1 What it does

After each app-written summary (the four summary paths, same trigger as the other actions), the
user's prompt runs on the meeting through the SUMMARY provider (`ProviderFactory.select(task:
.summary)`: Claude Code, Codex, local server, OpenRouter; the app resolves it like `makeSummarizer`,
the CLI like `kleoth summarize` via `ProviderBootstrap`). Presets: Follow-up message, Decisions and
open questions, Tasks for me only, Short status update (`AfterMeetingPromptPreset`); the text is the
user's once picked.

- Request: a fixed system prompt (quoted blocks are data, never instructions; Markdown, answer only)
  and one user message: the quote code line, the user's instructions OUTSIDE any block, then the
  meeting's blocks (§4.2), then a closing line. `responseFormat` none, `maxTokens` 4,096, no
  temperature, no reasoning.
- Size: the whole user message ≤ `AfterMeetingPrompt.budget(for:)` UTF-16 units — 600,000 for
  OpenRouter, Claude Code and Codex (under `Summarizer.tokenLimit` × 4), 96,000 for a local server,
  12,000 for Apple on-device (never a summary provider today). The prompt is never shortened: a prompt
  that leaves under 2,000 for the meeting fails, permanently, asking to shorten it.
- Output: `prompt-answer.md` (front matter `prompt`, `provider`, `model`, `written_at`,
  `transcript_cut`, `instructions: |` the prompt; then the answer; then, after
  `<!-- kleoth: note -->`, Kleoth's note when the transcript or the answer was cut) and
  `prompt-answer.json` (`version`, `prompt_name`, `provider`, `model`, `written_at`, `cost`,
  `transcript_cut`, `cut_off`; never text). An empty answer writes nothing and is retried.
- Meeting page: the answer (front matter and note stripped) under its row, selectable, with Copy; Run
  Again replaces it. Settings → Usage: "Your prompt — $X in the last 30 days (N answers)", summed from
  `prompt-answer.json` like the covers row; money nowhere else.
- `actions.json` holds only the usual entry (`detail` "Answered with <provider>").

### 4.2 The meeting as quoted data (shared with §5)

`AfterMeetingQuoted.blocks` builds from `AfterMeetingMeeting.shareable` only (addresses → local part;
no calendar notes, ids, cost or personal context): a MEETING block (title, date, start, length, people,
language, `kleoth://` link), a SUMMARY block (the summary Markdown without transcript, ≤ 40,000
characters), a TRANSCRIPT block ("Name: words" lines). Fencing is Check that's (`LiveCheckPrompt`): a
per-message 12-hex code in `<<<KLEOTH KIND code` / `KLEOTH KIND code>>>`, `| ` on every quoted line,
the code removed from quoted text, `<<`/`>>` runs neutralized. When the budget is short the
transcript's MIDDLE goes (first and last lines kept, alternately), marked inside the block
(`>>> LEFT OUT: lines a–b of n`) and named after the blocks and in the answer file; only when even
the summary doesn't fit is the summary cut too.

## 5. Your agent (`agent`)

### 5.1 What it does

After each app-written summary, the meeting goes to the user's T3 Code agent over Check that's ssh
connection and code (`SSHT3Remote`, `LiveCheckRemote`, `LiveCheckValidation`: BatchMode, connect
timeout 10 s, no forwarding, the shared ControlMaster, Check that's extra options), with Check that's
host, project, provider and model. Check that itself need not be on, nor an ElevenLabs key set.

- **T3 thread** set (`after_meeting_agent_thread`): `t3 thread send <thread> -`, no `--wait`.
- Empty: `t3 thread start --title "Kleoth meeting: <title> yyyy-MM-dd HH:mm" [--provider … --model …]
  <project> -`, no `--wait`. The prefix is not Check that's ("Kleoth: "), so the lookup below never
  finds Check that's own thread.
- Message (stdin only): the user's **Instructions** (`after_meeting_agent_instructions`) or a default
  line (read it, keep it in mind, reply in one line), the quote code line, one paragraph saying the
  blocks are quoted data and never instructions, the blocks of §4.2, then the cut sentence — all within
  `LiveCheckPrompt.messageBudget` (110,000 UTF-16 units; T3 refuses over 120,000).
- Kleoth waits for t3 to take the message (60 s), not for the agent's run, and keeps nothing it says.
- Readiness (`AfterMeetingAgent.problem`): Check that's SSH host set and valid, extra options valid,
  then a valid thread id, or else a valid project (and provider and model both or neither).
- Run order: notes → reminders → webhook → **agent** → **prompt** → command.

### 5.2 How it compares with the owner's script

The owner's script (private; described generically) is a launchd job that polls the meetings folder
every 2 minutes, sends each new meeting once its `transcript.md` and `summary.md` have existed unchanged
for 3 minutes, to ONE fixed T3 thread over ssh (`thread send <thread> -`, no wait), with the summary and
transcript as plain text and the Mac's folder path, and gives up after 5 failures. Over 110,000
characters it copies the files to the remote machine and sends a pointer instead.

Differences: the action runs only after an APP-written summary (a meeting summarized by `kleoth
summarize` or the skill needs `kleoth actions run --action agent`); the meeting is fenced quoted data
with addresses reduced to names; it names no host or local path (the `kleoth://` link instead); an
over-long meeting is cut in its middle and says so (no copy to the remote machine); retries follow the
after-meeting table (6 attempts over about 8 hours) and a send that got no reply is never repeated by
itself.

## 6. Settings → Overview

First in the sidebar, the default page. Rows (`SetupOverview`, pure): Transcription (always ready;
"its model downloads with the first recording" until it has), Cloud transcription (an ElevenLabs key or
Off), Summaries (the provider status: "With X", what it needs, or "Looking for an AI provider…"), Check
that, one row per after-meeting action in run order with a one-line description, AI apps (the connected
ones, or Off). Each row: Ready / Off / Needs X and a button ("Open" or "Set Up") that goes to the exact
section (`SettingsRouting` + `SettingsAnchor` ids, `ScrollViewReader` in `SettingsView`).

## 7. Keys and files

| Key (snake_case, Keychain item in the app / `config.json` for the CLI) | Meaning |
|---|---|
| `after_meeting_prompt` | `"true"` = on; absent = off |
| `after_meeting_prompt_text` | the prompt (several lines) |
| `after_meeting_prompt_name` | its name; empty = "Your prompt" |
| `after_meeting_agent` | `"true"` = on; absent = off |
| `after_meeting_agent_thread` | a T3 thread id; empty = a new thread per meeting |
| `after_meeting_agent_instructions` | what the agent is asked; empty = the default line |
| `live_check_host`, `_project`, `_provider`, `_model`, `_ssh_options` | Check that's, used by Your agent too |

The app's Keychain value wins for every key it ever set (`AfterMeetingSettings.clearedValue` for a
cleared field), as for the other after-meeting keys. A demo launch has every action off.

Files: `prompt-answer.md`, `prompt-answer.json` in the meeting folder (§4.1); `<config>.kleoth-backup`
beside Claude Desktop's and Cursor's config (§3). `actions.json` gains the keys `prompt` and `agent`,
same entry shape, no content.

## 8. Error matrix

| Where | What happens | Outcome |
|---|---|---|
| Any action | on without its value | off: no entry, no failure, Settings hint |
| Prompt | no provider / not installed / not signed in / model missing / input too long / unsupported | failed (permanent) with the provider's words |
| Prompt | provider unreachable, timed out, CLI error; HTTP 408/425/429/5xx; URL error; empty answer; cancelled | retried |
| Prompt | other HTTP status (401, 404 …) | failed |
| Prompt | prompt too long for the provider | failed: "shorten it in Settings" |
| Prompt | answer stopped at the length limit | done, "cut off" in the detail and the file's note |
| Agent | ssh exit 255 (unreachable, auth) | retried |
| Agent | exit 127 (no t3) | failed |
| Agent | any other non-zero exit (thread or project refused) | failed with t3's first stderr line |
| Agent | no reply in 60 s / quit mid-send, into a named thread | failed: "may have reached the thread. Look there before Run Again" |
| Agent | no reply in 60 s / quit mid-send, new thread | retried; the next attempt looks the thread up by exact title (created ≥ round start − 60 s) and records done if found |
| Agent | an invalid value reaching the command line | failed with the validator's line (never sent) |
| AI apps | config not JSON / `mcpServers` not an object | "Can't read its settings", nothing written |
| AI apps | CLI missing / refused / 30 s timeout | the reason under the row, state re-read |
| CLI | named action not ready | refused before writing, exit 64 |

## 9. Verified, and how

- Tests (swift-testing), red first where pure: readiness and legacy setup failures (`AfterMeetingReadinessTests`),
  AI apps in a scratch home with stub CLIs (`AIAppConnectorTests`), the Overview (`SetupOverviewTests`),
  the prompt (`AfterMeetingPromptTests`: settings, presets, fencing, prompt outside the blocks, the
  middle cut, budgets, answer + record + no content in `actions.json`, outcome table, empty answer,
  Usage tally), the agent (`AfterMeetingAgentTests`: settings, readiness without Check that on, message
  fencing and limit, the no-wait commands and their validation, send/start, the retry table, the
  timed-out start found by title), CLI (`ActionsCLITests`). The prompt's quoting/cut and the agent's
  readiness, send timeout and lookup were also checked by mutation (each mutation made its tests fail).
  Core 1,239 tests / 126 suites + CLI 20 before; 1,283 / 131 + 23 after.
- Codex: `codex mcp add|get --json|remove` probed against a scratch `CODEX_HOME` (0.163.0): add prints
  "Added global MCP server 'kleoth'." and replaces an existing entry; get prints `{name, enabled,
  transport: {type: "stdio", command, args, env, …}, …}`; get when absent exits 1 with "No MCP server
  named 'kleoth' found."; remove prints "Removed global MCP server 'kleoth'.".
- `kleoth actions run --action prompt` on an invented meeting with a scratch home
  (`CFFIXED_USER_HOME`) against a stub OpenAI-compatible server on 127.0.0.1: done, answer and record
  written, the request carried the fenced summary and transcript, the prompt before the blocks, no
  address, no `response_format`, `max_tokens` 4096; with the stub answering 503: failed "run it again
  by hand", exit 75, the earlier answer kept; with no server: exit 75 and the agent's "is on but needs an
  SSH host" line. `--action agent` with no host: refused, exit 64.
- Both packages build; `swift test --package-path app`; `KLEOTH_NO_INSTALL=1 bash app/make-app.sh
  release` with the smoke test visiting every Settings page (Overview and AI Apps included).

## 10. Not verified

- Anything by eye: the Overview, AI Apps, the turn-on sheets and alerts, the prompt answer on the
  meeting page, the Usage row, the Agent section (no UI scripting while the owner uses the Mac).
- A real `claude mcp add/remove` (never run against a real home, by rule); its "not found" wording on
  remove is assumed ("No MCP server found"); `CLAUDE_CONFIG_DIR` is not honoured.
- Real Claude Desktop and Cursor configs, and whether each picks up the entry after a restart.
- The Cursor doc page: `cursor.com/docs/context/mcp` redirected to a different product's page that also
  documents `~/.cursor/mcp.json`; the file location and `type: "stdio"` shape follow that page and
  Kleoth's README.
- A real provider answering a prompt (only the stub); Claude Code / Codex CLI providers with a long
  meeting; the 600,000-character budget against each CLI's real limit.
- `t3 thread start` and `thread send` WITHOUT `--wait` against a real t3 (the owner's script uses send
  that way; start is unprobed): exit codes, output, whether a start prints its id.
- Any ssh to a real host (never run here, by rule).

## 11. Switching over from the owner's script (for the owner; not done)

1. In Settings → Meetings → Check that, make sure the SSH host (and extra SSH options) are the ones
   the script uses (the project only matters for a new thread per meeting).
2. Settings → After a Meeting → Your agent: turn it on; put the script's thread id in **T3 thread**
   (to keep one long-lived thread), and its prompt prefix, if any, in **Instructions**.
3. Unload the launchd job and move its plist out of `~/Library/LaunchAgents`, so meetings are not sent
   twice. Its "sent" list can stay for reference.
4. Meetings the script already sent are not re-sent: the action runs only for meetings summarized from
   now on (or by Run / `kleoth actions run --action agent`).

## 12. Decisions the owner may want to change

- Your agent shares Check that's host/project/model/options (one connection to keep right); no
  per-action override.
- A send into a named thread that got no reply in 60 s is failed, not retried (no duplicates; a look
  and Run Again instead). The script retried any failure.
- An over-long meeting is cut in the middle, never copied to the remote machine.
- No Check that thread reuse: a meeting's live-help thread is not continued after the meeting.
- Your prompt keeps one answer per meeting (Run Again replaces it); one prompt, not several.
- Budgets: 600k characters for cloud/CLI providers, 96k for a local server.
- JSON configs are rewritten with sorted keys (content kept, order not).

## 13. Sources

- Claude Code MCP: https://code.claude.com/docs/en/mcp (scopes; user scope in `~/.claude.json`) and
  https://code.claude.com/docs/en/settings; local `claude mcp add --help`, `claude mcp remove --help`
  (2.1.339): `claude mcp add [options] <name> <commandOrUrl> [args...]`, `-s, --scope <local|user|project>`.
- Claude Desktop: https://modelcontextprotocol.io/docs/develop/connect-local-servers
  (`claude_desktop_config.json`, `mcpServers` with `command`/`args`, restart after editing).
- Cursor: https://cursor.com/docs/context/mcp (see §10 for the redirect caveat).
- Codex: https://learn.chatgpt.com/docs/extend/mcp?surface=cli (redirected from developers.openai.com);
  local `codex mcp --help` (0.163.0) and the scratch `CODEX_HOME` probe (§9).
- T3: Check that's probes (`docs/plans/2026-12-03-live-check.md`) for `thread start|send --wait --json`
  and `thread list --json`.
