"""Voice lives in one Claude session at a time. Opening it elsewhere takes it over, even mid-work."""
import ast
import errno
import json
import socket
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import Mock

SRC = Path(__file__).resolve().parents[1] / "src"
NAMES = {"avvia_pagina", "chiedi_la_voce", "cedi"}


def session(port, can_yield=True):
    """One Claude session's copy of the voice server globals, with the real handoff functions."""
    ns = {"errno": errno, "threading": threading, "time": time, "urllib": urllib, "PORTA": port,
          "ThreadingHTTPServer": ThreadingHTTPServer, "registra": Mock(), "avviato": threading.Event(),
          "ceduta": threading.Event(), "server": None, "presa_alle": 0.0}

    class Gestore(BaseHTTPRequestHandler):
        def do_POST(self):
            if self.path != "/cedi" or not can_yield:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"{}")
            ns["cedi"]()

        def log_message(self, *a):
            pass
    ns["Gestore"] = Gestore
    path = SRC / "voice/voce_mcp.py"
    body = [n for n in ast.parse(path.read_text()).body if getattr(n, "name", "") in NAMES]
    exec(compile(ast.Module(body=body, type_ignores=[]), str(path), "exec"), ns)
    return ns


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Handoff(unittest.TestCase):
    def test_second_session_takes_the_voice(self):
        port = free_port()
        first, second = session(port), session(port)
        first["avvia_pagina"]()
        self.assertTrue(first["avviato"].is_set())
        first["registra"].assert_not_called()          # nobody had it: opened, not taken

        second["avvia_pagina"]()                       # mid-work in another session: just open it there
        self.assertTrue(second["avviato"].is_set() and second["presa_alle"] > 0)
        self.assertTrue(first["ceduta"].is_set() and not first["avviato"].is_set())
        first["registra"].assert_called_with("voce_ceduta")

        first["avvia_pagina"]()                        # and back again
        self.assertTrue(first["avviato"].is_set() and not first["ceduta"].is_set())
        self.assertTrue(second["ceduta"].is_set())
        first["cedi"]()

    def test_opening_after_the_other_window_was_closed_is_wanted_too(self):
        # Nobody holds the port any more. To the app this is another session: unless it is told that the user asked
        # for it, it switches the microphone off and Claude waits for a voice that nobody hears.
        only = session(free_port())
        before = time.monotonic()
        only["avvia_pagina"]()
        self.assertGreaterEqual(only["presa_alle"], before)
        only["cedi"]()

    def test_old_holder_is_reported(self):
        port = free_port()
        old, new = session(port, can_yield=False), session(port)
        old["avvia_pagina"]()
        with self.assertRaisesRegex(RuntimeError, "non sa cederla"):
            new["avvia_pagina"]()
        self.assertFalse(new["avviato"].is_set())
        self.assertTrue(old["avviato"].is_set())
        old["cedi"]()


if __name__ == "__main__":
    unittest.main()
