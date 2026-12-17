# Architecture

Four parts, each tunable on its own: `ears/`, `voice/`, `router/`, `hands/`. `src/config.py` is shared. Modules import each other by name: every entry file adds the four folders to `sys.path`, so each also runs as a standalone `uv run --script`.

## Life of a phrase

```
microphone (Safari page on 127.0.0.1:8770)
   |  Silero VAD in the browser: start and end of speech (~0.45 s of silence)
   v
Parakeet on MLX (ears/voce_stt.py, 127.0.0.1:8771)
   |  partials every ~0.4 s -> /live/<id>/parziale   (router starts deciding early)
   |  full phrase           -> /live/<id>/fine       (+ Whisper second pass if suspicious)
   v
fixed rules (hands/note_live.py): apps, sites, tabs, music, volume, dictation into Notes
   |  handled? yes -> run on the Mac, Claude never sees it
   v no
router (router/mac_veloce.py): Jev picks from a closed list of actions
   |  optional Gemini Flash Lite (SOLO_JEV = False)
   |  confident? yes -> run (osascript / Cua Driver / deep link), Claude never sees it
   v no
POST /richiesta to the "voce" MCP server (8770) -> queue -> Claude Code reads it with voce_ascolta
   v
Claude answers with voce_rispondi -> /risposta -> /tts_flusso
   |  ElevenLabs streaming (PCM 24 kHz) -> Web Audio, plays from the first chunk
   v
speaker (if the user talks over it, playback stops: barge-in)
```

## Processes and ports

| What | Where | Started by |
|---|---|---|
| Mic page, page API (`/sessione`, `/tts`, `/tts_flusso`, `/richiesta`, `/risposta`, `/coda`), MCP server | 127.0.0.1:8770 | Claude Code (`claude mcp add voce`) |
| Transcription and fast commands (`/stt`, `/live/...`, `/comando`, `/stato`) | 127.0.0.1:8771 | `voce_apri`, if not already running |
| Cua Driver daemon | `~/.cua-driver/mani.sock` | `src/hands/cua-mani` |

Everything binds to 127.0.0.1 only. POST requests with an `Origin` other than the page are rejected.

## Measured latencies (Apple Silicon, indicative)

| Step | Time |
|---|---|
| Parakeet, one phrase | 0.1-0.3 s |
| Jev (TypeSafe), action choice | ~0.35-0.5 s |
| Gemini Flash Lite, action choice | ~0.7-0.9 s |
| Notion deep link `notion://` | < 0.1 s |
| ElevenLabs, first streamed audio | ~0.3 s |
| osascript, simple action | ~0.05-0.3 s |
| Cua Driver `run_steps` | ~0.5-1 s |
| Notion search via Cmd+K | ~2-3 s |

Because partials arrive every ~0.4 s, the router (`mac_veloce.anticipa`) often has its decision cached before the phrase ends.

## Command safety

1. Models only pick names from closed lists. URLs and page ids live in config, never in model output.
2. Free text (a Google query, a tab keyword) enters scripts as an argument, never as code.
3. The Safari tab holding the mic is never closed, reloaded or navigated by commands.
4. When in doubt, the phrase goes to Claude: any router error, timeout or low confidence falls back to it.
5. The Cua Driver daemon is bounded: only the tools and apps in the manifest.

## Data on disk

`data/` (git-ignored) holds the timing log `voce_registro.jsonl` and `voce_stt.log`. The log contains recognized phrases (truncated to 300 characters): it is personal, don't publish it.
