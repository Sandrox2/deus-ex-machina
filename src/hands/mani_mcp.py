#!/usr/bin/env python3
"""Mani MCP bridge between Claude Code and the Cua Driver proxy. Standard library only.

What it adds to the driver:
1. The emergency stop in the Voce menu. It is separate from the voice switch: Mani works in any Claude
   session, with or without voice. While ~/.cua-driver/mani.off exists every tool call is refused here, at
   once and without stopping the daemon, so no session loses its connection and releasing it is instant.
2. Survive the daemon. Stopping or expiring the daemon (24 hours at most) kills the driver's own proxy and
   used to disconnect Mani in every session. The bridge starts the daemon and the proxy again on the next
   request and replays the MCP handshake.
3. Stop before a step that cannot be undone. A click on an element named like Send, Pay, Sign, Publish or Delete,
   a menu item with such a name, the keys that send in Spark and Messages and the one that trashes in Finder are
   refused unless the call carries "conferma_utente": true, given only after the user said yes to that step. The
   bridge learns element names from the window reads that pass through it; a step it cannot name (coordinates, a
   token from a read it never saw) is let through. The rule used to live only in the skill.
4. The eyes. The tool `guarda` is answered here, not by the driver: the scene on screen (front app, window, focused
   element, selection, Safari tab, visible windows) and, on request, a picture of the whole screen. It used to be a
   tool of the voice server, so a session without voice had hands and no eyes.
5. Never in the user's way. A gesture asked in the foreground on a window that is not the front one is delivered in
   the background instead, and the answer says so: the user keeps working and nothing waits for them to stop.
6. The rules of use travel with the server instructions, so every session has them, with or without voice or skill.
7. What is known about an app arrives when the app is touched. The first answer about an app that has a file in
   skills/mani/app carries that file, once, instead of every session loading what is known about all of them.
8. Read back what a batch wrote. `type_text` alone reports whether the text is in the field; inside `run_steps` the
   driver only says "Inserted N char(s)", which is not a confirmation. When a batch ends by typing and reads nothing
   back, the bridge looks at the field and adds what it found. It never types again.
9. Stop when the user speaks. A phrase said while Claude works waits in the queue of the voice server, and it may be
   a correction: until that session has read it, a gesture is refused and only reading the screen is allowed. It was
   a hook of the voice skill, which a session that starts from the word "voce" does not load: a click went out one
   second after the user had said no.

Launched by `cua-mani mcp`. Messages are one JSON object per line, passed through untouched.
"""
import base64
import http.client
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "eyes"))
import occhi  # noqa: E402  standard library only, like this bridge
import voce_focus  # noqa: E402  same
SORGENTE = Path(__file__).resolve()
MTIME_AVVIO = SORGENTE.stat().st_mtime
OFF = Path(os.environ.get("MANI_OFF") or Path.home() / ".cua-driver/mani.off")
SPENTE = ("Mani bloccate dall'utente (menu di Voce, voce «Mani: controllo del Mac»). "
          "Le sblocca lui da quel menu o con `cua-mani on`.")
CADUTE = "Il driver delle mani si è fermato durante la richiesta. Riprova."
FERMO = ("Fermato prima di un passo che non si annulla: {cosa}. Non è stato eseguito niente. Dillo all'utente e "
         "aspetta il suo sì a questo passo; solo dopo ripeti la stessa chiamata con \"conferma_utente\": true. "
         "In un run_steps togli quel passo dal blocco: i passi prima vanno, quello si fa da solo dopo il sì.")
CONFERMA = "conferma_utente"
CONFERMA_SCHEMA = {"type": "boolean", "description": (
    "Solo dopo il sì esplicito dell'utente a questo passo: lascia passare un passo che invia, paga, firma, "
    "pubblica o cancella. Senza, il ponte di Mani lo ferma prima di eseguirlo.")}
GUARDATI = {"click", "double_click", "press_key", "hotkey", "type_text", "invoke_menu", "run_steps"}
AZIONI = {"click", "double_click", "right_click", "set_value", "type_text", "press_key", "hotkey", "scroll", "drag",
          "move_cursor"}
LETTURE = re.compile(r"^(get|list|check|verify|parse)_|_session$|^(health_report|zoom|clipboard_read)$")
PARLATO = ("L'utente ha parlato mentre lavoravi e la frase non è ancora letta: può essere una correzione. Questo passo non è "
           "stato eseguito. Leggila con voce_ascolta(attesa_secondi=0), poi decidi se serve ancora. Se sei un agente in "
           "background non leggerla tu, spetta alla conversazione principale: aspetta qualche secondo e riprova.")
# A label that starts with one of these verbs names a step that cannot be undone; so does a move to the trash.
IRREVERSIBILE = re.compile(
    r"^(invia|inviare|conferma|confermo|paga|pagare|acquista|compra|firma|firmare|pubblica|elimina|cancella|cestina|"
    r"svuota|trasmetti|inoltra|prenota|ritira|rinuncia|disdici|send|submit|confirm|pay|purchase|buy|place order|sign|"
    r"publish|post|delete|remove|empty|book|withdraw|transfer)\b|\b(sposta|metti|move)\b.*\b(cestino|trash)\b", re.I)
INNOCUO = re.compile(r"filtr|filter|ricerca|search|cerca\b|selezione|sign (in|up|out)|log ?in|accedi", re.I)
CAMPI = re.compile(r"text ?field|text ?area|combo ?box|search ?field", re.I)
RIGA = re.compile(r'\[(\d+)\]\s+(AX\w+)(?:\s+"((?:[^"\\]|\\.)*)")?(?:\s+=\s+"((?:[^"\\]|\\.)*)")?')
TOKEN = re.compile(r"^(s[0-9a-f]{8}):(\d+)$")
REGOLE = """Mani usa il Mac in ogni sessione, scritta o a voce: non servono né la voce né la skill per cominciare.
1. Quale app: quella davanti (guarda), finché l'utente non ne nomina un'altra. Quale strumento: app del Mac e pagine in Safari si fanno con mani. Un browser di automazione (jev-browser) solo se l'utente lo nomina, oppure per un modulo lungo o una lista da filtrare, dicendolo prima. Una pagina, uno strumento: non passare dall'uno all'altro a metà; se uno non riesce, dillo.
2. Davanti o dietro lo decide la finestra, non la voce. L'utente chiede di aprire, mostrare o fare qualcosa sulla pagina che sta guardando: bring_to_front, poi lavora lì. Tutto il resto si fa in background sulla finestra dov'è, mentre l'utente usa il Mac per altro: non fermarti e non aspettare che smetta. Un gesto "foreground" su una finestra che non è davanti il ponte lo consegna in background e lo dice.
3. guarda() mostra che cosa c'è a schermo: per orientarti e prima di riferire un esito.
4. Inviare, pagare, firmare, annullare, cancellare: solo dopo il sì dell'utente a quel passo."""
DIETRO = ("Consegnato in background: quella finestra non è davanti e l'utente può star usando il Mac. Continua così; se "
          "il gesto non ha avuto effetto agisci sull'elemento (element_token, set_value, invoke_menu). bring_to_front "
          "solo se l'utente vuole vederla.")
MOSTRA = {"bring_to_front", "launch_app"}
NOTE = HERE.parents[1] / "skills/mani/app"
RIPETI_NOTA = 1800  # seconds: a long session may have compacted the note away
CODA_RILETTA = 40   # the end of the text is enough, and shows a field that cut it short
CORTO = 6           # fewer characters than this are already somewhere in most windows: finding them proves nothing
RILETTO = {
    True: "Riletto dopo la scrittura: un campo di quella finestra contiene il testo.",
    False: "Riletto dopo la scrittura: il testo non risulta nel campo. Guarda la finestra prima di riscriverlo, può "
           "essere finito altrove o essere stato corretto dall'app.",
    None: "Scrittura non rileggibile in questa finestra: verifica con uno screenshot prima di dirla riuscita."}
GUARDA = "guarda"
GUARDA_TOOL = {"name": GUARDA, "description": (
    "Gli occhi: che cosa c'è adesso sullo schermo (app davanti, finestra, elemento a fuoco, selezione, scheda di "
    "Safari, finestre visibili), in un decimo di secondo, in qualsiasi sessione, con o senza voce. Usalo per "
    "orientarti prima di agire e per verificare un'azione prima di riferirne l'esito. Con immagine=true aggiunge "
    "l'immagine di tutto lo schermo, barra dei menu compresa: solo se serve leggere o riconoscere qualcosa che "
    "l'elenco non dice. Solo lettura."),
    "inputSchema": {"type": "object", "properties": {"immagine": {
        "type": "boolean", "description": "Aggiunge l'immagine di tutto lo schermo. Predefinito false."}}}}


def vedi(scena, immagine=False):
    """Content of a `guarda` answer: the scene in one line, and the screen as a JPEG when asked."""
    testo = "Scena adesso: " + (occhi.descrivi(scena) or "non riesco a leggere lo schermo.")
    if not immagine:
        return [{"type": "text", "text": testo}]
    with tempfile.TemporaryDirectory(prefix="mani-occhi-") as cartella:
        foto = Path(cartella) / "schermo.jpg"
        try:
            presa = occhi.fotografa(foto)
        except (OSError, ValueError, subprocess.SubprocessError):
            presa = False
        if not presa:
            return [{"type": "text", "text": testo + " Immagine non disponibile."}]
        return [{"type": "text", "text": testo},
                {"type": "image", "data": base64.b64encode(foto.read_bytes()).decode(), "mimeType": "image/jpeg"}]


def irreversibile(etichetta):
    etichetta = " ".join((etichetta or "").split())
    return bool(etichetta) and bool(IRREVERSIBILE.search(etichetta)) and not INNOCUO.search(etichetta)


def percorso_app(pid):
    """Executable path of a pid ('' when unknown): tells the apps apart."""
    try:
        return subprocess.run(["/bin/ps", "-o", "comm=", "-p", str(int(pid))], capture_output=True, text=True,
                              timeout=2).stdout.strip()
    except (OSError, ValueError, subprocess.SubprocessError):
        return ""


def pacchetto(percorso):
    """Bundle id of the app an executable belongs to ('' when there is none)."""
    m = re.match(r"(.+?\.app)/Contents/", percorso)
    try:
        return str(plistlib.loads((Path(m[1]) / "Contents/Info.plist").read_bytes()).get("CFBundleIdentifier") or "") if m else ""
    except (OSError, ValueError, plistlib.InvalidFileException):
        return ""


def nota_di(app):
    """The note file of an app, by bundle id (the file name) or by one of the names in its title. None without one."""
    app = str(app or "").strip().lower()
    for f in sorted(NOTE.glob("*.md")) if app else []:
        titolo = f.read_text().split("\n", 1)[0].lstrip("# ")
        if app in (f.stem.lower(), *(n.strip().lower() for n in titolo.split(","))):
            return f
    return None


def rileggi(finestra, testo):
    """Is the text in a field of that window? True, False, or None when no field can tell. The session is its own:
    a read made in the caller's session would void the element tokens it still holds."""
    coda = testo.strip()[-CODA_RILETTA:]
    if len(coda) < CORTO:
        return None
    comando = json.loads(os.environ.get("MANI_CALL") or "null")  # tests
    if not comando:
        if os.environ.get("MANI_CHILD"):
            return None
        comando = [occhi.CUA, "call", "--socket", str(occhi.SOCK), "run_steps"]
    controllo = {"role": "textfield", "value_contains": coda, "timeout_ms": 500}
    try:  # through stdin: arguments are visible to every process
        r = subprocess.run(comando, input=json.dumps({**finestra, "session": "rilettura", "steps": [{"expect": controllo}]}),
                           capture_output=True, text=True, timeout=3)
        esito = json.loads(r.stdout)
        if esito.get("ok") is True:
            return True
        # A final new line may have sent the text: then an empty field is what it should be.
        assente = (esito.get("steps") or [{}])[0].get("code") == "unexpected_state" and testo[-1] not in "\r\n"
        return False if assente else None
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        return None


def quale_app(nome_o_percorso):
    t = (nome_o_percorso or "").lower()
    if "spark" in t or "readdle" in t:
        return "spark"
    if "messages.app" in t or t in ("messaggi", "messages", "com.apple.mobilesms"):
        return "messaggi"
    if "finder.app" in t or t in ("finder", "com.apple.finder"):
        return "finder"
    return ""


def finestra_davanti():
    """The front ordinary window as {pid, window_id, app_name}; None when it cannot be read."""
    if os.environ.get("MANI_DAVANTI"):  # tests
        return json.loads(os.environ["MANI_DAVANTI"])
    if os.environ.get("MANI_CHILD"):
        return None
    try:
        r = subprocess.run([occhi.CUA, "call", "--socket", str(occhi.SOCK), "list_windows",
                            json.dumps({"on_screen_only": True})],
                           capture_output=True, text=True, timeout=1)
        finestre = [w for w in json.loads(r.stdout).get("windows", [])
                    if w.get("layer") == 0 and w.get("is_on_screen") and w.get("on_current_space", True)]
        return max(finestre, key=lambda w: w.get("z_index", 0), default=None)
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def ha_parlato():
    """Has the user said something that this very session has not read? About a millisecond when nobody has."""
    try:
        stato = voce_focus.coda()
        return bool(stato.get("frasi_in_attesa", stato.get("in_attesa"))) and voce_focus.stessa_sessione(stato.get("claude"))
    except (OSError, ValueError, http.client.HTTPException, subprocess.SubprocessError):
        return False   # no voice server, no phrases


def argomenti(passo):
    """(tool, arguments) of a run_steps step, in either of its two forms. The arguments are the step's own object."""
    if "tool" in passo:
        return passo["tool"], passo["args"] if isinstance(passo.get("args"), dict) else passo
    tool = next((k for k in passo if k in AZIONI), None)
    return tool, passo.get(tool) if tool else None


def proxy_command():
    if os.environ.get("MANI_CHILD"):  # tests
        return json.loads(os.environ["MANI_CHILD"])
    return ["/Applications/CuaDriver.app/Contents/MacOS/cua-driver", "mcp",
            "--socket", str(Path.home() / ".cua-driver/mani.sock")]


def ensure_daemon():
    if not os.environ.get("MANI_CHILD"):
        subprocess.run(["/bin/sh", str(HERE / "cua-mani"), "demone"], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=20)


class Bridge:
    def __init__(self, out):
        self.out = out
        self.lock = threading.Lock()   # output and bookkeeping
        self.child = None
        self.initialize = None         # the client's handshake, replayed to a new proxy
        self.initialized = None
        self.pending = set()           # request ids the current proxy still owes
        self.locali = set()            # request ids answered here (the eyes), still running
        self.replays = 0
        self.metodi = {}               # request id -> method, to recognise the answer to tools/list
        self.finestre = {}             # (pid, window_id) -> {row: (role, label)} from the reads seen
        self.snapshot = {}             # snapshot_id -> (pid, window_id)
        self.app_di_pid = {}
        self.dietro = set()            # request ids whose gesture was moved to the background
        self.note = {}                 # request id -> note to add to its answer
        self.note_date = {}            # note file -> when it was last given
        self.pacchetti = {}            # pid -> bundle id
        self.scritture = {}            # request id -> text a batch ends by typing, still to be read back

    def send(self, message):
        self.out.write(json.dumps(message, ensure_ascii=False) + "\n")
        self.out.flush()

    def read(self, child):
        for line in child.stdout:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            with self.lock:
                ident = message.get("id")
                if isinstance(ident, str) and ident.startswith("voce-replay-"):
                    continue           # answer to our own replayed handshake
                if "method" not in message:
                    self.pending.discard(ident)
                    metodo = self.metodi.pop(ident, None)
                    try:
                        if metodo == "initialize":
                            self.aggiungi_regole(message)
                        if ident in self.dietro:
                            self.dietro.discard(ident)
                            self.segnala(message)
                        if metodo == "tools/list":
                            self.aggiungi_conferma(message)
                        elif metodo == "tools/call":
                            self.impara(message.get("result"))
                        nota = self.note.pop(ident, None)
                        if nota:
                            self.segnala(message, nota, "nota_app")
                        scritto = self.scritture.pop(ident, None)
                        finestra = self.finestra_scritta(message) if scritto else None
                        if finestra:
                            self.locali.add(ident)
                            threading.Thread(target=self.rispondi_riletto, args=(message, finestra, scritto),
                                             daemon=True).start()
                            continue
                    except Exception:
                        pass               # learning names never breaks an answer
                self.send(message)
        with self.lock:
            if self.child is child:
                self.child = None
                for ident in sorted(self.pending, key=str):
                    self.send({"jsonrpc": "2.0", "id": ident, "result": {
                        "isError": True, "content": [{"type": "text", "text": CADUTE}]}})
                self.pending.clear()
                self.note.clear()
                self.note_date.clear()     # the notes of the lost answers never arrived
                self.scritture.clear()

    @staticmethod
    def aggiungi_conferma(message):
        tools = (message.get("result") or {}).get("tools")
        if not isinstance(tools, list):
            return
        for tool in tools:
            if tool.get("name") in GUARDATI:
                schema = tool.setdefault("inputSchema", {"type": "object"})
                schema.setdefault("properties", {})[CONFERMA] = CONFERMA_SCHEMA
        if not any(tool.get("name") == GUARDA for tool in tools):
            tools.append(GUARDA_TOOL)

    @staticmethod
    def aggiungi_regole(message):
        risultato = message.get("result")
        if isinstance(risultato, dict):
            risultato["instructions"] = "\n\n".join(filter(None, (REGOLE, risultato.get("instructions"))))

    @staticmethod
    def segnala(message, testo=DIETRO, chiave="nota"):
        """Add a line to an answer (by default, that the gesture went to the background), in both forms a client may read."""
        risultato = message.get("result")
        if not isinstance(risultato, dict):
            return
        risultato.setdefault("content", []).append({"type": "text", "text": testo})
        if isinstance(risultato.get("structuredContent"), dict):
            risultato["structuredContent"][chiave] = testo

    def prendi_nota(self, app):
        """The note of an app, unless this session was given it a short while ago."""
        f = nota_di(app)
        if not f or time.monotonic() - self.note_date.get(f, -RIPETI_NOTA) < RIPETI_NOTA:
            return None
        nota = f"Note per usare questa app ({f.stem}), valgono da qui in avanti:\n" + f.read_text().strip()
        self.note_date[f] = time.monotonic()
        return nota

    def nota_per(self, nome, args):
        """The note to send with the answer to this call: the first app it names that has one still to give."""
        for a in [args, *(argomenti(p)[1] for p in args.get("steps") or [] if isinstance(p, dict))]:
            if not isinstance(a, dict):
                continue
            app, pid = a.get("bundle_id") or a.get("app") or (a.get("name") if nome == "launch_app" else None), a.get("pid")
            if not app and isinstance(pid, int):
                if pid not in self.pacchetti:
                    self.pacchetti[pid] = pacchetto(percorso_app(pid))
                app = self.pacchetti[pid]
            nota = self.prendi_nota(app)
            if nota:
                return nota
        return None

    @staticmethod
    def da_rileggere(nome, args):
        """The text a batch ends by typing when nothing in the batch reads it back, else None. A key or a click after
        the text may empty the field: there the outcome is something else, and the caller has to look at it."""
        passi = args.get("steps")
        if nome != "run_steps" or args.get("observe") is not None or not isinstance(passi, list) or not passi \
                or not isinstance(passi[-1], dict) or passi[-1].get("expect"):
            return None
        tool, a = argomenti(passi[-1])
        testo = a.get("text") if tool == "type_text" and isinstance(a, dict) else None
        return testo if isinstance(testo, str) and testo.strip() else None

    @staticmethod
    def finestra_scritta(message):
        """{pid, window_id} the last step of a successful batch acted on, or None."""
        risultato = message.get("result") or {}
        dati = risultato.get("structuredContent")
        if not isinstance(dati, dict):
            dati = json.loads(risultato["content"][0]["text"])
        w = dati["steps"][-1]["target"]["window"] if dati.get("ok") is True else {}
        return {"pid": w["pid"], "window_id": w["window_id"]} if w.get("pid") and w.get("window_id") else None

    def rispondi_riletto(self, message, finestra, testo):
        """In its own thread, like the eyes: other answers do not wait for this one."""
        self.segnala(message, RILETTO[rileggi(finestra, testo)], "rilettura")
        with self.lock:
            self.locali.discard(message.get("id"))
            self.send(message)

    def e_davanti(self, args, predefiniti, fronte):
        pid, wid = args.get("pid", predefiniti.get("pid")), args.get("window_id", predefiniti.get("window_id"))
        m = TOKEN.match(str(args.get("element_token") or ""))
        if m and m.group(1) in self.snapshot:
            pid, wid = self.snapshot[m.group(1)]
        if wid is not None:
            return wid == fronte.get("window_id")
        if pid is not None:
            return pid == fronte.get("pid")
        app = args.get("app") or predefiniti.get("app")
        return not app or str(app).lower() == str(fronte.get("app_name") or "").lower()

    def in_background(self, nome, args):
        """Turn "foreground" into "background" for a window that is not in front. True when something changed."""
        if '"foreground"' not in json.dumps(args):
            return False
        fronte = finestra_davanti()
        if not fronte:
            return False
        if nome != "run_steps":
            if args.get("delivery_mode") != "foreground" or args.get("scope") == "desktop" \
                    or self.e_davanti(args, {}, fronte):
                return False
            args["delivery_mode"] = "background"
            return True
        generale = args.get("delivery_mode")
        predefiniti = {k: args[k] for k in ("pid", "window_id", "app") if args.get(k) is not None}
        cambiato = False
        for passo in args.get("steps") or []:
            if not isinstance(passo, dict):
                continue
            tool, a = argomenti(passo)
            if tool in MOSTRA:
                break                  # from here on the window was brought forward on purpose
            if tool not in AZIONI or not isinstance(a, dict) or a.get("scope") == "desktop":
                continue
            if a.get("delivery_mode", generale) == "foreground" and not self.e_davanti(a, predefiniti, fronte):
                a["delivery_mode"] = "background"
                cambiato = True
        return cambiato

    def guarda(self, ident, args):
        """Answered in its own thread: the eyes take a few tenths of a second and never block the hands."""
        try:
            scena = occhi.scena(occhi.CON_CALMA)
            risultato = {"content": vedi(scena, bool(args.get("immagine")))}
            with self.lock:
                nota = self.prendi_nota(scena.get("bundle"))
            if nota:
                risultato["content"].append({"type": "text", "text": nota})
        except Exception as ex:
            risultato = {"isError": True, "content": [{"type": "text", "text": f"Occhi non disponibili ({type(ex).__name__})."}]}
        with self.lock:
            self.locali.discard(ident)
            self.send({"jsonrpc": "2.0", "id": ident, "result": risultato})

    def impara(self, valore):
        """Remember element names from every window read (get_window_state, a run_steps observe)."""
        if isinstance(valore, str):
            if valore.lstrip().startswith("{"):
                try:
                    self.impara(json.loads(valore))
                except ValueError:
                    pass
            return
        if isinstance(valore, list):
            for v in valore:
                self.impara(v)
            return
        if not isinstance(valore, dict):
            return
        sid, pid, wid = valore.get("snapshot_id"), valore.get("pid"), valore.get("window_id")
        albero, elementi = valore.get("tree_markdown"), valore.get("elements")
        if sid and pid is not None and (albero or elementi):
            chiave = (pid, wid)
            righe = {} if not valore.get("since_status") and "since" not in valore else dict(self.finestre.get(chiave, {}))
            for m in RIGA.finditer(albero or ""):
                righe[int(m.group(1))] = (m.group(2), (m.group(3) or m.group(4) or "").replace('\\"', '"'))
            for e in elementi if isinstance(elementi, list) else []:
                if isinstance(e, dict) and isinstance(e.get("element_index"), int):
                    righe[e["element_index"]] = (e.get("role") or "", e.get("label") or e.get("value") or "")
            self.finestre[chiave] = righe
            self.snapshot[sid] = chiave
            while len(self.snapshot) > 200:
                self.snapshot.pop(next(iter(self.snapshot)))
        for k, v in valore.items():
            if k not in ("tree_markdown", "elements"):
                self.impara(v)

    def app(self, args, predefiniti):
        nome = args.get("app") or predefiniti.get("app")
        if nome:
            return quale_app(nome)
        pid = args.get("pid", predefiniti.get("pid"))
        m = TOKEN.match(str(args.get("element_token") or ""))
        if pid is None and m and m.group(1) in self.snapshot:
            pid = self.snapshot[m.group(1)][0]
        if pid is None:
            return ""
        if pid not in self.app_di_pid:
            self.app_di_pid[pid] = quale_app(percorso_app(pid))
        return self.app_di_pid[pid]

    def etichetta(self, args):
        m = TOKEN.match(str(args.get("element_token") or ""))
        if m and m.group(1) in self.snapshot:
            return self.finestre.get(self.snapshot[m.group(1)], {}).get(int(m.group(2)), ("", ""))
        return (args.get("role") or "", args.get("name") or "")

    def passo_fermo(self, tool, args, predefiniti):
        """What makes this step irreversible, or None."""
        if tool in ("click", "double_click") and (args.get("element_token") or args.get("name")):
            ruolo, nome = self.etichetta(args)
            cestino = nome.strip().lower() in ("cestino", "trash") and "button" in ruolo.lower()
            if not CAMPI.search(ruolo) and (irreversibile(nome) or cestino):
                return f"{tool} su «{nome}»"
        elif tool == "invoke_menu":
            voce = (args.get("path") or [""])[-1] if isinstance(args.get("path"), list) else ""
            if irreversibile(str(voce)):
                return f"menu «{' > '.join(map(str, args.get('path')))}»"
        elif tool in ("press_key", "hotkey", "type_text"):
            app = self.app(args, predefiniti)
            tasti = [str(t).lower() for t in (args.get("keys") or [])] + [str(args.get("key") or "").lower()]
            tasti += [str(t).lower() for t in (args.get("modifiers") or [])]
            invio = any(t in ("return", "enter") for t in tasti)
            cmd = any(t in ("cmd", "command") for t in tasti)
            if app == "messaggi" and (invio and not any(t in ("shift", "option", "alt") for t in tasti)
                                      or tool == "type_text" and re.search(r"[\r\n]", str(args.get("text") or ""))):
                return "invio di un messaggio in Messaggi"
            if app == "spark" and invio and cmd:
                return "invio di una mail in Spark (Cmd+Invio)"
            if app == "finder" and cmd and any(t in ("delete", "backspace") for t in tasti):
                return "spostamento nel cestino in Finder"
        return None

    def fermo(self, nome, args):
        if nome == "run_steps":
            predefiniti = {k: args.get(k) for k in ("pid", "app") if args.get(k) is not None}
            for i, passo in enumerate(args.get("steps") or [], 1):
                if not isinstance(passo, dict):
                    continue
                if "tool" in passo:
                    tool = passo["tool"]
                    a = passo.get("args") or {k: v for k, v in passo.items()
                                              if k not in ("tool", "wait_for", "expect", "timeout_ms")}
                else:
                    tool = next((k for k in passo if k in AZIONI), None)
                    a = passo.get(tool) if tool else None
                if tool and isinstance(a, dict):
                    cosa = self.passo_fermo(tool, a, predefiniti)
                    if cosa:
                        return f"passo {i}, {cosa}"
            return None
        return self.passo_fermo(nome, args, {})

    def start(self, replay):
        ensure_daemon()
        child = subprocess.Popen(proxy_command(), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, text=True, bufsize=1)
        with self.lock:
            self.child = child
        threading.Thread(target=self.read, args=(child,), daemon=True).start()
        if replay and self.initialize:
            self.replays += 1
            self.write(child, {**self.initialize, "id": f"voce-replay-{self.replays}"})
            if self.initialized:
                self.write(child, self.initialized)
        return child

    @staticmethod
    def write(child, message):
        child.stdin.write(json.dumps(message, ensure_ascii=False) + "\n")
        child.stdin.flush()

    def ricarica_se_cambiato(self, message):
        """Codice cambiato su disco: il ponte si riavvia da solo, senza /mcp. Il client non se ne accorge: la stretta di mano
        e la richiesta in arrivo passano al nuovo processo con l'ambiente. Solo a ponte fermo (nessuna risposta dovuta)."""
        try:
            cambiato = SORGENTE.stat().st_mtime != MTIME_AVVIO
        except OSError:
            return
        with self.lock:
            fermo = not self.pending and not self.locali
            child = self.child
        if not cambiato or not fermo or message.get("method") not in ("tools/call", "tools/list"):
            return
        try:
            compile(SORGENTE.read_text(), str(SORGENTE), "exec")   # un file rotto non sostituisce quello che funziona
        except (SyntaxError, OSError, ValueError):
            return
        if child and child.poll() is None:
            child.terminate()
        os.environ["MANI_RIAVVIO"] = json.dumps([self.initialize, self.initialized, message])
        os.execv(sys.executable, [sys.executable, *sys.argv])

    def handle(self, message):
        self.ricarica_se_cambiato(message)
        method, ident = message.get("method"), message.get("id")
        if method == "initialize":
            self.initialize = message
        elif method == "notifications/initialized":
            self.initialized = message
        params = message.get("params") or {}
        if method == "tools/call" and params.get("name") == GUARDA:  # read only: the emergency stop does not apply
            args = params.get("arguments")
            with self.lock:
                self.locali.add(ident)
            threading.Thread(target=self.guarda, args=(ident, args if isinstance(args, dict) else {}),
                             daemon=True).start()
            return
        if method == "tools/call" and OFF.exists():
            with self.lock:
                self.send({"jsonrpc": "2.0", "id": ident, "result": {
                    "isError": True, "content": [{"type": "text", "text": SPENTE}]}})
            return
        if method == "tools/call" and not LETTURE.search(str(params.get("name"))) and ha_parlato():
            with self.lock:
                self.send({"jsonrpc": "2.0", "id": ident, "result": {
                    "isError": True, "content": [{"type": "text", "text": PARLATO}]}})
            return
        if method == "tools/call":
            params = message.get("params") or {}
            args = params.get("arguments")
            if isinstance(args, dict):
                confermato = args.pop(CONFERMA, False) is True
                with self.lock:
                    cosa = None if confermato else self.fermo(params.get("name"), args)
                    if cosa:
                        self.send({"jsonrpc": "2.0", "id": ident, "result": {
                            "isError": True, "content": [{"type": "text", "text": FERMO.format(cosa=cosa)}]}})
                        return
                    # The gesture lands where the user is not: never wait for them, never take the focus.
                    if self.in_background(params.get("name"), args):
                        self.dietro.add(ident)
                    try:
                        nota, scritto = self.nota_per(params.get("name"), args), self.da_rileggere(params.get("name"), args)
                    except Exception:
                        nota = scritto = None   # a note or a second look never stops a gesture
                    if nota:
                        self.note[ident] = nota
                    if scritto:
                        self.scritture[ident] = scritto
        if ident is not None and method:
            with self.lock:
                self.metodi[ident] = method
        for attempt in (0, 1):
            with self.lock:
                child = self.child
            if child is None or child.poll() is not None:
                child = self.start(replay=method != "initialize")
            if ident is not None and method:
                with self.lock:
                    self.pending.add(ident)
            try:
                self.write(child, message)
                return
            except (BrokenPipeError, OSError):
                with self.lock:
                    self.pending.discard(ident)
                    if self.child is child:
                        self.child = None
        if ident is not None and method:
            with self.lock:
                self.send({"jsonrpc": "2.0", "id": ident, "error": {"code": -32000, "message": CADUTE}})


def main():
    bridge = Bridge(sys.stdout)
    riavvio = os.environ.pop("MANI_RIAVVIO", None)
    if riavvio:
        bridge.initialize, bridge.initialized, in_arrivo = json.loads(riavvio)
        if isinstance(in_arrivo, dict):
            bridge.handle(in_arrivo)
    for line in sys.stdin:
        try:
            message = json.loads(line)
        except ValueError:
            continue
        if isinstance(message, dict):
            bridge.handle(message)
    with bridge.lock:
        child = bridge.child
    if child and child.poll() is None:
        child.terminate()


if __name__ == "__main__":
    main()
