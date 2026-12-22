# /// script
# requires-python = ">=3.11"
# dependencies = ["parakeet-mlx; sys_platform == 'darwin' and platform_machine == 'arm64'", "numpy"]
# ///
"""Orecchie locali della voce: Parakeet TDT 0.6b v3 (MLX) sul Mac, al posto di Gemini.

La pagina della voce (http://127.0.0.1:18770) riconosce da sola quando l'utente smette di parlare (VAD Silero nel browser)
e manda qui l'audio della frase: float32 mono 16 kHz, grezzo. Qui si trascrive (circa 0,1 s) e la frase va
all'MCP «voce» (POST 127.0.0.1:18770/richiesta), che la passa a Claude con voce_ascolta. Niente passa da Google.
Avvio: uv run --script voce_stt.py (porta 8771, solo su questo Mac). Lo avvia voce_apri se non è già acceso.
"""
# I capitoli stanno in cartelle separate: tutti i moduli si importano per nome (import note_live, import config...).
import sys as _sys
from pathlib import Path as _P
_SRC = _P(__file__).resolve().parent.parent
for _d in (_SRC, *(_SRC / _c for _c in ("ears", "voice", "router", "hands"))):
    if str(_d) not in _sys.path:
        _sys.path.insert(0, str(_d))
import atexit, io, json, platform, uuid, queue, re, shutil, signal, subprocess, tempfile, threading, time, urllib.request, wave
import config
import cloud
import dettato
import lettura
import note_live
import mac_veloce
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import numpy as np

from revision import revision

SOURCE_REVISION = revision("ears")
PORTA = 8771
MCP = "http://127.0.0.1:18770"
config.DATI.mkdir(parents=True, exist_ok=True)
REGISTRO = config.DATI / "voce_registro.jsonl"  # cartella data/, ignorata da git
modello = None
errore_caricamento = False
blocco_avvio = threading.Lock()
# Seconda lettura in italiano, facoltativa: serve il modello di Whisper e whisper.cpp (brew install whisper-cpp).
WHISPER = Path(config.CONFIG["whisper_modello"]).expanduser()
WHISPER_SERVER = shutil.which("whisper-server") or "/opt/homebrew/bin/whisper-server"
WHISPER_CLI = shutil.which("whisper-cli") or "/opt/homebrew/bin/whisper-cli"
PORTA_WHISPER = 8772
# Nomi propri e sigle che l'utente dice spesso (config.json, chiave «parole»). Il servizio cloud le riceve tutte.
# A Whisper solo le prime quattro: misurato il 17/12/2026, un suggerimento più lungo fa scrivere «Ciao» per «No».
PAROLE = [str(p) for p in config.CONFIG.get("parole") or []]
PROMPT_WHISPER = ", ".join(PAROLE[:4])
# Un solo motore per frase, scelto dalla lingua (menu di Voce, POST /lingua; all'avvio config «lingua»):
# «auto»: Parakeet, 0,1 s, riconosce la lingua da solo e sulle frasi corte a volte sbaglia (non si lascia fissare:
#         provato il 17/12/2026, spingerlo verso l'italiano non migliora e a peso alto inventa frasi);
# «it», «en»: lingua fissata, circa 0,5 s: il servizio cloud di «trascrizione», o Whisper in locale se è «locale».
# Parakeet scrive comunque le parole in diretta nella capsula e trascrive se il motore scelto non risponde.
try:
    SERVIZIO = cloud.servizio()
    ERRORE_CONFIG = ""
except ValueError as _ex:
    SERVIZIO, ERRORE_CONFIG = None, str(_ex)
LOCALE = platform.machine() == "arm64" and config.CONFIG.get("parakeet", True) is not False
# Rilettura di Whisper sulle frasi corte, solo con «auto»: meno errori di lingua, mezzo secondo in più a frase.
SECONDA_LETTURA = config.CONFIG.get("seconda_lettura", True) is not False
LINGUE = ("auto", "it", "en")
FILE_LINGUA = config.DATI / "lingua.json"   # la scelta fatta dal menu, che sopravvive a un riavvio


def lingua_iniziale() -> str:
    try:
        scelta = json.loads(FILE_LINGUA.read_text()).get("lingua")
    except (OSError, ValueError, AttributeError):
        scelta = None
    scelta = scelta or config.CONFIG.get("lingua") or "auto"
    return scelta if scelta in LINGUE else "auto"


lingua = lingua_iniziale()


def _wav(audio) -> bytes:
    scatola = io.BytesIO()
    with wave.open(scatola, "wb") as w:
        w.setparams((1, 2, 16000, 0, "NONE", ""))
        w.writeframes((np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes())
    return scatola.getvalue()


def avvia_whisper():
    """Whisper resta caricato in un servizio solo locale: mezzo secondo a frase, contro i due di un avvio ogni volta."""
    if not WHISPER.is_file() or not Path(WHISPER_SERVER).is_file():
        return
    try:
        urllib.request.urlopen(f"http://127.0.0.1:{PORTA_WHISPER}/", timeout=0.5).close()
    except OSError:
        figlio = subprocess.Popen([WHISPER_SERVER, "-m", str(WHISPER), "-l", "it", "-nt", "-nf", "-bs", "1", "-sns",
                                   "--host", "127.0.0.1", "--port", str(PORTA_WHISPER)],
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        atexit.register(figlio.terminate)
    for _ in range(40):  # la prima lettura compila i nuclei grafici: si paga qui, non sulla prima frase
        if whisper_servizio(np.zeros(8000, dtype=np.float32)) is not None:
            registra("whisper_pronto")
            return
        time.sleep(0.5)
    registra("whisper_ko")


def whisper_servizio(audio, lingua_fissa: str = "it") -> "str | None":
    """None se il servizio non c'è: decide chi chiama se ripiegare."""
    confine = uuid.uuid4().hex
    campi = {"response_format": "json", "temperature": "0.0", "language": lingua_fissa,
             **({"prompt": PROMPT_WHISPER} if PROMPT_WHISPER and lingua_fissa == "it" else {})}
    corpo = b"".join(f'--{confine}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode()
                     for k, v in campi.items())
    corpo += (f'--{confine}\r\nContent-Disposition: form-data; name="file"; filename="frase.wav"\r\n'
              "Content-Type: audio/wav\r\n\r\n").encode() + _wav(audio) + f"\r\n--{confine}--\r\n".encode()
    req = urllib.request.Request(f"http://127.0.0.1:{PORTA_WHISPER}/inference", data=corpo,
                                 headers={"Content-Type": f"multipart/form-data; boundary={confine}"})
    try:
        with urllib.request.urlopen(req, timeout=3) as r:
            return str(json.load(r).get("text") or "").strip()
    except (OSError, ValueError):
        return None


def whisper_comando(audio) -> "str | None":
    """Ripiego senza servizio: un avvio a frase, circa due secondi. Solo per le trascrizioni con segni di altra lingua."""
    try:
        with tempfile.TemporaryDirectory(prefix="voce-it-") as tmp:
            wav = Path(tmp) / "frase.wav"
            wav.write_bytes(_wav(audio))
            return subprocess.run([WHISPER_CLI, "-m", str(WHISPER), "-l", "it", "-nt", "-np", "-nf", "-bs", "1",
                                   "-f", str(wav)], capture_output=True, timeout=5, check=True, text=True).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None


def rifinisci(testo):
    if lettura.riempitivo(testo):
        registra("riempitivo")
        return ""
    return re.sub(r"\b(?:v[uìi]?\s*p[iì]?\s*(?:enne|enna|n))\b", "VPN", testo, flags=re.I)


def motore(di: "str | None" = None) -> str:
    """Chi trascrive la frase finita con quella lingua (senza argomento: quella scelta adesso). Uno solo, mai due."""
    lingua = di or globals()["lingua"]
    if lingua == "auto":
        return "parakeet" if LOCALE else "cloud" if SERVIZIO else "nessuno"
    if SERVIZIO:
        return "cloud"
    if WHISPER.is_file():
        return "whisper"
    return "parakeet" if LOCALE else "nessuno"


def lingue_disponibili() -> list:
    fisse = bool(SERVIZIO) or WHISPER.is_file()
    return [l for l in LINGUE if (l == "auto" and (LOCALE or SERVIZIO)) or (l != "auto" and fisse)]


def pronto() -> bool:
    m = motore()
    if m == "parakeet":
        return modello is not None
    if m == "cloud":
        return bool(config.chiave(SERVIZIO["chiave"], obbligatoria=False))
    return m == "whisper"


def serve_whisper() -> bool:
    return WHISPER.is_file() and ((SECONDA_LETTURA and LOCALE) or (SERVIZIO is None and lingua != "auto"))


def scegli_lingua(nuova: str) -> bool:
    global lingua
    if nuova not in lingue_disponibili():
        return False
    lingua = nuova
    try:
        FILE_LINGUA.write_text(json.dumps({"lingua": nuova}))
    except OSError:
        pass
    registra("lingua", f"{nuova} ({motore()})")
    if serve_whisper():
        threading.Thread(target=avvia_whisper, daemon=True).start()
    return True


def trascrivi_frase(audio, fine: bool) -> str:
    """Parziali: solo Parakeet, per la capsula, mai un servizio. Frase finita: il motore della lingua scelta.
    Se quel motore non risponde, Parakeet (se c'è) trascrive al suo posto: niente secondo giro da aspettare."""
    if not fine:
        return trascrivi(audio) if modello is not None else ""
    m = motore()
    fissa = None if lingua == "auto" else lingua
    if m == "cloud":
        testo = dal_cloud(audio, fissa)
        # Vuoto non vuol dire silenzio: il rilevatore ha già sentito voce, e ElevenLabs perde a volte «sì» e «no».
        if testo or (testo is not None and modello is None):
            return testo
        if testo == "":
            registra("stt_cloud_vuota")
    elif m == "whisper":
        t = time.time()
        testo = whisper_servizio(audio, fissa)
        if testo is not None:
            registra("stt_whisper", f"{time.time() - t:.2f}s {fissa}")
            return rifinisci(testo)
        registra("stt_whisper_ko")
    if modello is None:
        return ""
    testo = trascrivi(audio)
    return riascolta(audio, testo) if m == "parakeet" else rifinisci(testo)


def pezzi(audio, lungo=30, cerca=3):
    """Un parlato lungo si trascrive a pezzi di mezzo minuto, tagliati nel punto più silenzioso vicino al confine."""
    passo, finestra, parti = lungo * 16000, 3200, []
    while len(audio) > passo + cerca * 16000:
        zona = audio[passo - cerca * 16000:passo + cerca * 16000]
        energia = [float(np.abs(zona[i:i + finestra]).mean()) for i in range(0, len(zona) - finestra, 800)]
        taglio = passo - cerca * 16000 + int(np.argmin(energia)) * 800 + finestra // 2
        parti.append(audio[:taglio])
        audio = audio[taglio:]
    return parti + [audio]


def detta(audio) -> "str | None":
    """Dettatura: sempre in locale con Parakeet, qualunque sia la lingua scelta per la conversazione.
    Senza Parakeet (Mac Intel, o spento in config) trascrive il motore della frase finita.
    None se nessuna lettura è riuscita. Un pezzo mancante si vede: al suo posto c'è […]."""
    if modello is None:
        return trascrivi_frase(audio, True)
    letti = [leggi(parte).get("testo") for parte in pezzi(audio)]
    if all(t is None for t in letti):
        return None
    testo = " ".join("[…]" if t is None else t for t in letti if t != "")
    return "" if lettura.riempitivo(testo) else rifinisci(testo)


dettati = {}  # dettature in corso: audio e testo stanno solo qui, fino al rilascio del tasto


def dettatura(ident: str, azione: str, da: int, campioni: bytes) -> "str | None":
    """Dettatura mentre si parla (ears/dettato.py): l'app manda solo l'audio nuovo e riceve il testo da mostrare.
    None: qui il filo è perso (servizio riavviato, Parakeet assente, ultima lettura non riuscita). L'app manda tutto
    a /detta al rilascio."""
    if azione == "stop":
        dettati.pop(ident, None)
        return ""
    if modello is None:
        return None
    if da == 0 and ident not in dettati:
        for vecchia in list(dettati)[:-1]:
            dettati.pop(vecchia, None)
        dettati[ident] = dettato.Dettato(trascrivi_parole)
    d = dettati.get(ident)
    if d is None or len(d.audio) != da:
        return None
    d.aggiungi(campioni)
    if azione == "fine":
        dettati.pop(ident, None)
    testo = d.fine() if azione == "fine" else d.passo()
    if azione == "fine":
        registra("dettatura_viva", f"{len(d.audio) / dettato.HZ:.1f}s audio, {d.passi} letture")
    return None if testo is None else "" if lettura.riempitivo(testo) else rifinisci(testo)


def dal_cloud(audio, fissa=None) -> "str | None":
    """None se il servizio non ha risposto: chi chiama decide se ripiegare su Parakeet."""
    t = time.time()
    try:
        testo = cloud.trascrivi(SERVIZIO, _wav(audio), PAROLE, lingua=fissa)
        registra("stt_cloud", f"{time.time() - t:.2f}s {SERVIZIO['nome']} {fissa or 'auto'}")
        return rifinisci(testo)
    except cloud.Errore as ex:
        registra("stt_cloud_ko", f"{SERVIZIO['nome']}: {ex}")
        return None


def riascolta(audio, testo):
    """Seconda lettura in italiano per le frasi corte o sospette. Mai trasformare un falso amico in un comando a mano."""
    if lettura.riempitivo(testo):
        registra("riempitivo")
        return ""
    if (SECONDA_LETTURA and lingua == "auto" and WHISPER.is_file()
            and lettura.serve_seconda(testo, len(audio) / 16000, sicura=mac_veloce.fissa(testo))):
        t = time.time()
        italiano = whisper_servizio(audio)
        if italiano is None and (lettura.INCERTO.search(testo) or lettura.altro_alfabeto(testo)):
            italiano = whisper_comando(audio)
        if italiano is None:
            registra("seconda_lettura_ko")
        scelta = lettura.scegli(testo, italiano)
        if scelta != testo:
            registra("seconda_lettura_it", f"{time.time() - t:.2f}s «{testo}» → «{scelta}»")
            testo = scelta
    return rifinisci(testo)


def fatta(testo: str, esito: dict):
    """Una frase eseguita qui non arriva a Claude: gli si lascia una riga, così sa cosa è successo e può correggere."""
    tipo = "ferma" if esito.get("avviso") else "dettata" if esito.get("scritta") else esito.get("azione") or "locale"
    registra("fatta_sul_mac", f"{tipo}: {testo}")
    req = urllib.request.Request(f"{MCP}/locale", data=json.dumps({"testo": testo, "azione": tipo}).encode(),
                                 headers={"Content-Type": "application/json"})
    try:
        urllib.request.urlopen(req, timeout=1).read()
    except Exception:
        pass  # nessuna sessione ha la voce, o è una sessione di prima: il comando resta fatto
    return tipo


def registra(evento: str, testo: str = ""):
    try:
        with REGISTRO.open("a") as f:
            f.write(json.dumps({"t": round(time.time(), 2), "ora": time.strftime("%H:%M:%S"),
                                "evento": evento, "testo": testo[:300]}, ensure_ascii=False) + "\n")
    except OSError:
        pass


CORREZIONI = config.FILE_CONFIG.parent / "correzioni.json"  # dell'utente, ignorato da git


def corretta(testo: str, finita: bool) -> str:
    """Le correzioni dell'utente valgono per ogni lettura, non solo per l'ultima: un comando può partire già alla prima
    pausa. Il file si rilegge ogni volta, così una riga aggiunta vale subito. Se è rotto il testo resta com'è, e il
    registro lo dice."""
    try:
        nuovo = lettura.correggi(testo, json.loads(CORREZIONI.read_text(encoding="utf-8-sig"))) if testo else testo
    except FileNotFoundError:
        return testo
    except (OSError, ValueError, AttributeError) as ex:
        if finita:
            registra("correzioni_ko", f"{type(ex).__name__} {ex}")
        return testo
    if finita and nuovo != testo:
        registra("corretta", f"«{testo}» → «{nuovo}»")
    return nuovo


lavori: "queue.Queue" = None  # MLX lega i suoi stream al thread: carica e trascrive sempre lo stesso thread


def leggi(audio) -> dict:
    fatto, esito = threading.Event(), {}
    lavori.put((audio, fatto, esito))
    fatto.wait(30)
    return esito


def trascrivi(audio: np.ndarray) -> str:
    return leggi(audio).get("testo", "")


def trascrivi_parole(audio) -> "list | None":
    """Le parole con l'inizio e la fine di ciascuna, in secondi. None se la lettura non è riuscita."""
    return leggi(np.frombuffer(audio, dtype=np.float32)).get("parole")


class Gestore(BaseHTTPRequestHandler):
    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "http://127.0.0.1:18770")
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
            m = motore()
            self._json({"pronto": pronto(), "note_live": True, "revision": SOURCE_REVISION,
                        "lingua": lingua, "lingue": lingue_disponibili(),
                        # Per ogni lingua chi trascrive e dove: il menu lo scrive accanto a ciascuna scelta.
                        "motori": {l: SERVIZIO["nome"] if motore(l) == "cloud" else motore(l) for l in lingue_disponibili()},
                        "trascrizione": SERVIZIO["nome"] if m == "cloud" else m,
                        "errore": bool(ERRORE_CONFIG) or (m == "parakeet" and errore_caricamento)
                                  or (m == "cloud" and not pronto())})
        else:
            self.send_error(404)

    def do_POST(self):
        if self.headers.get("Origin") not in (None, MCP):
            self.send_error(403)
            return
        if self.path == "/lingua":
            # Solo dal menu di Voce su questo Mac: nessun Origin e l'indirizzo locale esatto.
            if self.headers.get("Origin") is not None or self.headers.get("Host") != f"127.0.0.1:{PORTA}":
                self.send_error(403)
                return
            n = int(self.headers.get("Content-Length") or 0)
            try:
                nuova = json.loads(self.rfile.read(min(n, 200)) or b"{}").get("lingua")
            except (ValueError, AttributeError):
                nuova = None
            self._json({"ok": scegli_lingua(nuova), "lingua": lingua}, 200 if nuova in LINGUE else 400)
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
            if esito.get("gestita"):
                fatta(testo, esito)
            self._json(esito)
            return
        live = re.fullmatch(r"/live/([0-9a-f]{32})/(parziale|pausa|fine|stop)", self.path)
        if live and (self.headers.get("Origin") != MCP or self.headers.get("Host") != f"127.0.0.1:{PORTA}"):
            self.send_error(403)
            return
        if live and live[2] == "stop":
            mac_veloce.scarta(live[1])
            esito = note_live.aggiorna(live[1], "", True)
            prima = esito.pop("anticipo", None)
            esito.pop("resto", None)
            if prima:
                fatta(prima["testo"], prima)  # la frase non è finita, ma il suo primo pezzo è già stato eseguito
            self._json(esito)
            return
        # /prova: trascrive senza passare la frase a Claude. /detta: dettatura, solo Parakeet, per scrivere dove sta il cursore.
        # /detta/<id>/parziale|fine/<campioni già mandati>: la stessa, scritta mentre si parla.
        viva = re.fullmatch(r"/detta/([0-9a-f]{32})/(parziale|fine|stop)/(\d{1,8})", self.path)
        if not live and not viva and self.path not in ("/stt", "/prova", "/detta"):
            self.send_error(404)
            return
        n = int(self.headers.get("Content-Length") or 0)
        if n < 0 or n % 4 or n > 16000 * 4 * 300:
            self.send_error(400)
            return
        corpo = self.rfile.read(n)
        if viva:
            testo = dettatura(viva[1], viva[2], int(viva[3]), corpo)
            self._json({} if testo is None else {"testo": testo}, 409 if testo is None else 200)
            return
        audio = np.frombuffer(corpo, dtype=np.float32)
        if self.path == "/detta" and not pronto():
            self._json({}, 503)  # «non ancora» non è «non ha detto niente»: l'app ha già scritto delle parole
            return
        if not pronto() or len(audio) < 16000 * 0.25:
            self._json({"testo": ""})
            return
        t = time.time()
        if self.path == "/detta":
            # Il testo dettato non entra nel registro: solo quanto è durato e quanto ci è voluto.
            testo = detta(audio)
            registra("dettatura", f"{time.time() - t:.2f}s {len(audio) / 16000:.1f}s audio" + (" ko" if testo is None else ""))
            self._json({} if testo is None else {"testo": testo}, 503 if testo is None else 200)
            return
        finita = not live or live[2] == "fine"
        testo = corretta(trascrivi_frase(audio, finita), finita)
        if live:
            fine = live[2] == "fine"
            esito = note_live.aggiorna(live[1], testo, fine, live[2] == "pausa")
            # La prima clausola può essere già partita su un parziale: qui resta da decidere solo il resto.
            prima, resto = esito.pop("anticipo", None), esito.pop("resto", None)
            if esito.get("partita"):
                registra("anticipo", f"{time.time()-t:.2f}s {esito['partita']}")
            if prima:
                fatta(prima["testo"], prima)
            da_fare = resto if prima else testo
            if not fine and testo and not esito.get("gestita") and not esito.get("partita"):
                mac_veloce.anticipa(testo, live[1])
            if fine and da_fare and not esito.get("gestita"):
                if prima:
                    esito = note_live.aggiorna(uuid.uuid4().hex, da_fare, True)
                if not esito.get("gestita"):
                    esito = mac_veloce.prova(da_fare, live[1])
                    registra("veloce", esito.pop("veloce", ""))
            if fine:
                mac_veloce.scarta(live[1])
                registra("stt_live", f"{time.time()-t:.2f}s {fatta(da_fare, esito) if esito.get('gestita') else 'claude'}")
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
            letto = modello.generate(mel)[0]
            esito["parole"] = dettato.parole_di(letto)
            esito["testo"] = letto.text.strip()
        except Exception as ex:
            registra("stt_ko", str(ex))
        fatto.set()


def carica():
    global modello, mx, get_logmel
    # Solo qui: chi trascrive nel cloud non scarica né il modello né MLX (che esiste solo su Apple Silicon).
    import mlx.core as mx
    from parakeet_mlx import from_pretrained
    from parakeet_mlx.audio import get_logmel
    t = time.time()
    # MLX tiene da parte la memoria di ogni lunghezza mai letta: con la dettatura dal vivo, cinque letture al secondo
    # tutte diverse, arrivava a 5 GB in dieci secondi. Con il limite la velocità è la stessa (misurato il 22/12/2026).
    mx.set_cache_limit(256 * 2 ** 20)
    m = from_pretrained("mlx-community/parakeet-tdt-0.6b-v3")
    silenzio = np.zeros(16000, dtype=np.float32)
    mel = get_logmel(mx.array(silenzio, dtype=mx.float32), m.preprocessor_config)
    m.generate(mel)  # prima chiamata lenta (compilazione): si fa qui, non sulla prima frase
    modello = m
    registra("stt_pronto", f"{time.time() - t:.1f}s")


if __name__ == "__main__":
    lavori = queue.Queue()
    signal.signal(signal.SIGTERM, lambda *a: _sys.exit(0))  # chiude anche Whisper, avviato da qui
    if ERRORE_CONFIG:
        registra("trascrizione_ko", ERRORE_CONFIG)
    registra("lingua", f"{lingua} ({motore()})")
    if LOCALE:
        threading.Thread(target=lavoratore, daemon=True).start()
    if serve_whisper():
        threading.Thread(target=avvia_whisper, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", PORTA), Gestore).serve_forever()
