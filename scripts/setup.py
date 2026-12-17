"""Set up a private installation for one Claude Code user. Existing files are preserved."""
import argparse
import json
from pathlib import Path
import platform
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
HOME = Path.home()
DRIVER = Path("/Applications/CuaDriver.app/Contents/MacOS/cua-driver")
SKILLS = HOME / ".claude/skills"
FILES = {
    HOME / ".config/deus-ex-machina/.env": ROOT / "config/env.example",
    ROOT / "config/config.json": ROOT / "config/config.example.json",
    HOME / ".cua-driver/manifest-mani.yaml": ROOT / "config/manifest-mani.example.yaml",
}


def servers():
    return {
        "voce": [shutil.which("uv") or "uv", "run", "--script", str(ROOT / "src/voice/voce_mcp.py")],
        "mani": [str(ROOT / "src/hands/cua-mani"), "mcp"],
    }


def prepare():
    for dest, source in FILES.items():
        dest.parent.mkdir(parents=True, exist_ok=True)
        if dest.exists() or dest.is_symlink():
            print("Kept", dest)
            continue
        with dest.open("x") as f:
            dest.chmod(0o600)
            f.write(source.read_text())
        print("Created", dest)


def installed():
    config = HOME / ".claude.json"
    if not config.exists():
        return {}
    return json.loads(config.read_text()).get("mcpServers", {})


def transcription_issues(cfg):
    """Cloud transcription needs its key; local transcription needs Apple Silicon. Key values are never read out."""
    sys.path.insert(0, str(ROOT / "src"))
    sys.path.insert(0, str(ROOT / "src/ears"))
    import cloud
    try:
        service = cloud.servizio(cfg)
    except ValueError as ex:
        yield str(ex)
        return
    if service and not cloud.config.chiave(service["chiave"], obbligatoria=False):
        yield f"Transcription «{service['nome']}» needs {service['chiave']} in {cloud.config.FILE_ENV}"
    if cfg.get("parakeet", True) is not False and platform.machine() != "arm64":
        yield "Parakeet runs only on Apple Silicon: set «parakeet» to false and «trascrizione» to a cloud service."
    if cfg.get("lingua", "auto") not in ("auto", "it", "en"):
        yield "«lingua» must be auto, it or en."


def issues(require_installed=False):
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        yield "Use a native Apple Silicon macOS shell."
    if sys.version_info < (3, 11):
        yield "Python 3.11+ required."
    for exe in ("uv", "claude"):
        if not shutil.which(exe):
            yield f"Missing command: {exe}"
    if not DRIVER.is_file():
        yield f"Missing Cua Driver: {DRIVER}"
    for path in FILES:
        if not path.is_file():
            yield f"Missing {path}. Run --prepare first."
    if (ROOT / "config/config.json").is_file():
        try:
            cfg = json.loads((ROOT / "config/config.json").read_text())
            if not isinstance(cfg, dict):
                raise ValueError()
        except ValueError:
            yield "Invalid config/config.json"
        else:
            yield from transcription_issues(cfg)
    existing = installed()
    for name, cmd in servers().items():
        target = SKILLS / name
        if (target.exists() or target.is_symlink()) and target.resolve() != (ROOT / "skills" / name).resolve():
            yield f"Different skill already present: {target}"
        if require_installed:
            if not target.is_dir():
                yield f"Missing skill: {name}"
            if name not in existing:
                yield f"Missing user MCP: {name}"
        if name in existing:
            item = existing[name]
            if [item.get("command"), *item.get("args", [])] != cmd:
                yield f"Different user MCP already registered: {name}"


def install():
    existing = installed()
    for name, cmd in servers().items():
        target = SKILLS / name
        if not target.exists():
            target.parent.mkdir(parents=True, exist_ok=True)
            target.symlink_to(ROOT / "skills" / name, target_is_directory=True)
        if name not in existing:
            subprocess.run(["claude", "mcp", "add", name, "-s", "user", "--", *cmd], check=True)
        print(f"Ready: {name}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--prepare", action="store_true", help="Create missing settings for review")
    mode.add_argument("--check", action="store_true", help="Check prerequisites and conflicts (default)")
    mode.add_argument("--check-installed", action="store_true", help="Also require active skill links and MCP registrations")
    mode.add_argument("--install", action="store_true", help="Install skills and register both MCP servers")
    args = parser.parse_args()
    if args.prepare:
        prepare()
        print("Review the app manifest and settings before --install.")
    else:
        errors = list(issues(require_installed=args.check_installed))
        if errors:
            sys.exit("\n".join(errors))
        if args.install:
            install()
        else:
            print("Prerequisites and paths OK. Permissions and API keys require a separate check.")
