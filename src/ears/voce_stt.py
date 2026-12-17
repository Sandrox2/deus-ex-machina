# /// script
# requires-python = ">=3.11"
# dependencies = ["parakeet-mlx", "numpy"]
# ///
"""Orecchie locali della voce: Parakeet TDT 0.6b v3 (MLX) sul megamac, al posto di Gemini.

La pagina della voce (http://127.0.0.1:8770) riconosce da sola quando l'utente smette di parlare (VAD Silero nel browser)
e manda qui l'audio della frase: float32 mono 16 kHz, grezzo. Qui si trascrive (circa 0,1 s) e la frase va
all'MCP «voce» (POST 127.0.0.1:8770/richiesta), che la passa a Claude con voce_ascolta. Niente passa da Google.
Avvio: uv run --script voce_stt.py (porta 8771, solo su questo Mac). Lo avvia voce_apri se non è già acceso.
"""
# I capitoli stanno in cartelle separate: tutti i moduli si importano per nome (import note_live, import config...).
import sys as _sys
from pathlib import Path as _P
_SRC = _P(__file__).resolve().parent.parent
for _d in (_SRC, *(_SRC / _c for _c in ("ears", "voice", "router", "hands"))):
    if str(_d) not in _sys.path:
        _sys.path.insert(0, str(_d))
import json, uuid, queue, re, subprocess, tempfile, threading, time, urllib.request, wave
import config
import note_live
import mac_veloce
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import numpy as np
import mlx.core as mx
from parakeet_mlx import from_pretrained
from parakeet_mlx.audio import get_logmel

from revision import revision

SOURCE_REVISION = revision("ears")
PORTA = 8771
MCP = "http://127.0.0.1:8770"
config.DATI.mkdir(parents=True, exist_ok=True)
REGISTRO = config.DATI / "voce_registro.jsonl"  # cartella data/, ignorata da git
modello = None
errore_caricamento = False
blocco_avvio = threading.Lock()
WHISPER = Path(config.CONFIG["whisper_modello"]).expanduser()  # seconda lettura facoltativa (whisper-cli)
INCERTO = re.compile(r"\b(?:well|the|pretty|you|up is|screen|scream|counter|place of|please|file you|open|write|i'm|what|with|abre|essa|fácil|obrigado|você|gracias|por favor)\b|[ãõñ¿¡]", re.I)


def riascolta(audio, testo):
    """Seconda lettura solo per brevi trascrizioni sospette. Mai trasformare un falso amico in un comando a mano."""
    testo = re.sub(r"\b(?:v[uìi]?\s*p[iì]?\s*(?:enne|enna|n))\b", "VPN", testo, flags=re.I)
    if not INCERTO.search(testo) or len(audio) > 16000 * 8 or not WHISPER.is_file():
        return testo
    try:
        with tempfile.TemporaryDirectory(prefix="voce-it-") as tmp:
            wav = str(Path(tmp) / "frase.wav")
            with wave.open(wav, "wb") as w:
                w.setparams((1, 2, 16000, 0, "NONE", ""))
                w.writeframes((np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes())
            risposta = subprocess.run(["/opt/homebrew/bin/whisper-cli", "-m", str(WHISPER), "-l", "it",
                                        "-nt", "-np", "-nf", "-bs", "1", "-f", wav],
                                       capture_output=True, timeout=5, check=True, text=True)
            italiano = risposta.stdout.strip()
            if italiano and not italiano.startswith(("[", "(")) and not INCERTO.search(italiano):
                registra("seconda_lettura_it")
                return italiano
    except (OSError, subprocess.SubprocessError):
        registra("seconda_lettura_ko")
    return testo


def registra(evento: str, testo: str = ""):
    try:
        with REGISTRO.open("a") as f:
            f.write(json.dumps({"t": round(time.time(), 2), "ora": time.strftime("%H:%M:%S"),
                                "evento": evento, "testo": testo[:300]}, ensure_ascii=False) + "\n")
    except OSError:
        pass


lavori: "queue.Queue" = None  # MLX lega i suoi stream al thread: carica e trascrive sempre lo stesso thread


def trascrivi(audio: np.ndarray) -> str:
    fatto, esito = threading.Event(), {}
    lavori.put((audio, fatto, esito))
    fatto.wait(30)
    return esito.get("testo", "")


class Gestore(BaseHTTPRequestHandler):
    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "http://127.0.0.1:8770")
        self.send_header("Access-Control-Allow-Methods", "POST, GET, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")

    def _json(self, dati, codice=200):
        corpo = json.dumps(dati, ensure_ascii=False).encode()
        self.send_response(codice)
        self._cors()
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(corpo)))
        self.end_headers()
        self.wfile.write(corpo)

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.end_headers()

    def do_GET(self):
        if self.path == "/stato":
            self._json({"pronto": modello is not None, "note_live": True,
                        "errore": errore_caricamento, "revision": SOURCE_REVISION})
        else:
            self.send_error(404)

    def do_POST(self):
        if self.headers.get("Origin") not in (None, MCP):
            self.send_error(403)
            return
        if self.path == "/riprova":
            if self.headers.get("Origin") is not None or self.headers.get("Host") != f"127.0.0.1:{PORTA}":
                self.send_error(403)
                return
            self._json({"riavviato": riprova()})
            return
        if self.path == "/comando":
            # Frase già trascritta (detta mentre parlava Claude, eco già scartata dalla pagina): regole fisse, poi smistatore veloce.
            if self.headers.get("Origin") != MCP:
                self.send_error(403)
                return
            n = int(self.headers.get("Content-Length") or 0)
            testo = (json.loads(self.rfile.read(min(n, 4000)) or b"{}").get("testo") or "").strip()[:300]
            esito = note_live.aggiorna(uuid.uuid4().hex, testo, True) if testo else {"gestita": False}
            if testo and not esito.get("gestita"):
                esito = mac_veloce.prova(testo)
                registra("veloce", esito.pop("veloce", ""))
            self._json(esito)
            return
        live = re.fullmatch(r"/live/([0-9a-f]{32})/(parziale|fine|stop)", self.path)
        if live and (self.headers.get("Origin") != MCP or self.headers.get("Host") != f"127.0.0.1:{PORTA}"):
            self.send_error(403)
            return
        if live and live[2] == "stop":
            mac_veloce.scarta(live[1])
            self._json(note_live.aggiorna(live[1], "", True))
            return
        if not live and self.path not in ("/stt", "/prova"):  # /prova: trascrive senza passare la frase a Claude
            self.send_error(404)
            return
        n = int(self.headers.get("Content-Length") or 0)
        if n < 0 or n % 4 or n > 16000 * 4 * 300:
            self.send_error(400)
            return
        audio = np.frombuffer(self.rfile.read(n), dtype=np.float32)
        if modello is None or len(audio) < 16000 * 0.25:
            self._json({"testo": ""})
            return
        t = time.time()
        testo = trascrivi(audio)
        if not live or live[2] == "fine":
            testo = riascolta(audio, testo)
        if live:
            fine = live[2] == "fine"
            esito = note_live.aggiorna(live[1], testo, fine)
            if not fine and testo and not esito.get("gestita"):
                mac_veloce.anticipa(testo, live[1])
            if fine and testo and not esito.get("gestita"):
                esito = mac_veloce.prova(testo, live[1])
                registra("veloce", esito.pop("veloce", ""))
            if fine:
                mac_veloce.scarta(live[1])
                tipo = "ferma" if esito.get("avviso") else "dettata" if esito.get("scritta") else esito.get("azione")
                registra("stt_live", f"{time.time()-t:.2f}s {tipo or ('locale' if esito['gestita'] else 'claude')}")
            self._json({"testo": testo, **esito})
            return
        registra("stt_locale", f"{time.time() - t:.2f}s {len(audio) / 16000:.1f}s audio: {testo}")
        if testo and self.path == "/stt":
            req = urllib.request.Request(f"{MCP}/richiesta", data=json.dumps({"testo": testo}).encode(),
                                         headers={"Content-Type": "application/json"})
            try:
                urllib.request.urlopen(req, timeout=5).read()
            except Exception as ex:
                registra("stt_mcp_ko", str(ex))
        self._json({"testo": testo})

    def log_message(self, *a):
        pass


def riprova():
    """Only retry a failed load. A concurrent caller must not start another MLX worker."""
    global errore_caricamento
    with blocco_avvio:
        if not errore_caricamento or modello is not None:
            return False
        errore_caricamento = False
        threading.Thread(target=lavoratore, daemon=True).start()
        return True


def lavoratore():
    """Unico thread MLX: carica Parakeet, poi trascrive le frasi in fila."""
    global errore_caricamento
    try:
        carica()
    except Exception as ex:
        registra("stt_caricamento_ko", type(ex).__name__)
        with blocco_avvio:
            errore_caricamento = True
        return
    while True:
        audio, fatto, esito = lavori.get()
        try:
            mel = get_logmel(mx.array(audio, dtype=mx.float32), modello.preprocessor_config)
            esito["testo"] = modello.generate(mel)[0].text.strip()
        except Exception as ex:
            registra("stt_ko", str(ex))
        fatto.set()


def carica():
    global modello
    t = time.time()
    m = from_pretrained("mlx-community/parakeet-tdt-0.6b-v3")
    silenzio = np.zeros(16000, dtype=np.float32)
    mel = get_logmel(mx.array(silenzio, dtype=mx.float32), m.preprocessor_config)
    m.generate(mel)  # prima chiamata lenta (compilazione): si fa qui, non sulla prima frase
    modello = m
    registra("stt_pronto", f"{time.time() - t:.1f}s")


if __name__ == "__main__":
    lavori = queue.Queue()
    threading.Thread(target=lavoratore, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", PORTA), Gestore).serve_forever()
