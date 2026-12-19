#!/usr/bin/env python3
"""Mani MCP bridge between Claude Code and the Cua Driver proxy. Standard library only.

Two jobs:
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

Launched by `cua-mani mcp`. Messages are one JSON object per line, passed through untouched.
"""
import json
import os
import re
import subprocess
import sys
import threading
from pathlib import Path

HERE = Path(__file__).resolve().parent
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
# A label that starts with one of these verbs names a step that cannot be undone; so does a move to the trash.
IRREVERSIBILE = re.compile(
    r"^(invia|inviare|conferma|confermo|paga|pagare|acquista|compra|firma|firmare|pubblica|elimina|cancella|cestina|"
    r"svuota|trasmetti|inoltra|prenota|ritira|rinuncia|disdici|send|submit|confirm|pay|purchase|buy|place order|sign|"
    r"publish|post|delete|remove|empty|book|withdraw|transfer)\b|\b(sposta|metti|move)\b.*\b(cestino|trash)\b", re.I)
INNOCUO = re.compile(r"filtr|filter|ricerca|search|cerca\b|selezione|sign (in|up|out)|log ?in|accedi", re.I)
CAMPI = re.compile(r"text ?field|text ?area|combo ?box|search ?field", re.I)
RIGA = re.compile(r'\[(\d+)\]\s+(AX\w+)(?:\s+"((?:[^"\\]|\\.)*)")?(?:\s+=\s+"((?:[^"\\]|\\.)*)")?')
TOKEN = re.compile(r"^(s[0-9a-f]{8}):(\d+)$")


def irreversibile(etichetta):
    etichetta = " ".join((etichetta or "").split())
    return bool(etichetta) and bool(IRREVERSIBILE.search(etichetta)) and not INNOCUO.search(etichetta)


def percorso_app(pid):
    """Executable path of a pid, lower case ('' when unknown): tells Spark, Messages and Finder apart."""
    try:
        return subprocess.run(["/bin/ps", "-o", "comm=", "-p", str(int(pid))], capture_output=True, text=True,
                              timeout=2).stdout.strip().lower()
    except (OSError, ValueError, subprocess.SubprocessError):
        return ""


def quale_app(nome_o_percorso):
    t = (nome_o_percorso or "").lower()
    if "spark" in t or "readdle" in t:
        return "spark"
    if "messages.app" in t or t in ("messaggi", "messages", "com.apple.mobilesms"):
        return "messaggi"
    if "finder.app" in t or t in ("finder", "com.apple.finder"):
        return "finder"
    return ""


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
        self.replays = 0
        self.metodi = {}               # request id -> method, to recognise the answer to tools/list
        self.finestre = {}             # (pid, window_id) -> {row: (role, label)} from the reads seen
        self.snapshot = {}             # snapshot_id -> (pid, window_id)
        self.app_di_pid = {}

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
                        if metodo == "tools/list":
                            self.aggiungi_conferma(message)
                        elif metodo == "tools/call":
                            self.impara(message.get("result"))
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

    @staticmethod
    def aggiungi_conferma(message):
        for tool in (message.get("result") or {}).get("tools") or []:
            if tool.get("name") in GUARDATI:
                schema = tool.setdefault("inputSchema", {"type": "object"})
                schema.setdefault("properties", {})[CONFERMA] = CONFERMA_SCHEMA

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
            fermo = not self.pending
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
        if method == "tools/call" and OFF.exists():
            with self.lock:
                self.send({"jsonrpc": "2.0", "id": ident, "result": {
                    "isError": True, "content": [{"type": "text", "text": SPENTE}]}})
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
