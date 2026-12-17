# Deus ex Machina

**Talk to Claude Code. Your Mac listens, answers, and does it.**

Deus ex Machina turns Claude Code into a voice-first agent for macOS. You speak; speech is transcribed on-device in ~0.1 s; simple commands ("open Notes", "go to YouTube", "scroll down", "pause the music") run instantly without waiting for an LLM; everything else goes to Claude Code, which answers out loud and drives your apps.

Built and used daily by one founder to run a company from his voice. Italian-first today; the pieces are language-agnostic.

## Why

Voice assistants are either fast and dumb (fixed commands) or smart and slow (every word round-trips through a large model). Using a coding agent as a computer agent makes the second problem worse: a click that should take 100 ms takes 5 seconds.

It splits the work by how hard it is:

| Layer | Handles | Latency |
|---|---|---|
| Fixed rules (regex) | "open Safari", "volume up", "next tab" | ~0.05 s |
| Fast router (Jev, closed-choice) | free phrasing of known actions, mis-transcriptions | ~0.35 s |
| Claude Code | everything else: email, calendar, files, multi-step work | seconds |

The router starts deciding on partial transcripts while you are still talking, so the action is often ready the moment you stop.

## How it works

Four parts, each in its own folder under `src/` and tunable on its own:

1. **`ears/`: on-device speech recognition.** Silero VAD in a Safari page detects end of speech (~450 ms of silence). Parakeet TDT 0.6b v3 on MLX transcribes in ~0.1-0.3 s. Audio never leaves the Mac. Suspicious transcripts get a second pass with Whisper.
2. **`voice/`: Claude's voice and the MCP server.** Claude Code calls `voce_ascolta` (listen) and `voce_rispondi` (speak). Replies stream from ElevenLabs word by word (~0.3 s to first audio), with Gemini TTS and macOS `say` as fallbacks. Talk over it and it stops (barge-in).
3. **`router/`: the fast path.** Phrases the fixed rules miss go to Jev (TypeSafe), which picks from a closed list of actions, apps, sites and Notion pages with a calibrated confidence. Below threshold, the phrase goes to Claude. Gemini Flash Lite is an optional second opinion (`SOLO_JEV = False`).
4. **`hands/`: actions on the Mac.** AppleScript for what it can do fast (Safari tabs, Music, volume, opening apps); [Cua Driver](https://github.com/trycua) for clicks, keys and menus in any app, running as a daemon bounded by an allow-list manifest.

Full flow, ports and measured latencies: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Quickstart

Requirements: macOS on Apple Silicon, [Claude Code](https://claude.com/claude-code), [uv](https://docs.astral.sh/uv/), [Cua Driver](https://github.com/trycua) in `/Applications/CuaDriver.app`, API keys for ElevenLabs, TypeSafe (Jev) and, optionally, Gemini.

```bash
git clone https://github.com/Sandrox2/deus-ex-machina ~/deus-ex-machina
mkdir -p ~/.config/deus-ex-machina && cp ~/deus-ex-machina/config/env.example ~/.config/deus-ex-machina/.env   # fill in the keys
cp ~/deus-ex-machina/config/config.example.json ~/deus-ex-machina/config/config.json                   # your sites, Notion pages, voice
cp ~/deus-ex-machina/config/manifest-mani.example.yaml ~/.cua-driver/manifest-mani.yaml         # apps Claude may touch

claude mcp add voce -s user -- uv run --script ~/deus-ex-machina/src/voice/voce_mcp.py
claude mcp add mani -s user -- ~/deus-ex-machina/src/hands/cua-mani mcp
cp -r ~/deus-ex-machina/skills/voce ~/deus-ex-machina/skills/mani ~/.claude/skills/
```

Grant macOS permissions (microphone for Safari; Accessibility and Screen Recording for Cua Driver), open Claude Code and say "voce" or "parliamo a voce". Safari opens the mic page; press **Parla**.

Keys can also come from the environment or any file set in `VOCE_ENV_FILE`. They are never read from the repo. `config/config.json` and `data/` are git-ignored.

## Tuning knobs

| Part | Knob | Where |
|---|---|---|
| ears | end-of-speech silence (`redemptionMs: 450`), VAD thresholds, model | `src/voice/voce_mcp.html`, `carica()` in `src/ears/voce_stt.py` |
| ears | partial transcript interval (6400 samples, ~0.4 s) | `src/voice/voce_mcp.html` |
| voice | ElevenLabs model (`eleven_flash_v2_5`), voice id, speed | `config/config.json`, `apri_flusso` in `src/voice/voce_mcp.py` |
| router | confidence thresholds (`SOGLIA_JEV`, 0.65 to open, 0.8 to close) | `src/router/mac_veloce.py` |
| router | actions, sites, Notion pages, spoken synonyms | `AZIONI` in `mac_veloce.py`, `config/config.json` |
| hands | which apps Claude may touch | `~/.cua-driver/manifest-mani.yaml` |

Edits to the router and the fixed rules hot-reload: no restart needed.

## Privacy

1. **Audio stays on the Mac.** VAD and transcription run locally.
2. **Claude's replies** are sent to ElevenLabs for speech (Google if it falls back to Gemini TTS). Don't have it read secrets aloud.
3. **Command text** the fixed rules don't catch goes to TypeSafe (and Google, if Gemini is on), together with the name of the front app.
4. **The local log** `data/voce_registro.jsonl` stores recognized phrases. It is git-ignored; delete it whenever you like.
5. **Keys** live outside the repo, in the environment or a `.env` file.

## Status

Working daily on one Mac since December 2026. Code comments and the skills are in Italian; the voice commands are Italian. Not yet packaged: expect to edit paths. The mic page loads `onnxruntime-web` and `vad-web` from jsDelivr.

Next: more actions as deep links (sub-100 ms), multi-step commands without pauses, background input where apps allow it, an on-device router to drop the last network hop.

License: not chosen yet. All rights reserved until then.
