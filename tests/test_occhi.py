"""The scene travels with each phrase: compact, trimmed of secrets, and never blocking the phrase."""
import asyncio
import collections
import ast
import json
import queue
import sys
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

SRC = Path(__file__).resolve().parents[1] / "src"
sys.path.insert(0, str(SRC / "eyes"))
import occhi


def functions(file, names, **ns):
    path = SRC / file
    body = [node for node in ast.parse(path.read_text()).body if getattr(node, "name", "") in names]
    exec(compile(ast.Module(body=body, type_ignores=[]), str(path), "exec"), ns)
    return ns


class Eyes(unittest.TestCase):
    def run_scene(self, fields, windows):
        def fake(cmd, **_):
            if cmd[0] == "/usr/bin/osascript":
                return SimpleNamespace(returncode=0, stdout=occhi.SEP.join(fields) + "\n")
            return SimpleNamespace(returncode=0, stdout=json.dumps({"windows": windows}))
        with patch.object(occhi.subprocess, "run", side_effect=fake):
            return occhi.scena()

    def test_scene(self):
        windows = [{"app_name": "Note", "layer": 0, "is_on_screen": True, "z_index": 2},
                   {"app_name": "Safari", "layer": 0, "is_on_screen": True, "z_index": 5},
                   {"app_name": "Dock", "layer": 20, "is_on_screen": True, "z_index": 9}]
        s = self.run_scene(["Safari", "com.apple.Safari", "YouTube", "campo di testo", "Cerca", "x" * 500,
                            "https://www.youtube.com/results?search_query=segreto#t=3"], windows)
        line = occhi.descrivi(s)
        self.assertIn("davanti Safari, finestra «YouTube»", line)
        self.assertIn("scheda www.youtube.com/results", line)
        self.assertNotIn("segreto", line)                     # query strings can carry tokens
        self.assertIn("a fuoco campo di testo «Cerca»", line)
        self.assertIn("(500 caratteri in tutto)", line)
        self.assertLess(len(line), 700)
        self.assertTrue(line.endswith("altre finestre visibili Note"))  # front first, system layers left out

    def test_partial_and_empty(self):
        self.assertEqual(occhi.descrivi({}), "")
        self.assertEqual(occhi._indirizzo("http://127.0.0.1:18770/"), "")   # the microphone page is not a place
        self.assertEqual(occhi._indirizzo("file:///Users/x/secret.txt"), "")
        with patch.object(occhi.subprocess, "run", side_effect=OSError("no permission")):
            self.assertEqual(occhi.scena(), {})
        s = self.run_scene(["Terminal", "com.apple.Terminal", "", "", "", "", ""], [])
        self.assertEqual(occhi.descrivi(s), "davanti Terminal")

    def test_phrase_carries_scene(self):
        log = Mock()
        ns = functions("voice/voce_mcp.py", {"prendi_frasi", "scena_della_frase", "guarda_per_la_frase", "fatte_sul_mac"},
                       asyncio=asyncio, queue=queue, time=time, threading=threading, registra=log,
                       richieste=queue.Queue(), ultima_scena=None, fatte=collections.deque(maxlen=5),
                       occhi=SimpleNamespace(scena=lambda: {"app": "Note"}, descrivi=lambda s: "davanti Note"))
        ns["richieste"].put("chiudi questa")
        ns["guarda_per_la_frase"]()
        text = asyncio.run(ns["prendi_frasi"](0))
        self.assertEqual(text, "chiudi questa\n[Scena mentre parlava: davanti Note]")
        logged = " ".join(str(c) for c in log.call_args_list)
        self.assertNotIn("davanti Note", logged)              # the scene stays out of the log on disk

        ns["occhi"].scena = lambda: time.sleep(5)             # eyes that hang must not hold the phrase
        ns["richieste"].put("apri Safari")
        ns["guarda_per_la_frase"]()
        start = time.monotonic()
        self.assertEqual(asyncio.run(ns["prendi_frasi"](0)), "apri Safari")
        self.assertLess(time.monotonic() - start, 1.5)

        ns["occhi"].scena = lambda: {}                        # what the router did alone reaches Claude once
        ns["fatte"].append((time.monotonic(), "Apri Safari", "safari"))
        ns["fatte"].append((time.monotonic() - 300, "Scorri", "scroll"))
        ns["richieste"].put("fai il login")
        self.assertEqual(asyncio.run(ns["prendi_frasi"](0)), "fai il login\n[Eseguite sul Mac senza passare da te, "
                         "prima di questa frase: «Apri Safari» (safari)]")
        ns["richieste"].put("grazie")
        self.assertEqual(asyncio.run(ns["prendi_frasi"](0)), "grazie")


if __name__ == "__main__":
    unittest.main()
