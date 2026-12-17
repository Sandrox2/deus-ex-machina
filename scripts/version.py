"""Report provenance without printing keys, private mappings or conversations."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import urllib.request
from setup import servers

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--services", action="store_true", help="Also compare running services on localhost")
args = parser.parse_args()

home = Path.home()
root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "src"))
from revision import revision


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
receipt = root / git("rev-parse", "--git-path", "voce-release.sha256")
binary = app / "Contents/MacOS/Voce"
if not receipt.is_file():
    print("No local release receipt. Install via scripts/release-mac.sh from 0.3.1 or later.")
APP_SOURCES = ["macos", "scripts/build-mac.sh", "scripts/icon.swift"]


def app_current():
    """The installed build is current if nothing it is made from changed since. Skills, services and
    documentation are read from the checkout at run time and need no reinstall."""
    if sha == head:
        return True
    return subprocess.run(["git", "diff", "--quiet", sha, head, "--", *APP_SOURCES], cwd=root,
                          capture_output=True).returncode == 0


checks = {
    "main checkout": git("branch", "--show-current") == "main",
    "clean checkout": not git("status","--porcelain"),
    "app revision": head == remote and app_current(),
    "app signature": info.is_file() and subprocess.run(["codesign","--verify","--strict",str(app)],capture_output=True).returncode == 0,
    "installed binary matches release": receipt.is_file() and binary.is_file()
        and hashlib.sha256(binary.read_bytes()).hexdigest() == receipt.read_text().strip(),
}
for name, command in servers().items():
    entry = mcps.get(name, {})
    checks[name+" MCP"] = [entry.get("command"), *entry.get("args", [])] == command
    checks[name+" skill"] = (home / ".claude/skills" / name).resolve() == root / "skills" / name
if args.services:
    # Never follow a redirect from a local status port.
    class LocalOnly(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args):
            return None

    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), LocalOnly)
    for service, path in (("voice", "18770/coda"), ("ears", "8771/stato")):
        try:
            with opener.open("http://127.0.0.1:" + path, timeout=2) as response:
                data = json.loads(response.read(8192))
            checks[service+" running code"] = isinstance(data, dict) and data.get("revision") == revision(service)
            if service == "ears":
                checks["Parakeet ready"] = isinstance(data, dict) and data.get("pronto") is True
        except (OSError, ValueError):
            checks[service+" reachable"] = False
for key, ok in checks.items():
    print("OK" if ok else "MISMATCH",key)
sys.exit(0 if all(checks.values()) else 1)
