# Release notes

## 0.3.0 · 17 December 2026

- Launch Claude in a verified new Terminal tab and start listening when services are ready.
- Capture, play and interrupt audio natively without opening a browser or transcript window. The desktop detector uses an adaptive amplitude threshold. Safari retains Silero.
- Recognize greetings as microphone checks. Provide a playback test and show delayed requests.
- Use one source checkout for the app, both MCP integrations and both skills. Show the installed Git revision and verify the release against GitHub.

## 0.2.0 · 17 December 2026

- [Voce for macOS](docs/MAC.md) adds a draggable microphone capsule, live input levels, a transcript window and a global Control + Option + Space shortcut.
- Explicit pause stops microphone tracks. Reconnect honors that choice. WebKit media permission is limited to microphone access by the local main frame.
- Connection checks run asynchronously. The menu shows when Claude Code or Parakeet is unavailable.
- The Voce MCP can open the installed desktop client and fall back to Safari.
- Local builds include a custom icon and a visible version number.

## 0.1.0 · 17 December 2026

- Added the original menu bar shell and Claude Code launcher to version control.
- Added per-user MCP setup, connection checks, offline tests and latency reports.
- Separated ready and unfinished routing decisions and added a direct path to Claude for conversation.
