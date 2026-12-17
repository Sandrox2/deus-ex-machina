"""Report provenance without printing keys, private mappings or conversations."""
import json
from pathlib import Path
import plistlib
import subprocess
import sys

home = Path.home()
root = Path(__file__).resolve().parents[1]
def git(*args):
    return subprocess.check_output(["git", *args], cwd=root, text=True).strip()

head = git("rev-parse","HEAD")
remote = git("rev-parse","origin/main")
app = home / "Applications/Voce.app"
info = app / "Contents/Info.plist"
meta = plistlib.loads(info.read_bytes()) if info.is_file() else {}
sha = meta.get("GitCommit", "unknown")
print("Repository:", root)
print("Local:",head[:12], "Last fetched main:",remote[:12], "Installed:",sha[:12])
settings = home / ".claude.json"
mcps = json.loads(settings.read_text()).get("mcpServers", {}) if settings.exists() else {}
checks = {
    "main checkout": git("branch", "--show-current") == "main",
    "clean checkout": not git("status","--porcelain"),
    "app revision": head == remote == sha,
    "app signature": info.is_file() and subprocess.run(["codesign","--verify","--strict",str(app)],capture_output=True).returncode == 0,
    "voce MCP": str(root / "src/voice/voce_mcp.py") in mcps.get("voce",{}).get("args",[]),
    "mani MCP": mcps.get("mani",{}).get("command") == str(root / "src/hands/cua-mani"),
}
for name in ("mani", "voce"):
    checks[name+" skill"] = (home / ".claude/skills" / name).resolve() == root / "skills" / name
for key, ok in checks.items():
    print("OK" if ok else "MISMATCH",key)
sys.exit(0 if all(checks.values()) else 1)
