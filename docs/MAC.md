# Voce for macOS

<img src="voce.png" alt="Voce app icon" width="88">

Voce is the menu bar companion for Deus ex Machina. It shares the voice service, speech recognizer and Claude Code session with the browser interface. A small floating panel stays visible when you switch apps. You can drag it out of the way or hide it from the menu bar.

<img src="capsule.png" alt="Listening, Claude speaking and microphone paused" width="306">

## Build and install

Run the [MCP setup](SETUP.md) first. Use an Apple Silicon Mac with the Command Line Tools for Xcode. From the repository root, run the following command.

```bash
scripts/build-mac.sh
```

The script compiles Swift, draws the icon, signs the bundle locally and checks the signature. It prints a unique path under `build/`. Quit a previous copy of Voce before switching versions. In Finder, move the resulting **Voce.app** to **Applications inside your home folder** (`~/Applications/Voce.app`). Keep a copy of the previous build if you are upgrading.

This build is ad hoc signed for local use. It has no Developer ID signature or notarization. A rebuild may prompt for microphone permission again. Each teammate should build from source on their own Mac.

## First conversation

1. Start a fresh Claude Code session and type *“Parliamo a voce”*. An updated Voce MCP opens the installed app when it recognizes build 2 or later. Safari remains the fallback.
2. Choose the microphone on the capsule, or press **Control + Option + Space**. Allow microphone access in macOS. If the shortcut is already taken, the menu shows a warning. Use the menu or capsule instead.
3. Speak in Italian. The orange bars respond to your microphone level. Purple shows Claude speaking. Gray means capture is off.
4. Click the conversation bubble to open the transcript. Closing this window hides it. Click the microphone or use the shortcut to stop capture.

Opening the app directly checks for an existing local voice server. If it is unavailable after two checks, Voce asks Terminal to run `claude voce` once. macOS may ask for permission to automate Terminal. You can start Claude yourself if you prefer. Run only one microphone client per session to avoid competing for replies.

## Recovery

- **In attesa di Claude Code** — Check that Claude Code is running and that the Voce MCP server is connected. Choose *Avvia assistente* from the menu to try again.
- **Parakeet…** — The speech service is unavailable or still loading. Ask Claude to call `voce_apri` again to start the service if it is down.
- **Riconnetti** — Reloads the local interface. The app preserves a deliberate pause. A detected change of Claude session or system sleep switches listening off.
- **Esci da Voce** — Quits the client. Claude Code and its services have their own lifecycle.

## What runs where

Swift owns the menu, shortcut, status capsule, permission checks and health probes. WebKit hosts the existing microphone page and audio pipeline. The bridge sends states and a numeric microphone level to the capsule. It does not forward transcripts or raw audio to Swift. The page still uses the services described in the [privacy notes](SETUP.md#privacy-and-permissions).

The client accepts only the main local page on port 8770 and denies WebKit camera requests. A trusted local process must own this port. The origin check alone cannot authenticate a process on your own Mac.

## Checks for contributors

Run `scripts/test-mac.sh` with Swift and Node available. It exercises the connection state, URL checks, the browser page with a simulated microphone, and interruptions during a pending microphone request. Run the separate WebKit smoke test only when the local voice page is available. The test denies media capture.

```bash
mkdir -p build
swiftc macos/Voce/Connection.swift tests/mac/webkit/main.swift -o build/webkit-test
build/webkit-test
```
