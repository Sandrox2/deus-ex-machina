"""Check the two MCP tool lists without opening Safari or starting a driver daemon."""
import json
from pathlib import Path
import subprocess
import sys
import os

ROOT = Path(__file__).resolve().parents[1]
DRIVER = "/Applications/CuaDriver.app/Contents/MacOS/cua-driver"


def check(command, required):
    requests = [
        {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26",
         "capabilities": {}, "clientInfo": {"name": "check", "version": "1"}}},
        {"method": "notifications/initialized"},
        {"id": 2, "method": "tools/list", "params": {}},
    ]
    data = "".join(json.dumps({"jsonrpc": "2.0", **r}) + "\n" for r in requests)
    result = subprocess.run(command, input=data, text=True, capture_output=True, timeout=60)
    if result.returncode:
        sys.exit(result.stderr[-500:] or "MCP failed")
    replies = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
    tools = {t["name"] for r in replies if r.get("id") == 2 for t in r.get("result", {}).get("tools", [])}
    if required - tools:
        sys.exit("Missing tools: " + ", ".join(sorted(required - tools)))
    print("OK:", len(tools), "tools including", ", ".join(sorted(required)))


if __name__ == "__main__":
    check(["uv", "run", "--script", str(ROOT / "src/voice/voce_mcp.py")],
          {"voce_apri", "voce_ascolta", "voce_rispondi"})
    sock = Path.home() / ".cua-driver/mani.sock"
    if not sock.is_socket():
        sys.exit("Start Mani first. See docs/SETUP.md.")
    check([DRIVER, "mcp", "--socket", str(sock)], {"list_windows", "get_window_state", "run_steps"})
