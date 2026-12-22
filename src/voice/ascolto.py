"""Waiting for the user without keeping the Claude session busy, and knowing the truth about who is waiting.

voce_ascolta waits for someone to speak. As a plain call it kept the session working for minutes: from the terminal
nobody could tell a Claude at work from a Claude waiting for a word. With the tasks extension of MCP (protocol
2026-07-28, Claude Code 2.1.304 and later) the call waits a little in the foreground, so a quick exchange stays quick,
then goes on as a task: the session is idle, and someone speaking wakes it up. Other clients get the plain call.

What wakes it is a bell, never the words. Claude Code tells the model that a task notification is not the user and is
not consent, and that rule must hold: the phrase stays in the queue until an ordinary voce_ascolta reads it.

Two waits must never compete for one phrase: the second would take it, or a wait nobody reads any more would. One wait
at a time has the right to the next phrase (Turno), and a parked one keeps it only while its client asks for it.
Only the standard library: the glue with the protocol library is in voce_mcp.py.
"""
import asyncio
import contextvars
import datetime
import json
import time
import uuid
from pathlib import Path

ESTENSIONE = "io.modelcontextprotocol/tasks"
CAPACITA = "io.modelcontextprotocol/clientCapabilities"
GRAZIA = 20.0        # seconds in the foreground: three phrases out of four arrive within them (871 real waits)
MUTO = 5.0           # the client asks four times a second: after this long nobody is waiting for the answer
GIRO_MS = 250
attuale = contextvars.ContextVar("compito", default=None)   # the task the running tool call can become, or None


def ora() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def sa_aspettare(meta) -> bool:
    """Has the client said, in this very request, that its call may become a task?"""
    capacita = (meta or {}).get(CAPACITA)
    return isinstance(capacita, dict) and ESTENSIONE in (capacita.get("extensions") or {})


class Compito:
    def __init__(self):
        self.id = uuid.uuid4().hex
        self.nato = ora()
        self.inizio = self.chiesto = time.monotonic()
        self.grazia = GRAZIA         # the tool may shorten it (nothing to wait for here) or stretch it (follow me)
        self.parcheggiato = False
        self.messaggio = "In ascolto: parla quando vuoi"
        self.lavoro = None

    def vivo(self) -> bool:
        return not self.parcheggiato or time.monotonic() - self.chiesto < MUTO


class Compiti:
    """Tool calls that go on as tasks. `consegna` turns a tool result into plain JSON."""

    def __init__(self, strumenti, consegna=lambda r: r):
        self.strumenti = set(strumenti)
        self.consegna = consegna
        self.aperti = {}

    def _stato(self, compito, **altro) -> dict:
        return {"taskId": compito.id, "createdAt": compito.nato, "lastUpdatedAt": ora(), "ttlMs": None,
                "pollIntervalMs": GIRO_MS, "statusMessage": compito.messaggio, **altro}

    async def chiama(self, nome, meta, esegui):
        if nome not in self.strumenti or not sa_aspettare(meta):
            return await esegui()
        compito = Compito()
        segno = attuale.set(compito)
        try:
            compito.lavoro = asyncio.ensure_future(esegui())
        finally:
            attuale.reset(segno)
        try:
            while not compito.lavoro.done() and time.monotonic() - compito.inizio < compito.grazia:
                await asyncio.wait({compito.lavoro}, timeout=0.1)
        except asyncio.CancelledError:
            compito.lavoro.cancel()          # Escape in the terminal: a wait left behind would steal the next phrase
            raise
        if compito.lavoro.done():
            return compito.lavoro.result()
        compito.chiesto, compito.parcheggiato = time.monotonic(), True
        self.aperti = {i: c for i, c in self.aperti.items() if c.vivo() or not c.lavoro.done()}
        self.aperti[compito.id] = compito
        return {"resultType": "task", **self._stato(compito, status="working")}

    def chiesto(self, ident) -> dict:
        """tasks/get: how is it going?"""
        compito = self.aperti.get(ident)
        if compito is None or compito.lavoro.cancelled():
            return {"resultType": "complete", "taskId": ident, "status": "cancelled", "createdAt": ora(),
                    "lastUpdatedAt": ora(), "ttlMs": None, "pollIntervalMs": GIRO_MS}
        compito.chiesto = time.monotonic()
        if not compito.lavoro.done():
            return {"resultType": "complete", **self._stato(compito, status="working")}
        try:
            esito = self.consegna(compito.lavoro.result())
        except Exception as ex:
            esito = {"content": [{"type": "text", "text": f"Ascolto interrotto: {type(ex).__name__}"}], "isError": True}
        return {"resultType": "complete", **self._stato(compito, status="completed", result=esito)}

    def annulla(self, ident) -> dict:
        compito = self.aperti.pop(ident, None)
        if compito:
            compito.lavoro.cancel()
        return {"resultType": "complete"}


class Turno:
    """The right to the next phrase. The latest wait has it, except when an earlier one is parked and still read."""
    adesso = None

    def __init__(self, compito=None):
        self.compito = compito
        self.superato = False
        self.riposo = False          # the session has been seen idle since this wait began

    @classmethod
    def in_attesa(cls) -> bool:
        """An earlier call is waiting in the background and will wake the session: another one is not needed."""
        t = cls.adesso
        return t is not None and t.compito is not None and t.compito.parcheggiato and t.compito.vivo()

    def __enter__(self):
        if Turno.adesso:
            Turno.adesso.superato = True
        Turno.adesso = self
        return self

    def __exit__(self, *_):
        if Turno.adesso is self:
            Turno.adesso = None

    def tocca_a_me(self) -> bool:
        return Turno.adesso is self and (self.compito is None or self.compito.vivo())


# --- Which session, and what is it doing ---
SESSIONI = Path.home() / ".claude/sessions"     # Claude Code keeps one small file per open session, with its name


def sessione(pid) -> dict:
    """Name and state of a Claude session. The name stays on this Mac: it goes to the Voce menu and nowhere else."""
    try:
        d = json.loads((SESSIONI / f"{int(pid)}.json").read_text(encoding="utf-8"))
    except (OSError, ValueError, TypeError):
        return {"nome": "", "ferma": False, "da": None}
    quando = d.get("statusUpdatedAt")
    return {"nome": str(d.get("name") or Path(str(d.get("cwd") or "")).name)[:60], "ferma": d.get("status") == "idle",
            "da": max(0.0, time.time() - quando / 1000) if isinstance(quando, (int, float)) else None}


def stato(ferma: bool, da_quanto: float) -> str:
    """«ascolta»: a word is enough. «lavora»: at work, on the last phrase or on something else that woke the session.
    «muta»: the session is still and nobody is listening. `ferma`: Claude Code says the session is idle."""
    turno = Turno.adesso                           # read once: the wait may end while the page is asking
    if turno and (turno.compito is None or turno.compito.vivo()):
        turno.riposo = turno.riposo or ferma       # just parked, the session is still writing its last line
        return "ascolta" if ferma or not turno.riposo else "lavora"
    return "muta" if ferma and da_quanto > 4 else "lavora"


def racconta(io: dict, frase: str, da_frase: float) -> dict:
    """For the capsule and the menu: the state, for how long, and on which phrase. A turn that began well after the
    last phrase came from the keyboard: then nothing is said about it."""
    adesso = stato(io["ferma"], da_frase)
    sua = adesso == "lavora" and (io["da"] is None or da_frase <= io["da"] + 2)
    return {"stato": adesso, "frase": frase[:90] if sua else "", "da": round(da_frase if sua else io["da"] or 0)}


class Presenze:
    """The sessions that can take the voice at once: each has a wait parked. One empty file each, touched while it waits;
    the menu of Voce shows them, and writing a pid in `scelta` moves the voice there."""

    def __init__(self, cartella: Path, pid):
        self.cartella, self.pid = cartella, pid
        self.scelta = cartella / "scelta"
        self.toccato = 0.0

    def qui(self):
        """Called by a parked wait: this session can still be reached."""
        if self.pid and time.monotonic() - self.toccato > 2:
            self.toccato = time.monotonic()
            try:
                self.cartella.mkdir(parents=True, exist_ok=True)
                (self.cartella / str(self.pid)).touch()
            except OSError:
                pass

    def via(self):
        self.toccato = 0.0
        if self.pid:
            (self.cartella / str(self.pid)).unlink(missing_ok=True)

    def elenco(self) -> list:
        """Pids of the other sessions with a parked wait, still alive."""
        vive = []
        for f in self.cartella.glob("[0-9]*"):
            try:
                if time.time() - f.stat().st_mtime < 8:
                    vive.append(int(f.name))
                else:
                    f.unlink(missing_ok=True)
            except (OSError, ValueError):
                pass
        return sorted(p for p in vive if p != self.pid)

    def passa(self, pid: int) -> bool:
        if pid not in self.elenco():
            return False
        self.scelta.write_text(str(pid))
        return True

    def chiamata(self) -> bool:
        """The user chose this session in the menu. Said once."""
        try:
            if self.scelta.read_text().strip() != str(self.pid):
                return False
            self.scelta.unlink()
            return True
        except OSError:
            return False
