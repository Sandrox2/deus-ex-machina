# Release notes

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
