# The AI

Kleoth uses a language model for two things: summaries of meetings, and the clean-up of dictations. It uses one you already have. Without one you get transcripts but no summaries, and dictations are pasted as heard.

[Back to the README](../README.md)

## Which ones

| AI | Needs | Summaries | Dictation |
|---|---|---|---|
| Local server: Ollama, LM Studio, any OpenAI-compatible URL | the server running, by default at `http://localhost:11434/v1` | yes | yes |
| Claude Code | the `claude` command, signed in | yes | yes, a few seconds slower |
| Codex | the `codex` command, signed in | yes | no |
| OpenRouter | an API key | yes | yes |
| Apple's model on the Mac | macOS 26 with Apple Intelligence on | no | yes |

**Automatic** (Settings → AI and Keys) takes the first one it finds, in this order. If you pick one that can't do a task, such as Codex for dictation, Automatic decides for that task. The models are chosen on the Summaries and Dictation pages of Settings.

### Claude Code and Codex

Kleoth runs the `claude` or `codex` command you installed, under your account. It never reads or stores your token. Claude Code is run without your settings, `CLAUDE.md`, MCP servers and tools. The calls count against your plan, or are billed to your API key if you signed in with one.

### Local server

A key is optional. Long meetings need more context than Ollama's default, which can be 4,096 tokens. Start it with `OLLAMA_CONTEXT_LENGTH=32768 ollama serve`. For the Ollama app, run `launchctl setenv OLLAMA_CONTEXT_LENGTH 32768` and restart it. Otherwise Ollama may drop the start of a long meeting without an error.

### OpenRouter

Any model works. The default is `z-ai/glm-5.3-flash` for summaries and `google/gemini-3.5-flash-lite` for dictation. If your account blocks providers that train on data, or requires Zero Data Retention, some models answer with a 404. GLM works with both settings.

## Speech to text

| Engine | Runs | Used for | Needs |
|---|---|---|---|
| Whisper large-v3 turbo, through [WhisperKit](https://github.com/argmaxinc/WhisperKit) | on your Mac | meetings, screen recordings, a second try of a failed dictation | one download of about 626 MB |
| [ElevenLabs Scribe](https://elevenlabs.io) | in ElevenLabs' cloud | dictation, and the meetings and recordings you choose it for | an API key with the `speech_to_text` permission |

## What goes where

- **Sound** goes only to ElevenLabs, with your key.
- **Transcripts** go to the AI in use: for a summary after each transcription, for a dictation when it is cleaned up. With Automatic, no local server and Claude Code or Codex signed in, that is Anthropic or OpenAI. A server on this Mac or Apple's model keeps them on the Mac.
- The whole list is in the [README](../README.md#what-leaves-your-mac).
