# /// script
# requires-python = ">=3.11"
# dependencies = ["google-genai>=3.11.0", "mcp>=1.2,<2"]
# ///
"""MCP «voce»: Parakeet trascrive in locale, Claude Code decide, ElevenLabs legge le risposte.

Dopo un comando visibile sul Mac si torna direttamente a voce_ascolta.
Registrazione: claude mcp add voce -s user -- uv run --script <percorso di questo file>
Pagina su http://127.0.0.1:18770, solo su questo Mac. Le chiavi restano qui (variabili d'ambiente o file
indicato da VOCE_ENV_FILE); al browser va un token per una conversazione.
"""
import asyncio, collections, errno, json, os, queue, re, select, shutil, socket, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from google import genai

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))  # config.py sta in src/
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "eyes"))  # capitolo «occhi»
import occhi
import config
from config import NOME
from revision import revision
SOURCE_REVISION = revision("voice")
VOICE_ID = config.CONFIG["elevenlabs_voice_id"]  # voce ElevenLabs, configurabile in config/config.json
MODEL_ID = config.CONFIG["elevenlabs_model_id"]
# Velocità della voce ElevenLabs: l'API accetta da 0.7 a 1.2. Si cambia con "elevenlabs_speed" in config/config.json.
VELOCITA = min(1.2, max(0.7, float(config.CONFIG.get("elevenlabs_speed", 1.2))))
import urllib.error, urllib.request


def sintesi_mac(testo: str) -> tuple[bytes, str]:
    """Riserva: voce italiana del Mac (Alice), se ElevenLabs non risponde."""
    import tempfile, os
    d = tempfile.mkdtemp(prefix="voce-")
    aiff, m4a = os.path.join(d, "v.aiff"), os.path.join(d, "v.m4a")
    subprocess.run(["say", "-v", "Alice", "-r", "200", "-o", aiff, testo], check=True, timeout=60)
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", aiff, m4a], check=True, timeout=60)
    dati = Path(m4a).read_bytes()
    for f in (aiff, m4a):
        os.unlink(f)
    os.rmdir(d)
    return dati, "audio/mp4"


ELEVEN_SPENTA = False  # chiave rifiutata (401/400 di autenticazione): non si riprova fino al riavvio


def sintesi_gemini(testo: str) -> bytes:
    """Seconda voce: Gemini TTS (WAV), stessa chiave della trascrizione. Circa 3 secondi a frase."""
    global client
    import base64
    client = client or genai.Client(api_key=chiave(), http_options={"api_version": "v1beta"})
    it = client.interactions.create(model="gemini-3.8-flash-tts", input=testo, store=False,
                                    response_modalities=["audio"], api_version="v1beta",
                                    generation_config={"speech_config": [{"voice": "Charon", "language": "it-IT"}]})
    dati = it.output_audio.data
    return base64.b64decode(dati) if isinstance(dati, str) else dati


def voce_di_claude(testo: str) -> tuple[bytes, str]:
    global ELEVEN_SPENTA
    if not ELEVEN_SPENTA:
        try:
            return sintesi(testo), "audio/mpeg"
        except Exception as ex:
            registra("elevenlabs_ko", str(ex))
            if "400" in str(ex) or "401" in str(ex):
                ELEVEN_SPENTA = True
    try:
        return sintesi_gemini(testo), "audio/wav"
    except Exception as ex:
        registra("gemini_tts_ko", str(ex))
        return sintesi_mac(testo)


def chiave_elevenlabs() -> str:
    """Chiave ElevenLabs: ELEVENLABS_API_KEY da ambiente o dal file env (VOCE_ENV_FILE)."""
    return config.chiave("ELEVENLABS_API_KEY")


def apri_flusso(testo: str):
    """Risposta ElevenLabs in streaming, PCM 16 bit 24 kHz: i primi pezzi arrivano in qualche decimo di secondo."""
    corpo = json.dumps({"text": testo, "model_id": MODEL_ID,
                        "voice_settings": {"stability": 0.5, "similarity_boost": 0.9, "style": 0.2,
                                           "use_speaker_boost": True, "speed": VELOCITA}}).encode()
    req = urllib.request.Request(
        f"https://api.elevenlabs.io/v1/text-to-speech/{VOICE_ID}/stream?output_format=pcm_24000&optimize_streaming_latency=4",
        data=corpo, headers={"xi-api-key": chiave_elevenlabs(), "Content-Type": "application/json"})
    return urllib.request.urlopen(req, timeout=30)


def sintesi(testo: str) -> bytes:
    """MP3 della frase di Claude, parola per parola (ElevenLabs)."""
    corpo = json.dumps({"text": testo, "model_id": MODEL_ID, "optimize_streaming_latency": 4,
                        "voice_settings": {"stability": 0.5, "similarity_boost": 0.9, "style": 0.2,
                                           "use_speaker_boost": True, "speed": VELOCITA}}).encode()
    req = urllib.request.Request(f"https://api.elevenlabs.io/v1/text-to-speech/{VOICE_ID}",
                                 data=corpo, headers={"xi-api-key": chiave_elevenlabs(),
                                                      "Content-Type": "application/json", "Accept": "audio/mpeg"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read()
from mcp.server.fastmcp import FastMCP, Image

CARTELLA = Path(__file__).parent  # capitolo «voce»: qui sta la pagina HTML
ORECCHIE = CARTELLA.parent / "ears"  # chapter «ears»: voce_stt.py
PORTA = 18770  # non 8770: è la porta DPAP di Apple, e sharingd (AirDrop, Condivisione) la occupa quando vuole
MODELLO = "gemini-live-1"  # accetta testo a metà conversazione: serve per dire le risposte di Claude


def chiave() -> str:
    return config.chiave("GEMINI_LIVE_API_KEY")


ISTRUZIONI_GEMINI = (
    "Stai sempre in silenzio. Non rispondere mai, non salutare, non commentare. "
    f"Il tuo audio non viene ascoltato: servi solo a trascrivere quello che dice {NOME}."
)
STRUMENTO = {
    "type": "function", "name": "chiedi_a_claude",
    "description": f"Passa a Claude quello che {NOME} ha detto, parole intere.",
    "parameters": {"type": "object", "properties": {"testo": {"type": "string"}}, "required": ["testo"]},
}

richieste: "queue.Queue[str]" = queue.Queue()   # dalla pagina a Claude
risposte: "queue.Queue[tuple[str, bool]]" = queue.Queue()  # da Claude alla pagina: (testo, sta ancora lavorando)
fatte: "collections.deque[tuple[float, str, str]]" = collections.deque(maxlen=5)  # eseguite sul Mac senza Claude
avviato = threading.Event()
server = None                # il server della pagina, finché questa sessione tiene la voce
ceduta = threading.Event()   # un'altra sessione di Claude ha preso la voce
presa_alle = 0.0             # quando questa sessione l'ha presa da un'altra
CEDUTA = ("La voce è passata a un'altra sessione di Claude, su richiesta dell'utente. Qui il giro a voce è finito: "
          "non richiamare voce_ascolta né voce_rispondi. Il lavoro in corso continua in chat.")
ultima_scena = None  # che cosa c'era sullo schermo quando è arrivata l'ultima frase: mai nei registri
ultima_pagina = 0.0
ultimo_comando = 0.0


def proprietario():
    """PID della sessione che ha avviato questo server, anche se uv fa da intermediario."""
    pid = os.getppid()
    try:
        for _ in range(4):
            padre, nome = subprocess.check_output(
                ["ps", "-p", str(pid), "-o", "ppid=,comm="], text=True, timeout=1
            ).strip().split(None, 1)
            if Path(nome).name == "claude":
                return pid
            pid = int(padre)
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return None


PID_CLAUDE = proprietario()
client = None
config.DATI.mkdir(parents=True, exist_ok=True)
REGISTRO = config.DATI / "voce_registro.jsonl"  # tempi di ogni giro, per vedere dove si perde tempo (cartella data/, ignorata da git)


def registra(evento: str, testo: str = "") -> None:
    try:
        with REGISTRO.open("a") as f:
            f.write(json.dumps({"t": round(time.time(), 2), "ora": time.strftime("%H:%M:%S"),
                                "evento": evento, "testo": testo[:300]}, ensure_ascii=False) + "\n")
    except OSError:
        pass


def guarda_per_la_frase(frase: str = ""):
    """La scena si raccoglie mentre la frase è in coda: quando Claude la legge è già pronta.
    Se la frase chiede di aprire o premere qualcosa per nome, si guarda anche se quel nome è già a schermo:
    così Claude preme quello invece di andarlo a cercare."""
    global ultima_scena
    nome = occhi.chiesto(frase)
    scena = {"t": time.monotonic(), "pronta": threading.Event(), "testo": "", "attesa": 1.0 if nome else 0.6}

    def lavora():
        trovato, ricerca = {}, None
        if nome:
            def cerca():
                try:
                    trovato["riga"] = occhi.elenca(nome, occhi.a_schermo(nome))
                except Exception as ex:
                    registra("occhi_ko", type(ex).__name__)
            ricerca = threading.Thread(target=cerca, daemon=True)
            ricerca.start()
        try:
            scena["testo"] = occhi.descrivi(occhi.scena())
        except Exception as ex:
            registra("occhi_ko", type(ex).__name__)
        if ricerca:
            ricerca.join(max(0.0, 0.9 - (time.monotonic() - scena["t"])))
            scena["testo"] = "; ".join(p for p in (scena["testo"], trovato.get("riga")) if p)
        registra("scena", f"{time.monotonic() - scena['t']:.2f}s {'ok' if scena['testo'] else 'vuota'}"
                          + (" +schermo" if trovato.get("riga") else ""))
        scena["pronta"].set()
    ultima_scena = scena
    threading.Thread(target=lavora, daemon=True).start()


async def scena_della_frase() -> str:
    scena = ultima_scena
    if scena is None:
        return ""
    scadenza = time.monotonic() + scena.get("attesa", 0.6)
    while not scena["pronta"].is_set() and time.monotonic() < scadenza:
        await asyncio.sleep(0.02)
    if not scena["testo"]:
        return ""
    eta = time.monotonic() - scena["t"]
    quando = f"di {round(eta)} secondi fa, quando ha parlato" if eta > 15 else "mentre parlava"
    return f"\n[Scena {quando}: {scena['testo']}]"


async def prendi_frasi(attesa: float) -> "str | None":
    """Un ascolto annullato non deve restare in un thread a prendere la frase successiva."""
    scadenza = time.monotonic() + attesa
    while True:
        try:
            frasi = [richieste.get_nowait()]
            break
        except queue.Empty:
            residuo = scadenza - time.monotonic()
            if residuo <= 0 or ceduta.is_set():
                return None
            await asyncio.sleep(min(0.04, residuo))
    while True:
        try:
            frasi.append(richieste.get_nowait())
        except queue.Empty:
            break
    testo = " … ".join(f for f in frasi if f)
    registra("ascolto_preso", testo)
    return testo + fatte_sul_mac() + await scena_della_frase()


def fatte_sul_mac() -> str:
    """Le frasi che lo smistatore ha eseguito da solo dall'ultimo ascolto: Claude non le ha ricevute."""
    adesso, righe = time.monotonic(), []
    while fatte:
        quando, frase, azione = fatte.popleft()
        if adesso - quando < 120:
            righe.append(f"«{frase}» ({azione})")
    return f"\n[Eseguite sul Mac senza passare da te, prima di questa frase: {'; '.join(righe)}]" if righe else ""


def nuova_sessione() -> dict:
    global client
    client = client or genai.Client(api_key=chiave(), http_options={"api_version": "v1beta"})
    it = client.interactions.create(
        model=MODELLO, store=False, system_instruction=ISTRUZIONI_GEMINI,
        generation_config={"thinking_level": "low", "speech_config": [{"voice": "Fola", "language": "it-IT"}]},
        api_version="v1beta")
    tok = client.interactions.auth_tokens.create(it.id, api_version="v1beta")
    return {"interactionId": it.id, "authToken": tok.auth_token}


class Gestore(BaseHTTPRequestHandler):
    def _json(self, dati, codice=200):
        corpo = json.dumps(dati).encode()
        self.send_response(codice)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(corpo)))
        self.end_headers()
        self.wfile.write(corpo)

    def do_GET(self):
        global ultima_pagina
        if self.path in ("/", "/index.html"):
            corpo = (CARTELLA / "voce_mcp.html").read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(corpo)))
            self.end_headers()
            self.wfile.write(corpo)
        elif self.path == "/coda":
            adesso = time.monotonic()
            self._json({"in_attesa": richieste.qsize(), "claude": PID_CLAUDE, "revision": SOURCE_REVISION,
                        "passaggio": time.monotonic() - presa_alle < 15,  # cambio di sessione voluto: il microfono resta
                        "attiva": adesso - ultima_pagina < 8 and adesso - ultimo_comando < 120})
        elif self.path == "/risposta":  # attesa lunga: la pagina chiede se Claude ha risposto
            # Una scheda ricaricata non deve consumare le risposte della nuova connessione.
            scadenza = time.monotonic() + 25
            while time.monotonic() < scadenza:
                try:
                    if select.select([self.connection], [], [], 0)[0] and not self.connection.recv(1, socket.MSG_PEEK):
                        return
                except OSError:
                    return
                ultima_pagina = time.monotonic()
                try:
                    testo, continua = risposte.get_nowait()
                except queue.Empty:
                    time.sleep(0.05)
                    continue
                try:
                    self._json({"testo": testo, "continua": continua})
                    registra("risposta_alla_pagina", testo)
                except OSError:
                    risposte.put((testo, continua))
                return
            self._json({"testo": None})
        else:
            self.send_error(404)

    def do_POST(self):
        global ultimo_comando
        # Una pagina esterna non deve poter inviare una frase come se fosse dell'utente.
        # I client locali (voce_stt.py) non impostano Origin.
        if self.headers.get("Origin") not in (None, f"http://127.0.0.1:{PORTA}"):
            self.send_error(403)
            return
        if self.path == "/cedi":
            # Solo un'altra sessione su questo Mac, mai una pagina web: nessun Origin e l'indirizzo locale esatto.
            if self.headers.get("Origin") is not None or self.headers.get("Host") != f"127.0.0.1:{PORTA}":
                self.send_error(403)
                return
            self._json({"ok": True})
            cedi()
            return
        n = int(self.headers.get("Content-Length") or 0)
        dati = json.loads(self.rfile.read(n) or b"{}")
        try:
            if self.path == "/sessione":
                self._json(nuova_sessione())
            elif self.path == "/tts_flusso":  # voce a pezzi (PCM 24 kHz): parte mentre ElevenLabs la genera
                global ELEVEN_SPENTA
                testo = dati.get("testo", "")
                if ELEVEN_SPENTA:
                    self.send_error(503)
                    return
                try:
                    r = apri_flusso(testo)
                except Exception as ex:
                    registra("elevenlabs_ko", str(ex))
                    if "400" in str(ex) or "401" in str(ex):
                        ELEVEN_SPENTA = True
                    self.send_error(502)
                    return
                self.send_response(200)
                self.send_header("Content-Type", "audio/L16; rate=24000")
                self.end_headers()
                primo = True
                with r:
                    while True:
                        pezzo = r.read1(4096)
                        if not pezzo:
                            break
                        if primo:
                            registra("voce_primo_pezzo", testo)
                            primo = False
                        self.wfile.write(pezzo)
                        self.wfile.flush()
                registra("voce_pronta", testo)
            elif self.path == "/tts":
                mp3, tipo = voce_di_claude(dati.get("testo", ""))
                registra("voce_pronta", dati.get("testo", ""))
                self.send_response(200)
                self.send_header("Content-Type", tipo)
                self.send_header("Content-Length", str(len(mp3)))
                self.end_headers()
                self.wfile.write(mp3)
            elif self.path == "/locale":  # dalle orecchie: frase eseguita sul Mac senza Claude
                frase = str(dati.get("testo") or "").strip()[:200] if isinstance(dati, dict) else ""
                if frase:
                    fatte.append((time.monotonic(), frase, str(dati.get("azione") or "locale")[:40]))
                self._json({"ok": True})
            elif self.path == "/richiesta":
                testo = dati.get("testo") if isinstance(dati, dict) else None
                if not isinstance(testo, str) or not testo.strip():
                    self._json({"errore": "Frase vuota o non valida"}, 400)
                    return
                ultimo_comando = time.monotonic()
                richieste.put(testo.strip())
                guarda_per_la_frase(testo.strip())
                registra("frase_arrivata", testo.strip())
                self._json({"ok": True})
            else:
                self.send_error(404)
        except Exception as ex:
            self._json({"errore": str(ex)}, 500)

    def log_message(self, *a):
        pass


def cedi():
    """Un'altra sessione ha chiamato voce_apri: si libera la porta e il giro a voce qui finisce."""
    global server
    vecchio, server = server, None
    avviato.clear()
    ceduta.set()
    registra("voce_ceduta")
    if vecchio:
        threading.Thread(target=lambda: (vecchio.shutdown(), vecchio.server_close()), daemon=True).start()


def chiedi_la_voce():
    """Chiede alla sessione che tiene la voce di cederla. Chi non sa farlo è di una versione precedente."""
    richiesta = urllib.request.Request(f"http://127.0.0.1:{PORTA}/cedi", data=b"{}")
    try:
        urllib.request.urlopen(richiesta, timeout=2).read()
    except urllib.error.HTTPError as ex:
        ex.close()
        raise RuntimeError("Un'altra sessione di Claude tiene la voce con una versione che non sa cederla. "
                           "Va chiusa quella sessione, poi si richiama voce_apri.") from ex
    except OSError:
        pass  # si è già liberata, o sta chiudendo


def avvia_pagina():
    """La voce vive in una sessione alla volta. Chi la apre la prende da chi la tiene, anche a metà lavoro."""
    global server, presa_alle
    if avviato.is_set():
        return
    passaggio = False
    for tentativo in range(40):
        try:
            nuovo = ThreadingHTTPServer(("127.0.0.1", PORTA), Gestore)
            break
        except OSError as ex:
            if ex.errno != errno.EADDRINUSE:
                raise
            if not passaggio:
                chiedi_la_voce()
                passaggio = True
            time.sleep(0.1)
    else:
        raise RuntimeError(f"La porta {PORTA} della voce non si libera: la tiene un'altra sessione o un altro programma "
                           f"(lsof -nP -iTCP:{PORTA} -sTCP:LISTEN dice chi).")
    server = nuovo
    threading.Thread(target=nuovo.serve_forever, daemon=True).start()
    ceduta.clear()
    if passaggio:
        presa_alle = time.monotonic()
        registra("voce_presa")
    avviato.set()


mcp = FastMCP("voce", instructions=(
    f"Modalità conversazione a voce con {NOME}. Non caricare la skill «voce» per partire: le regole che servono sono qui. "
    "Quando chiede di parlare a voce: voce_apri e basta, ascolta già la prima frase (poi voce_ascolta o voce_rispondi). voce_apri funziona in qualsiasi sessione, "
    "anche a metà di un lavoro: prende la voce dalla sessione che la tiene. «Chiudi la voce»: voce_chiudi. "
    "Ogni frase arriva con una riga [Scena …]: è ciò che c'era sullo schermo mentre parlava (app davanti, "
    "finestra, elemento a fuoco, selezione, scheda di Safari). Parti da lì invece di guardare prima, e usala "
    "per capire «questo», «qui», «questa pagina». Quando chiede di aprire o premere qualcosa per nome, la riga "
    "dice anche se è già a schermo: «a schermo per «X»: 1) link «…»» vuol dire che è lì, e si preme quello con mani "
    "(get_window_state con query, poi click sul suo elemento) invece di cercarlo; se i candidati sono più di uno e "
    "non è chiaro quale, chiedi quale numerandoli («uno… due…») e prendi «il secondo», «due» o una parola del titolo "
    "come risposta. Se la riga dice «a schermo niente» o non c'è, prima guarda: voce_guarda(immagine=True) e leggi ciò che c'è (titoli nelle miniature, testo nelle immagini); si cerca sul web o altrove solo se nemmeno l'immagine lo mostra. "
    "Prima di dire che un'azione è riuscita chiama voce_guarda: mai riferire un esito che non hai visto. "
    f"Ogni frase ricevuta vale come un messaggio di {NOME} in chat. "
    "Comandi sul Mac, anche con strumenti diretti: esegui in silenzio, verifica, poi chiama direttamente "
    "voce_ascolta() senza annuncio né conferma di riuscita. Non dire «fatto» né chiedere cosa fare dopo. "
    "Usa mani.run_steps per una sequenza breve e observe per verificarla. In Note per vedere la finestra "
    "usa include_accessibility_tree=false, include_screenshot=true, max_dimension=900. "
    "A voce la finestra su cui lavori va davanti prima del primo clic (bring_to_front; launch_app apre in "
    "background). Proteggi la scheda Safari Voce, "
    "cerca prima il pannello richiesto nelle schede già aperte. Prima di ritentare leggi la coda con "
    "voce_ascolta(attesa_secondi=0). Per un processo lungo usa il background e controlla le correzioni. "
    "Parla se l'utente fa una domanda, chiede un resoconto, serve una conferma o c'è un problema. "
    "Per parlare usa voce_rispondi, che aspetta già la prossima frase. "
    "Risposte da parlato: al massimo tre frasi, circa 40 parole; prima la cosa che conta, poi offri il dettaglio "
    "(«vuoi i dettagli?») invece di elencarlo; niente elenchi, percorsi di file, sigle, numeri lunghi. "
    "La trascrizione sbaglia, soprattutto le frasi corte: leggila a orecchio («see» è sì, «speed» è SPID, "
    "«file login» è fai il login) e insieme alla scena. Se la lettura più probabile è un'azione che si annulla, "
    "falla senza chiedere; mai chiedere di ripetere due volte di fila né di parlare più piano. "
    "Una riga [Eseguite sul Mac senza passare da te: …] elenca le frasi che lo smistatore ha già eseguito da solo: "
    "non rifarle, e se una era sbagliata rimedia. Può essere l'inizio della frase che stai leggendo («Apri YouTube e "
    "cerca…»: YouTube si è aperto mentre parlava): allora fai solo il resto. "
    "Solo per lavori diversi dai comandi sul Mac che durano più di qualche secondo: "
    "prima voce_rispondi(«ci lavoro», ascolta=False), poi il lavoro, poi "
    f"voce_rispondi con l'esito. Se voce_rispondi o voce_ascolta restituiscono più frasi unite da «…», {NOME} "
    f"ha parlato più volte: conta l'ultima. Il giro continua finché {NOME} non dice di chiudere."))


def avvia_orecchie():
    """Parakeet in locale (voce_stt.py, porta 8771): se non risponde lo si avvia, staccato da questo processo.
    Il caricamento del modello dura qualche secondo; la pagina aspetta che /stato dica pronto."""
    try:
        with urllib.request.urlopen("http://127.0.0.1:8771/stato", timeout=1) as response:
            stato = json.load(response)
    except urllib.error.URLError as ex:
        if not isinstance(ex.reason, ConnectionRefusedError):
            raise
    else:
        if stato.get("errore"):
            with urllib.request.urlopen("http://127.0.0.1:8771/riprova", data=b"", timeout=2) as response:
                response.read()
        return
    with open(config.DATI / "voce_stt.log", "a") as registro:
        subprocess.Popen([shutil.which("uv") or str(Path.home() / ".local/bin/uv"), "run", "--quiet", "--script", str(ORECCHIE / "voce_stt.py")], cwd=ORECCHIE,
                         stdout=registro, stderr=registro, stdin=subprocess.DEVNULL, start_new_session=True)
    registra("stt_avviato")


def apri_interfaccia():
    """Use the installed Voce app if available. Only one client should consume replies."""
    import plistlib
    app = Path.home() / "Applications/Voce.app"
    try:
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if (info.get("CFBundleIdentifier") == "com.lemons.voce"
                and int(info.get("CFBundleVersion", 0)) >= 2
                and subprocess.run(["/usr/bin/open", "-g", str(app)], timeout=5).returncode == 0):
            return "Voce.app disponibile. Se è in pausa, attiva il microfono dalla capsula o con Ctrl+Opzione+Spazio."
    except (OSError, ValueError, TypeError, plistlib.InvalidFileException, subprocess.TimeoutExpired):
        pass
    subprocess.run(["/usr/bin/open", "-a", "Safari", f"http://127.0.0.1:{PORTA}"], check=True)
    return "Pagina aperta in Safari. Premi Parla."


@mcp.tool()
async def voce_apri(attesa_secondi: int = 240) -> str:
    """Avvia Parakeet, apre Voce.app (o Safari) e ascolta già la prima frase: non serve chiamare voce_ascolta subito dopo.
    Voce.app avvia il microfono al primo avvio, rispettando la pausa."""
    avvia_orecchie()
    try:
        await asyncio.to_thread(avvia_pagina)
    except RuntimeError as ex:
        return str(ex)
    aperta = await asyncio.to_thread(apri_interfaccia)
    registra("apri_fatto")
    testo = await prendi_frasi(attesa_secondi)
    if ceduta.is_set():
        return CEDUTA
    return f"{aperta} {NOME} (a voce): {testo}" if testo is not None else f"{aperta} {NESSUNA}"


@mcp.tool()
async def voce_guarda(immagine: bool = False):
    """Gli occhi: che cosa c'è adesso sullo schermo (app davanti, finestra, elemento a fuoco, selezione,
    scheda di Safari, finestre visibili), in due decimi di secondo. Usalo per verificare un'azione appena
    fatta prima di riferirne l'esito, o quando la scena arrivata con la frase non basta più. Con
    immagine=True aggiunge l'immagine della finestra davanti: solo se serve leggere o riconoscere qualcosa
    che l'elenco non dice."""
    testo = "Scena adesso: " + (occhi.descrivi(await asyncio.to_thread(occhi.scena)) or "non riesco a leggere lo schermo.")
    if not immagine:
        return testo
    import tempfile
    with tempfile.TemporaryDirectory(prefix="voce-occhi-") as cartella:
        foto = Path(cartella) / "finestra.jpg"
        try:
            presa = await asyncio.to_thread(occhi.fotografa, foto)
        except (OSError, ValueError, subprocess.SubprocessError):
            presa = False
        if not presa:
            return testo + " Immagine non disponibile."
        return [testo, Image(data=foto.read_bytes(), format="jpeg")]


@mcp.tool()
async def voce_chiudi() -> str:
    """Chiude il giro a voce in questa sessione e libera la voce, che si può riaprire qui o in un'altra
    sessione di Claude. Usalo quando l'utente dice di chiudere la voce o di spostarla altrove."""
    if not avviato.is_set():
        return "La voce non è aperta in questa sessione."
    cedi()
    ceduta.clear()
    return "Voce chiusa in questa sessione. Si riapre con voce_apri, qui o in un'altra sessione."


NESSUNA = "Nessuna frase in questo intervallo. Chiama voce_ascolta per continuare ad ascoltare."


@mcp.tool()
async def voce_ascolta(attesa_secondi: int = 240) -> str:
    """Ascolta in silenzio. Dopo un comando eseguito sul Mac usa direttamente questo strumento
    con l'attesa normale, senza dire «fatto». Con attesa_secondi=0 controlla solo le correzioni in coda."""
    if ceduta.is_set():
        return CEDUTA
    if not avviato.is_set():
        return "La voce non è aperta: chiama prima voce_apri."
    testo = await prendi_frasi(attesa_secondi)
    if ceduta.is_set():
        return CEDUTA
    if testo is None and attesa_secondi == 0:
        return "Nessuna correzione in coda. Prosegui solo il lavoro già autorizzato."
    return f"{NOME} (a voce): {testo}" if testo is not None else NESSUNA


@mcp.tool()
async def voce_rispondi(testo: str, ascolta: bool = True, attesa_secondi: int = 240) -> str:
    """Parla per rispondere a una domanda, riferire un risultato richiesto, chiedere conferma o segnalare
    un problema. Per un comando visibile riuscito usa invece voce_ascolta(). Con ascolta=True attende
    già la prossima frase; con ascolta=False torna subito."""
    if ceduta.is_set():
        return CEDUTA
    if not avviato.is_set():
        return "La voce non è aperta."
    nel_frattempo = await prendi_frasi(0)
    if nel_frattempo and re.search(
        r"(?:^| … )\s*(?:(?:ok|ehi)[, ]+)?(?:no|stop|aspetta|fermati|ferma|annulla|basta|lascia stare)\b",
        nel_frattempo, re.I
    ):
        registra("risposta_superata")
        return ("Risposta non pronunciata. Ferma il lavoro precedente e considera la correzione. "
                f"{NOME} (a voce): {nel_frattempo}")
    risposte.put((testo, not ascolta and not nel_frattempo))
    registra("risposta_data", testo)
    if nel_frattempo:
        return f"Detto. Intanto {NOME} aveva detto: {nel_frattempo}"
    if not ascolta:
        return "Detto. Fai il lavoro, poi voce_rispondi con l'esito."
    seguito = await prendi_frasi(attesa_secondi)
    if ceduta.is_set():
        return "Detto. " + CEDUTA
    return f"Detto. {NOME} (a voce): {seguito}" if seguito is not None else f"Detto. {NESSUNA}"


if __name__ == "__main__":
    print("voce MCP pronto", file=sys.stderr)
    mcp.run()
