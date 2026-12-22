"""Check the two MCP tool lists without opening Safari or starting a driver daemon."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[1]
DRIVER = "/Applications/CuaDriver.app/Contents/MacOS/cua-driver"


def check(command, required):
    requests = [
        {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26",
         "capabilities": {}, "clientInfo": {"name": "check", "version": "1"}}},
        {"method": "notifications/initialized"},
        {"id": 2, "method": "tools/list", "params": {}},
    ]
    tools = set()
    with tempfile.TemporaryFile("w+") as errors, subprocess.Popen(
            command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, text=True) as server:
        limit = threading.Timer(60, server.kill)
        limit.start()
        try:
            # The input stays open until the answer, as a client keeps it: closed at once, a server may leave without answering.
            server.stdin.write("".join(json.dumps({"jsonrpc": "2.0", **r}) + "\n" for r in requests))
            server.stdin.flush()
            for line in server.stdout:
                reply = json.loads(line) if line.strip() else {}
                if reply.get("id") == 2:
                    tools = {t["name"] for t in reply.get("result", {}).get("tools", [])}
                    break
            server.stdin.close()
            server.wait()
        except BrokenPipeError:
            server.wait()
        finally:
            limit.cancel()
        if server.returncode and not tools:
            errors.seek(0)
            sys.exit(errors.read()[-500:] or "MCP failed")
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
