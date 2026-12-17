# Voce for macOS

<img src="voce.png" alt="Voce app icon" width="88">

Voce is the menu bar companion for Deus ex Machina. It shares the voice service, speech recognizer and Claude Code session with the browser interface. A small floating panel stays visible when you switch apps. You can drag it out of the way or hide it from the menu bar.

<img src="capsule.png" alt="Listening, Claude speaking and microphone paused" width="306">

## Build and install

Use an Apple Silicon Mac with the Command Line Tools for Xcode, Python 3.11+ and Node. Complete [MCP setup](SETUP.md) in a single checkout, then run these commands from its root.

```bash
git status -sb
git fetch origin
git merge --ff-only origin/main
scripts/release-mac.sh
python3 scripts/version.py
```

The installer accepts only a clean main branch that matches GitHub. It builds and signs locally, saves the previous bundle as `Voce.app.rollback` under ~/Archivio and records the executable’s SHA-256 digest in the local Git directory. The version check flags a replaced executable even if the embedded commit is unchanged. Earlier installations have no receipt. A new local signature may trigger a macOS permission prompt. Quit and reopen Voce after installing. Restart an existing voice session to load changed MCP code. Team members run the update separately on their Macs.

## First conversation

1. Open **Voce.app**. A running voice server is reused. Otherwise Voce requests a fresh tab in the current Terminal window and starts Claude Code there. If there is no Terminal window it opens one. The launcher checks the new tab before running a command. It uses the running Cua Driver, or System Events if the driver is unavailable. macOS may require Automation or Accessibility permission.
2. Allow microphone access when prompted. Listening starts automatically once the local services are available. The chat window can stay closed.
3. Speak in Italian. The capsule shows microphone activity in orange and Claude speaking in purple. Click the conversation bubble for the transcript or use **Prova audio** to test speech playback.
4. Toggle pause with **Control + Option + Space** or the microphone button. Closing the transcript leaves the current listening state unchanged. A fresh launch starts listening again.

## Recovery

- **In attesa di Claude Code** — Check that Claude Code is running and that the Voce MCP server is connected. Choose *Avvia assistente* from the menu to try again.
- **Errore Parakeet** — The model failed to load. Ask Claude to call `voce_apri` again. The service retries the failed model load once per request.
- **Parakeet…** — The speech service is unavailable or still loading. Ask Claude to call `voce_apri` again to start the service if it is down.
- **Riconnetti** — Restarts the audio connection. The app preserves a deliberate pause. A detected change of Claude session or system sleep switches listening off.
- **Esci da Voce** — Quits the client. Claude Code and its services have their own lifecycle.

## What runs where

Swift owns the menu, capsule, transcript, AVAudioEngine capture and playback. The Mac client uses a local adaptive audio threshold, keeps the start of each phrase and converts input to mono 16 kHz. Short commands use 340 ms of silence, longer speech 460 ms and Notes dictation up to 1.1 seconds. ElevenLabs PCM is streamed at 24 kHz. A failed stream can fall back to whole-response playback.

Parakeet, the router and Claude Code use the same local APIs as the Safari fallback. Safari retains Silero and the Web Audio implementation. The desktop client does not depend on WebKit. See the [privacy notes](SETUP.md#privacy-and-permissions). The local status file in ~/Library/Caches/com.lemons.voce contains no audio or transcripts.

## Contributors

Read [AGENTS.md](../AGENTS.md) for the release workflow. The app menu reports the installed commit. Use scripts/build-mac.sh for local testing only. The installer will reject changed source files, a mismatched release tip or a different remote.
