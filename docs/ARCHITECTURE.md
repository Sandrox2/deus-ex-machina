# Architecture

Five parts, each tunable on its own: `ears/`, `voice/`, `router/`, `hands/`, `eyes/`. `src/config.py` is shared. Modules import each other by name: every entry file adds the four folders to `sys.path`, so each also runs as a standalone `uv run --script`.

## Life of a phrase

```
microphone (Safari page on 127.0.0.1:18770)
   |  Silero VAD in the browser: start and end of speech (~0.45 s of silence)
   v
Parakeet on MLX (ears/voce_stt.py, 127.0.0.1:8771)
   |  partial transcripts -> /live/<id>/parziale   (router starts deciding early)
   |  full phrase           -> /live/<id>/fine       (+ Whisper in Italian for short or suspicious phrases; or a cloud service, see SETUP)
   v
fixed rules (hands/note_live.py): apps, sites, tabs, music, volume, dictation into Notes
   |  handled? yes -> run on the Mac, Claude never sees it
   v no
router (router/mac_veloce.py): exact rules, Claude bypass, or Jev closed choices
   |  optional Gemini Flash Lite (SOLO_JEV = False)
   |  confident? yes -> run (osascript / Cua Driver / deep link), Claude never sees it
   v no
POST /richiesta to the "voce" MCP server (18770) -> queue -> Claude Code reads it with voce_ascolta
   v
Claude answers with voce_rispondi -> /risposta -> /tts_flusso
   |  ElevenLabs streaming (PCM 24 kHz) -> Web Audio, plays from the first chunk
   v
speaker (if the user talks over it, playback stops: barge-in)
```

## Eyes: the scene travels with the phrase

`eyes/occhi.py` reads what is on screen when a phrase arrives: frontmost app, window title, Safari tab (host and path only), focused element, selected text (300 characters at most) and the apps with a visible window. One AppleScript through System Events and one `list_windows` call to the Mani daemon, in parallel, about 0.15 s. The voice server starts the capture when the phrase enters the queue and appends one `[Scena …]` line when Claude reads it, waiting 0.6 s at most. Claude starts from that line instead of spending a tool round to find out where the user is.

When a phrase asks to open, press or reach something by name (`occhi.chiesto`), the eyes also read the pressable elements of the front window (`occhi.a_schermo`, one `get_window_state` call, about 0.2 s) and score their labels against the name on whole words: equal 100, label starts with it 90, every word present 80, one word of three or more misheard 60. The scene line then ends with up to four numbered candidates, or says that nothing on screen has that name. The router runs the same read while Jev decides: if no known app, site or page was chosen and exactly one candidate scores 80 or more with no rival within 10 points, it presses it (`premi_a_schermo`). An unread window yields no statement at all.

`guarda`, a tool of the Mani server, returns the current scene on demand, for orienting before acting and checking an action before reporting it, and can add a JPEG of the whole screen. The Mani bridge answers it itself (`src/hands/mani_mcp.py`), so the eyes work in any Claude session, with or without voice; the voice server only imports `eyes/occhi.py` for the `[Scena …]` line. The scene goes to the user's own Claude session only. It is not written to `data/voce_registro.jsonl`, which records the capture time alone. The router still sends Jev only the frontmost app name.

## Processes and ports

| What | Where | Started by |
|---|---|---|
| Mic page, page API (`/sessione`, `/tts`, `/tts_flusso`, `/richiesta`, `/risposta`, `/coda`), MCP server | 127.0.0.1:18770 | Claude Code (`claude mcp add voce`) |
| Transcription and fast commands (`/stt`, `/live/...`, `/comando`, `/stato`) | 127.0.0.1:8771 | `voce_apri`, if not already running |
| Cua Driver daemon | `~/.cua-driver/mani.sock` | `src/hands/cua-mani` |

Everything binds to 127.0.0.1 only. POST requests with an `Origin` other than the page are rejected.

## Measured latencies (Apple Silicon, indicative)

| Step | Time |
|---|---|
| Parakeet, one phrase | 0.1-0.3 s |
| Whisper second reading, phrases up to 4 s | 0.5 s |
| Jev (TypeSafe), action choice | ~0.35-0.5 s |
| Gemini Flash Lite, action choice | ~0.7-0.9 s |
| Notion deep link `notion://` | < 0.1 s |
| ElevenLabs, first streamed audio | ~0.3 s |
| osascript, simple action | ~0.05-0.3 s |
| Cua Driver `run_steps` | ~0.5-1 s |
| Notion search via Cmd+K | ~2-3 s |

## How early decisions work

Safari buffers up to eight frames before speech detection. The first partial is eligible at 12,288 samples (768 ms of buffered audio at 16 kHz, including pre-roll). The next target is 6,400 samples later. When Silero reports about 64 ms below the speech threshold, the page can send an extra partial before the normal 450 ms end-of-speech window expires. Requests are serialized within each utterance. Ordinary partials stop after roughly three seconds, with longer handling for opening apps and Notes dictation.

One kind of action does run on a partial: the first command of a phrase (`note_live.prima_clausola`). If the partial begins with a fixed-rule command that a later phrase can correct (open an app, a site or an existing tab, scroll), of six words at most, closed by punctuation, *e* or *poi* followed by at least one more word, it runs at once through the same code as a finished phrase. The turn remembers it: the final handler does not run it again and routes only the rest; if the final transcript no longer starts with that command, the whole phrase goes to Claude with the note of what was done. The log records `anticipo` with the time spent.

The local rules run first. The router filters clear questions, corrections and, in Jev-only mode, phrases over seven normalized words. This heuristic can hand a long but simple command to Claude. A short ambiguous command can still require Jev. Jev receives partial text and a set of known choices. The selection is speculative. It is reused only for matching normalized text and the same utterance ID within four seconds.

At most four model decisions run concurrently. With the default Jev-only setting, the final handler allows up to 600 ms of additional decision time. A late worker can return data but cannot execute an action. This limit excludes speech detection, transcription, gesture execution and Claude. Corrections can invalidate prepared choices. They cannot revoke a gesture already executed. Live Notes dictation has its own partial-write protocol.

## Measuring latency

Run these commands from the repository root. Python tests use mock model responses and Mac actions. The Node test simulates microphone frames. Neither requires live credentials.

```bash
python3 -m unittest discover -s tests
node tests/voice.js
python3 scripts/latency.py
```

The report accepts a local JSONL path and optional ISO local times with `--start` and `--end`. It never replays actions. For old logs it applies the current text filter offline. Truncated records may be incomplete. For current logs it separates decision wait from time spent executing the action. The queue summary includes single requests matched to the following Claude read, excluding grouped requests.

| Field | Meaning |
|---|---|
| `pronta` | Choice available when the final handler checked |
| `in_corso` | Matching partial, still waiting for the choice |
| `assente` | No reusable partial |
| `saltata` | Sent straight to Claude |
| `locale` | An exact router rule matched |
| `errore` | The router failed or exceeded its wait budget |
| `decisione_ms` | Time in the final routing step |
| `gesto_ms` | Time in the command execution step |

Earlier logs marked both ready and unfinished matches as `anticipata`. They cannot establish how often the decision was ready. The browser waits for outstanding partial requests, so model timing alone cannot measure perceived latency. To benchmark the whole experience, time from the end of speech until the window visibly changes or the first audible reply begins.

## Command safety

1. Models only pick names from closed lists. URLs and page ids live in config, never in model output.
2. Free text (a Google query, a tab keyword) enters scripts as an argument, never as code.
3. The Safari tab holding the mic is never closed, reloaded or navigated by commands.
4. When in doubt, the phrase goes to Claude: any router error, timeout or low confidence falls back to it.
5. Cua Driver runs in standard mode, with no list of allowed apps or tools. The Mani bridge stops steps that cannot be undone until the user confirms, delivers in the background any foreground gesture aimed at a window that is not in front, and refuses everything while `~/.cua-driver/mani.off` exists. It also adds two things to the driver's answers: the note of an app from `skills/mani/app/<bundle id>.md` the first time the app is touched, and, when a batch ends by typing with nothing reading it back, whether the text is in the field. Direct macOS commands are governed separately by system permissions.

## Data on disk

`data/` (git-ignored) holds the timing log `voce_registro.jsonl` and `voce_stt.log`. The log contains recognized phrases (truncated to 300 characters): it is personal, don't publish it.
