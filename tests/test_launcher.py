"""Isolate the desktop selection function from MCP startup and OS automation."""
import ast
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch, Mock


class Launcher(unittest.TestCase):
    def setUp(self):
        path = Path(__file__).resolve().parents[1] / "src/voice/voce_mcp.py"
        fn = next(n for n in ast.parse(path.read_text()).body if getattr(n, "name", "") == "apri_interfaccia")
        ns = {"PORTA":18770, "subprocess":subprocess, "Path":Path}
        exec(compile(ast.Module(body=[fn], type_ignores=[]), str(path), "exec"), ns)
        self.open = ns["apri_interfaccia"]
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(Path, "home", return_value=home))
        self.info = home / "Applications/Voce.app/Contents/Info.plist"
        self.info.parent.mkdir(parents=True)
        self.run = self.enterContext(patch.object(subprocess, "run", return_value=Mock(returncode=0)))

    def test_native(self):
        self.info.write_bytes(plistlib.dumps({"CFBundleIdentifier":"com.lemons.voce","CFBundleVersion":"2"}))
        self.assertIn("Voce.app", self.open())
        self.run.assert_called_once()
        self.assertNotIn("Safari", self.run.call_args.args[0])

    def test_safari(self):
        self.assertIn("Safari", self.open())
        self.info.write_bytes(plistlib.dumps({"CFBundleIdentifier":"other","CFBundleVersion":"2"}))
        self.assertIn("Safari", self.open())
