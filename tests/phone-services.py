"""Stand-ins for Voce's two services, for tests/phone-call.sh: the voice server and the transcription.

Claude is an echo that answers "Ho sentito: ..." in the Mac's own voice. The transcription only says how long a phrase
was, unless VOCE_STT names a real one (http://127.0.0.1:8771/prova transcribes and passes nothing on).
"""
import array
import hashlib
import json
import os
import pathlib
import queue
import re
import subprocess
import tempfile
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

risposte = queue.Queue()
STT = os.environ.get("VOCE_STT", "")
BASE = int(os.environ.get("VOCE_PORTS", "18790"))


def detto(testo):
    """24 kHz, 16-bit mono speech, kept in build/ for the next run."""
    tenuto = pathlib.Path("build/phone-test") / (hashlib.sha1(testo.encode()).hexdigest() + ".raw")
    if tenuto.exists():
        return tenuto.read_bytes()
    with tempfile.NamedTemporaryFile(suffix=".wav") as f:
        subprocess.run(["say", "-o", f.name, "--data-format=LEI16@24000", testo], check=True)
        dati = f.read()
    dati = dati[dati.index(b"data") + 8:]
    tenuto.write_bytes(dati)
    return dati


class Servizio(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _json(self, dati):
        corpo = json.dumps(dati).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(corpo)))
        self.end_headers()
        self.wfile.write(corpo)


class Voce(Servizio):
    def do_GET(self):
        try:
            self._json({"testo": risposte.get(timeout=20), "continua": False})
        except queue.Empty:
            self._json({"testo": None})

    def do_POST(self):
        testo = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["testo"]
        if self.path == "/richiesta":
            print("claude <-", testo, flush=True)
            risposte.put("Ho sentito: " + testo + " " + os.environ.get("VOCE_REPLY", ""))
            return self._json({"ok": True})
        self.send_response(200)
        self.end_headers()
        dati = detto(testo)
        try:
            for i in range(0, len(dati), 4096):  # as it comes from the cloud: faster than speech, not all at once
                self.wfile.write(dati[i:i + 4096])
                time.sleep(0.02)
        except OSError:
            pass  # interrupted


class Orecchie(Servizio):
    def do_POST(self):
        corpo = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path == "/comando" or self.path.endswith("/stop"):
            return self._json({"gestita": False})
        audio = array.array("f", corpo)
        forza = (sum(x * x for x in audio[::7]) / max(1, len(audio[::7]))) ** 0.5
        testo, inizio = f"frase di {len(audio) / 16000:.1f} secondi", time.time()
        if STT:
            richiesta = urllib.request.Request(STT, data=corpo)
            testo = json.loads(urllib.request.urlopen(richiesta, timeout=20).read())["testo"]
        print(f"ears {re.sub('[0-9a-f]{32}', 'id', self.path)} {len(audio) / 16000:.2f}s rms={forza:.4f} in {time.time() - inizio:.2f}s: {testo}", flush=True)
        self._json({"testo": testo})


for porta, chi in ((BASE + 3, Voce), (BASE + 4, Orecchie)):
    threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", porta), chi).serve_forever).start()
