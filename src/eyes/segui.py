"""«Follow me»: what the user does on the Mac, one step at a time, for a Claude that watches while they work.

A step is something the user did (a click, a scroll, some typing) after which the screen settled on something new.
Input is only counted, never read: which key was pressed is not known here. Pictures stay in memory until Claude takes
them. Everything stops by itself when Claude no longer asks. Only the standard library.
"""
import collections
import ctypes
import subprocess
import tempfile
import threading
import time
from pathlib import Path

import occhi

LATO = 1200          # pixels: enough to read the screen, light enough to send at every step
CALMA = 0.8          # seconds without clicks or scrolling before looking
CALMA_TASTI = 2.0    # typing has longer pauses in the middle
FERMO = 0.4          # the screen has settled when two looks this far apart are the same...
PAZIENZA = 3.0       # ...or after this long, if something keeps moving
DISTANZA = 2.0       # seconds between two steps
NUOVO = 0.0015       # share of the screen that must have changed
SCADE = 180          # seconds without anyone asking for the steps
FOTO = 3             # pictures kept: the latest steps; the earlier ones keep their line of text
HARDWARE = 1         # kCGEventSourceStateHIDSystemState: the user's own hands, not what Mani do in the background
EVENTI = {"clic": (1, 3), "tasti": (10,), "scorri": (22,)}


def _quartz():
    q = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
    q.CGEventSourceCounterForEventType.restype = ctypes.c_uint32
    q.CGEventSourceCounterForEventType.argtypes = [ctypes.c_int32, ctypes.c_uint32]
    q.CGEventSourceSecondsSinceLastEventType.restype = ctypes.c_double
    q.CGEventSourceSecondsSinceLastEventType.argtypes = [ctypes.c_int32, ctypes.c_uint32]
    return q


class Mac:
    """The senses: how much the user has clicked, typed and scrolled, how long ago, and what the screen looks like."""

    def __init__(self):
        self.q = _quartz()

    def gesti(self):
        return {nome: sum(self.q.CGEventSourceCounterForEventType(HARDWARE, t) for t in tipi)
                for nome, tipi in EVENTI.items()}

    def quiete(self, nome):
        return min(self.q.CGEventSourceSecondsSinceLastEventType(HARDWARE, t) for t in EVENTI[nome])

    def schermo(self):
        """(picture, thumbnail): the thumbnail is raw pixels, to tell whether something changed."""
        with tempfile.TemporaryDirectory(prefix="voce-segui-") as cartella:
            foto, piccola = Path(cartella) / "s.jpg", Path(cartella) / "s.bmp"
            if not occhi.fotografa_schermo(foto, LATO):
                return None, b""
            subprocess.run(["/usr/bin/sips", "-Z", "160", "-s", "format", "bmp", str(foto), "--out", str(piccola)],
                           capture_output=True, timeout=4)
            grezza = piccola.read_bytes()
            return foto.read_bytes(), grezza[int.from_bytes(grezza[10:14], "little"):]

    def scena(self):
        return occhi.descrivi(occhi.scena(occhi.CON_CALMA))


def diverso(a: bytes, b: bytes) -> float:
    """Share of the pixels that changed visibly between two thumbnails."""
    if len(a) != len(b) or not a:
        return 1.0
    return sum(abs(x - y) > 24 for x, y in zip(a, b)) / len(a)


class Seguito:
    def __init__(self, mac=None, orologio=time.monotonic):
        self.mac, self.orologio = mac, orologio
        self.passi = collections.deque(maxlen=12)
        self.blocco = threading.Lock()
        self.acceso = False
        self.chiesto = 0.0

    def avvia(self):
        """Called at every request for steps: starts the watch the first time, keeps it alive afterwards."""
        self.chiesto = self.orologio()
        if self.acceso:
            return
        self.mac = self.mac or Mac()
        self.acceso = True
        self.passi.clear()
        self.visti, self.ultimo = self.mac.gesti(), self.orologio()
        self.piccola = self.vista = b""
        self.guardato = 0.0
        self.mosso = None
        self.turno = turno = object()                # a watch stopped a moment ago does not start again with this one
        threading.Thread(target=self._veglia, args=(turno,), daemon=True).start()

    def ferma(self):
        self.acceso = False
        self.passi.clear()

    def _veglia(self, turno):
        while self.acceso and self.turno is turno and self.orologio() - self.chiesto < SCADE:
            try:
                self.giro()
            except (OSError, ValueError, subprocess.SubprocessError):
                pass
            time.sleep(0.1)
        if self.turno is turno:
            self.acceso = False

    def giro(self):
        """One look around. Adds a step when the user has done something and the screen has settled on something new."""
        ora, gesti = self.orologio(), self.mac.gesti()
        if gesti == self.visti or ora - self.ultimo < DISTANZA:
            return
        fatti = {k: gesti[k] - self.visti[k] for k in gesti if gesti[k] != self.visti[k]}
        if any(self.mac.quiete(k) < (CALMA_TASTI if k == "tasti" else CALMA) for k in fatti):
            self.mosso = None
            return
        self.mosso = self.mosso or ora
        if ora - self.guardato < FERMO:
            return
        foto, piccola = self.mac.schermo()
        prima, self.vista, self.guardato = self.vista, piccola, ora
        if diverso(prima, piccola) > NUOVO and ora - self.mosso < PAZIENZA:
            return                                   # still loading, or an animation: look again in a moment
        self.visti, self.mosso, self.vista = gesti, None, b""
        if self.piccola and diverso(self.piccola, piccola) <= NUOVO:
            return                                   # done, but nothing to see
        self.piccola, self.ultimo = piccola, ora
        passo = {"ora": ora, "gesti": fatti, "scena": self.mac.scena(), "foto": foto}
        with self.blocco:
            self.passi.append(passo)
            for vecchio in list(self.passi)[:-FOTO]:
                vecchio["foto"] = None

    def pronto(self) -> bool:
        return bool(self.passi)

    def prendi(self):
        """(text, pictures) of the steps since the last time, oldest first."""
        with self.blocco:
            passi = list(self.passi)
            self.passi.clear()
        nomi = {"clic": "ha cliccato", "tasti": "ha scritto", "scorri": "ha fatto scorrere"}
        righe = [f"{i}) {round(self.orologio() - p['ora'])} s fa {' e '.join(nomi[g] for g in p['gesti'])}: "
                 f"{p['scena'] or 'scena non letta'}" for i, p in enumerate(passi, 1)]
        return "\n".join(righe), [p["foto"] for p in passi if p["foto"]]
