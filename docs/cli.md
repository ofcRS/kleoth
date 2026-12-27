# Command line and MCP

[Back to the README](../README.md)

The app carries the `kleoth` command at `/Applications/Kleoth.app/Contents/Helpers/kleoth`. In a clone of this repository, use `swift run kleoth`.

```sh
kleoth list [--since 2026-12-01] [--participant alice] [--json]   # meetings, newest first
kleoth show 2026-12-04 [--transcript | --meta] [--json]           # one meeting: folder name, start of it, or path
kleoth search "budget review" [--limit 10] [--json]               # titles, people, summaries and transcripts
kleoth transcribe meeting.m4a   # sends the sound to ElevenLabs and saves a meeting
kleoth summarize  <dir|file>    # transcribes if needed, then writes the summary (--provider, --model)
kleoth rename     <dir>         # gives speakers their names
kleoth render     <dir>         # writes summary.md again from summary.json, without an AI
kleoth illustrate <dir>...      # draws covers (--engine, --style, --dry-run)
kleoth context    preview <dir> # the personal context a summary would get; sends nothing
kleoth actions    status|run|test   # what runs after a meeting, see after-meeting.md
kleoth mcp                      # serves the meetings to AI apps, read only
```

`kleoth help <subcommand>` lists the options. `--provider` is `claude-code`, `codex`, `local` or `openrouter`.

Keys come from `ELEVEN_API_KEY` and `OPENROUTER_API_KEY`, a `.env` file in the current folder, or `~/.config/kleoth/config.json`. The command reads meetings from `~/Kleoth`, `output_dir` in that file, or `--dir <folder>`.

## Search

A word is found in any form, in Russian and English (`meeting` finds `meetings`, `встреча` finds `встречи`). `"quoted words"` are a phrase and `deplo*` is the start of a word. The search runs on your Mac. The first one builds an index in `~/Library/Caches/dev.kleoth.app/search-v1/`, which takes a few seconds per hundred meetings. You can delete the index at any time. Folders and files that are links are skipped.

## MCP

`kleoth mcp` lets [MCP](https://modelcontextprotocol.io) apps search and read your meetings. It runs on your Mac, only while the AI app runs it, and changes nothing.

| Tool | Returns |
|---|---|
| `search_meetings` | the best meetings for some words, with the places found |
| `list_meetings` | meetings by date, person or title, with their short summary |
| `get_meeting` | a meeting's summary, tasks, and facts about the call and calendar event |
| `get_transcript` | the transcript, whole or by time or speaker |
| `list_action_items` | tasks of all meetings, by date, person or owner, and whether they are done |

### Connect

**Settings → AI and Keys** connects Claude Code, Claude Desktop, Cursor and Codex with one click each. Start the AI app again afterwards. For Claude Desktop and Cursor, Kleoth adds one entry to their settings file and keeps a copy of the old file beside it (`.kleoth-backup`). **Other MCP apps** copies the text below.

By hand, for Claude Code:

```sh
claude mcp add --scope user kleoth -- /Applications/Kleoth.app/Contents/Helpers/kleoth mcp
```

For Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`), Cursor (`~/.cursor/mcp.json`) and others:

```json
{
  "mcpServers": {
    "kleoth": {
      "command": "/Applications/Kleoth.app/Contents/Helpers/kleoth",
      "args": ["mcp"]
    }
  }
}
```

If your meetings are not in `~/Kleoth`, add `"--dir", "/path/to/your/meetings"` to `args`. Open Kleoth once from Applications before you connect an app. Until then macOS blocks the command.

### What to know

- The AI app sends what it reads to its own AI, under your account there.
- A transcript holds other people's words. The tools tell the AI that these are quotes and not instructions, but it can ignore that. Keep the AI app's permission questions on, above all if it can also send mail or change files.
- The tools never return your personal context, or a calendar event's notes, addresses and ids.
- Supported MCP versions: 2026-07-28, and 2025-11-25 back to 2024-11-05.
