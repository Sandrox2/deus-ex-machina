"""Exercise load failure and restart paths without importing MLX or starting a server."""
import ast
import io
import json
from pathlib import Path
import subprocess
import shutil
import tempfile
from types import SimpleNamespace
import threading
import unittest
from unittest.mock import Mock, patch
import urllib.error
import urllib.request

SRC = Path(__file__).resolve().parents[1] / "src"


def functions(file, names, **ns):
    path = SRC / file
    body = [node for node in ast.parse(path.read_text()).body if getattr(node, "name", "") in names]
    exec(compile(ast.Module(body=body, type_ignores=[]), str(path), "exec"), ns)
    return ns


class Startup(unittest.TestCase):
    def test_worker_failure_retries_once(self):
        ns = functions("ears/voce_stt.py", {"lavoratore", "riprova"}, threading=threading,
                       blocco_avvio=threading.Lock(), modello=None, errore_caricamento=False,
                       carica=Mock(side_effect=OSError("private")), registra=Mock())
        with patch.object(threading, "Thread") as worker:
            self.assertFalse(ns["riprova"]())
            ns["lavoratore"]()
            self.assertTrue(ns["errore_caricamento"])
            ns["registra"].assert_called_once_with("stt_caricamento_ko", "OSError")
            self.assertTrue(ns["riprova"]())
            self.assertFalse(ns["riprova"]())
            worker.return_value.start.assert_called_once()

    def test_reuse_ready_loading_and_failed_service(self):
        start = functions("voice/voce_mcp.py", {"avvia_orecchie"}, urllib=urllib, json=json,
                          subprocess=subprocess)["avvia_orecchie"]
        with patch.object(urllib.request, "urlopen") as url, patch.object(subprocess, "Popen") as run:
            url.side_effect = [io.BytesIO(data) for data in (
                b'{"pronto":true}', b'{"pronto":false}', b'{"errore":true}', b'{}')]
            start()
            start()
            self.assertEqual(url.call_count, 2)
            start()
            url.assert_called_with("http://127.0.0.1:8771/riprova", data=b"", timeout=2)
            run.assert_not_called()

    def test_connection_refused_starts_service(self):
        data = Path(self.enterContext(tempfile.TemporaryDirectory()))
        start = functions("voice/voce_mcp.py", {"avvia_orecchie"}, urllib=urllib, json=json,
                          subprocess=subprocess, config=SimpleNamespace(DATI=data), registra=Mock(),
                          ORECCHIE=SRC / "ears", shutil=shutil, Path=Path)["avvia_orecchie"]
        with patch.object(urllib.request, "urlopen", side_effect=urllib.error.URLError(ConnectionRefusedError())), \
                patch.object(subprocess, "Popen") as run:
            start()
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0][-1], str(SRC / "ears/voce_stt.py"))
            self.assertTrue(run.call_args.kwargs["stderr"].closed)

    def test_timeout_does_not_spawn_duplicate(self):
        start = functions("voice/voce_mcp.py", {"avvia_orecchie"}, urllib=urllib, json=json,
                          subprocess=subprocess)["avvia_orecchie"]
        with patch.object(urllib.request, "urlopen", side_effect=urllib.error.URLError(TimeoutError())), \
                patch.object(subprocess, "Popen") as run:
            with self.assertRaises(urllib.error.URLError):
                start()
            run.assert_not_called()
