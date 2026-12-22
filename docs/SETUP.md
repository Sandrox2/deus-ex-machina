# Set up Deus ex Machina

Use one installation per person on an Apple Silicon Mac. The microphone page and the speech service share two local ports, so use one active voice session at a time.

## 1. Check prerequisites

- Install [Claude Code](https://claude.com/claude-code) and sign in. Check that `claude --version` works.
- Install [uv](https://docs.astral.sh/uv/) and Python 3.11 or later. Run `uv --version` and `python3 --version`.
- Install Cua Driver in `/Applications/CuaDriver.app`. The development Mac uses 0.73.7. Review its Accessibility and Screen Recording permissions in macOS System Settings.
- Permissions asked by macOS when they are first needed. Voce.app: **Microphone**, and **Accessibility** for dictation, push to talk and Escape twice. The terminal that runs Claude Code: **Accessibility**, so that Claude knows what is in front of you when you speak, **Automation** of the apps it is asked to use directly (Safari, also for the address of the page, Notes, Music), and **Screen Recording** for the picture of the screen. Without them voice still works, and what cannot be read is left out of what Claude is told.
- Use [Voce.app](MAC.md) or Safari for the microphone. The first run downloads Python dependencies and, with local transcription, the Parakeet model. The microphone page loads pinned VAD and ONNX libraries from jsDelivr.
- Optional, to scroll pages in Safari at once: *Allow JavaScript from Apple Events* in its *Settings › Developer* (which appears after *Show features for web developers* in *Advanced*). The page then scrolls itself. It lets every app that macOS allows to control Safari run scripts in your pages. Without it Voce turns the mouse wheel, which is slower and may stop short of the top of a very long page.
- For the default experience, use your own TypeSafe key for Jev and ElevenLabs key for speech. Without Jev, unrecognized commands fall back to Claude. The Mac can speak when cloud voices are unavailable. Gemini is optional.

## 2. Create and review local settings

From the repository root, run `python3 scripts/setup.py --prepare`. The script creates missing files and preserves existing ones.

| File | What to set |
|---|---|
| `~/.config/deus-ex-machina/.env` | `TYPESAFE_API_KEY`, `ELEVENLABS_API_KEY`, optional `GEMINI_LIVE_API_KEY` |
| `config/config.json` | Your name, voice ID, sites, Notion page IDs and aliases |

The environment takes precedence over key files. Use `VOCE_ENV_FILE`, `VOCE_CONFIG` or `VOCE_DATA` to change the defaults. The process starting Claude Code must inherit any overrides.

To enable the pipeline example, add the following fields to your local JSON object. Replace the placeholder with your own 32-character page ID. The Notion app must be installed and signed into an account that can open the page.

```json
{
  "nome_utente": "Alex",
  "notion_pagine": {"Sales pipeline": "REPLACE_WITH_YOUR_NOTION_PAGE_ID"},
  "sinonimi_pagine": {"Sales pipeline": "pipeline commerciale, pipeline vendite"}
}
```

*“Apri su Notion Sales pipeline”* matches the configured title. *“Portami sulla pipeline commerciale”* gives Jev an alias to match. Access to email, Notion data and calendars for analytical tasks depends on your own Claude Code connectors.

## 3. Register the servers and skills

```bash
python3 scripts/setup.py --check
python3 scripts/setup.py --install
```

The check reports missing prerequisites and existing user registrations or skills that conflict. The installer uses `claude mcp add` with user scope. It links the two skills under `~/.claude/skills` directly to the checkout. Keep the checkout in place. If you already have different tools called `mani` or `voce`, review the reported paths before migrating them.

The equivalent MCP registrations are shown here for reference. The installer also handles the skills.

```bash
claude mcp add voce -s user -- "$(command -v uv)" run --script "$PWD/src/voice/voce_mcp.py"
claude mcp add mani -s user -- "$PWD/src/hands/cua-mani" mcp
```

Listening in the background needs Claude Code 2.1.304 or later. With an older version voice works as before, but the session looks busy while it waits.

## 4. Verify the installation

Start Claude Code again and check both servers in `/mcp`. Once Mani is running, use another terminal in the checkout to list the available tools.

```bash
src/hands/cua-mani stato
python3 scripts/check_mcp.py
```

The check requests MCP initialization and tool discovery. It never clicks, types or opens the microphone. Look for `voce_apri`, `voce_ascolta`, `voce_rispondi` and the Mani tools `guarda`, `list_windows`, `get_window_state` and `run_steps`.

1. In Claude Code, type *“Parliamo a voce”*.
2. In Voce.app, wait for the listening indicator. In Safari, click **Parla** and allow microphone access. If Parakeet is still loading, wait for the first download and try again.
3. Say *“Apri Safari”*. The app should come forward without a spoken receipt.
4. Ask *“Che cosa puoi fare?”*. During playback, say *“Aspetta”*. The audio should stop. A Mac action already in progress may still finish.
5. Use the capsule switch or press **Chiudi** on the microphone page to stop listening. Exit Claude Code when done. To stop the Mani daemon itself, run `src/hands/cua-mani off`.

## Choose the language and who transcribes

Each finished phrase is transcribed by one engine, never two in a row. Which one depends on the language, chosen from *Impostazioni › Trascrizione* in the Voce menu and kept across restarts; each row there reads engine, place, language. Dictation always uses Parakeet on your Mac. `lingua` in `config/config.json` sets the first value.

| Language | Engine | Time a phrase | Notes |
|---|---|---|---|
| **Automatica** (`"auto"`, default) | Parakeet on your Mac | about 0.1 s | Detects the language by itself and sometimes picks English on very short Italian phrases. It cannot be forced to a language. |
| **Italiano** (`"it"`), **English** (`"en"`) | the `trascrizione` engine, with the language fixed | about 0.5 s | `"locale"` (default) is Whisper on your Mac. A cloud service is more accurate. |

`trascrizione` chooses the engine for a fixed language:

| Value | Where | Key in the env file |
|---|---|---|
| `"locale"` (default) | Whisper on your Mac (`brew install whisper-cpp` and the model in `whisper_modello`) | none |
| `"elevenlabs"` | ElevenLabs Scribe | `ELEVENLABS_API_KEY`, the one used for the voice |
| `"openai"` | OpenAI transcription, or any compatible service through `trascrizione_indirizzo` | `OPENAI_API_KEY` |
| `"groq"` | Groq, Whisper large v3 turbo | `GROQ_API_KEY` |

On 54 short synthetic Italian phrases ElevenLabs with Italian fixed got 40 right, Parakeet 26, Whisper on the Mac 24. Real voices will differ. `parole` lists names and acronyms you say often, up to 100: a cloud service receives them as vocabulary, Whisper only the first four because a longer prompt made it worse.

Parakeet writes the words in the capsule while you speak whatever the language, and transcribes when the chosen engine does not answer. With **Automatica**, `"seconda_lettura": true` (default) lets Whisper reread phrases up to four seconds, which costs half a second. `"parakeet": false` skips Parakeet and MLX entirely, for example on an Intel Mac: then **Automatica** also goes to the cloud service. `python3 scripts/setup.py --check` reports a missing key. `trascrizione_modello` overrides the model.

Phrases that keep coming out wrong in a conversation can be fixed in `correzioni.json`, a local file next to `config.json`, read at every phrase: `{"see": "Sì", "file login": "Fai il login"}`. Only a whole phrase is replaced, ignoring case and punctuation. Dictation is not corrected. If nothing changes, look for `correzioni_ko` in `data/voce_registro.jsonl`: the file has a mistake in it.

## Privacy and permissions

- The microphone page sends audio to the local speech service on `127.0.0.1:8771`. With a cloud engine for a fixed language that service sends each finished phrase, never a partial one, to the chosen provider, with the `parole` list. Whisper is an optional local second reading, in Italian, of phrases up to four seconds and of longer ones that look like another language: Parakeet picks the language by itself and gets it wrong on short phrases. It requires the configured model file and whisper.cpp (`brew install whisper-cpp`). The speech service keeps `whisper-server` loaded on `127.0.0.1:8772`, about 1.7 GB of memory with the large-v3-turbo model, and stops it when it stops. Without the model nothing changes. List names and acronyms you say often under `parole` in `config/config.json` and the second reading spells them correctly.
- A partial transcript can reach Jev before a final phrase matches a local rule. Jev also receives the frontmost app name and configured choices such as page titles and aliases. The optional Gemini router receives text if enabled. Claude handles requests forwarded to the session. ElevenLabs or Gemini TTS receives text to speak.
- What Claude sees of the screen. With every phrase it receives one line: the app in front, its window, the Safari tab (site and path), the focused element, the selected text (300 characters at most), the other visible apps and, when you ask to open something by name, up to four elements on screen with that name. Working with Mani it can read any window it needs, including one behind, as text and as a picture of that window. It gets a picture of the whole screen, with everything visible on it, when you ask it to look, after each step while it follows you, or when it calls `guarda` with an image to check something. All of it goes to your own Claude Code session, like the rest of the conversation. Voce keeps none of it on disk; Claude Code keeps its own transcript of the session, pictures included, under `~/.claude/projects`.
- Dictation is transcribed on your Mac, reaches no Claude session and is not written to the service log. The last fifty stay in `~/Library/Application Support/com.lemons.voce/dettati.json`, readable by you only, until you delete them from the **Dettati** tab.
- `cua-mani` starts the driver in standard mode: Mani can operate any app the macOS permissions allow, including Terminal, Messages and Spark. The bridge asks for a confirmation before steps that cannot be undone. To limit the apps, start the driver with `--permission-mode bounded` and a manifest like `config/manifest-mani.example.yaml`. Direct AppleScript and macOS commands use separate OS permissions. Skill instructions about read-only access are behavioral rules.
- The local log `data/voce_registro.jsonl` can contain transcripts and replies. The latency report prints aggregate timings. Keep raw logs private. Configuration and data files are ignored by Git.
- Off until you pair a phone: [calls from the phone](PHONE.md#who-can-call) carry the microphone, the answers and the picture of the screen between the two devices, inside your Tailscale network. Pairing makes the Mac's name in that network public, in the certificate logs.
- The driver daemon has a 24-hour limit. The Mani bridge (`src/hands/mani_mcp.py`) starts it again on the next request, so sessions stay connected. A session opened before 0.4.0 needs one `/mcp` reconnect to load the bridge. The emergency stop in the Voce menu makes the bridge refuse tool calls: the block is the file `~/.cua-driver/mani.off`, removed from the same menu or by `cua-mani on`. It is independent of the voice switch. If the microphone is unavailable, inspect `data/voce_stt.log` and check for a competing voice session.

## Updating

Use the [Mac release procedure](MAC.md#build-and-install) on each Mac. Finish the current conversation before updating. In the Claude Code sessions already open, reconnect *voce* and *mani* from `/mcp` to load the new code; a new session has everything. Parakeet is a separate process that loads the router and local rules at startup. Restart that service after Python changes, or reboot when convenient. Reload Safari after HTML changes.

With both services running, use `python3 scripts/version.py --services` to compare their loaded Python sources to this checkout. A missing fingerprint indicates a service from before 0.3.1. The check reads local status endpoints without sending audio or consuming replies.
