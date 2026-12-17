from pathlib import Path
import tempfile
import json
import unittest
from unittest.mock import patch
import subprocess
import shutil
import importlib.util
import shlex

ROOT = Path(__file__).resolve().parents[1]


class Install(unittest.TestCase):
    def setUp(self):
        target = Path(self.enterContext(tempfile.TemporaryDirectory())) / "Mac di prova"
        target.mkdir()
        for folder in ("config", "skills"):
            shutil.copytree(ROOT / folder, target / folder, symlinks=True, ignore=shutil.ignore_patterns("config.json"))
        script = target / "scripts/setup.py"
        script.parent.mkdir()
        shutil.copyfile(ROOT / "scripts/setup.py", script)
        spec = importlib.util.spec_from_file_location("installer", script)
        self.setup = importlib.util.module_from_spec(spec)
        with patch.object(Path, "home", return_value=target):
            spec.loader.exec_module(self.setup)
        self.setup.DRIVER = script
        self.enterContext(patch.object(self.setup.platform, "system", return_value="Darwin"))
        self.enterContext(patch.object(self.setup.platform, "machine", return_value="arm64"))
        self.enterContext(patch.object(shutil, "which", side_effect=lambda exe: "/bin/" + exe))

    def test_setup(self):
        s = self.setup
        s.prepare()
        self.assertEqual(list(s.issues()), [])
        with patch.object(subprocess, "run") as cli:
            s.install()
            self.assertEqual([x.args[0][3] for x in cli.call_args_list], ["voce", "mani"])
            self.assertEqual(list(s.issues()), [])
            self.assertEqual((s.HOME / ".config/deus-ex-machina/.env").stat().st_mode & 0o777, 0o600)
            hook = (s.SKILLS / "voce/SKILL.md").read_text().split("command: '")[1].split("'\n")[0]
            self.assertEqual(shlex.split(hook), ["python3", "$HOME/.claude/skills/voce/voce_focus.py"])
            self.assertEqual((s.SKILLS / "voce/voce_focus.py").resolve(), s.ROOT / "src/hands/voce_focus.py")

    def test_release_requires_all_links_and_servers(self):
        s = self.setup
        s.prepare()
        self.assertEqual(len(list(s.issues(require_installed=True))), 4)
        servers = {name: {"command": cmd[0], "args": cmd[1:]} for name, cmd in s.servers().items()}
        (s.HOME / ".claude.json").write_text(json.dumps({"mcpServers": servers}))
        s.install()
        self.assertEqual(list(s.issues(require_installed=True)), [])
        servers["voce"]["command"] = "/wrong/uv"
        (s.HOME / ".claude.json").write_text(json.dumps({"mcpServers": servers}))
        self.assertEqual(len(list(s.issues(require_installed=True))), 1)

    def test_protect_existing(self):
        s = self.setup
        s.prepare()
        cfg = s.ROOT / "config/config.json"
        cfg.write_text('{"nome_utente":"test"}')
        s.prepare()
        self.assertEqual(json.loads(cfg.read_text())["nome_utente"], "test")
        (s.SKILLS / "mani").mkdir(parents=True)
        (s.HOME / ".claude.json").write_text('{"mcpServers":{"voce":{"command":"other"}}}')
        self.assertEqual(len(list(s.issues())), 2)
