"""Occhi: che cosa c'è sullo schermo nel momento in cui l'utente parla. Solo lettura, solo su questo Mac.

Una frase arrivava a Claude come testo nudo: per sapere dove si trova l'utente doveva spendere un giro di
strumenti prima di agire, oppure agiva alla cieca. La scena si raccoglie in due o tre decimi di secondo e
viaggia con la frase: app davanti, finestra, elemento a fuoco, testo selezionato, scheda di Safari, finestre
visibili. Serve anche a verificare un'azione appena fatta, con un solo sguardo.

La scena va solo alla sessione di Claude dell'utente. Non entra nei registri su disco.
"""
import json
import subprocess
import threading
import time
from pathlib import Path
from urllib.parse import urlsplit

CUA = "/Applications/CuaDriver.app/Contents/MacOS/cua-driver"
SOCK = Path.home() / ".cua-driver/mani.sock"
SEP = "\x1f"

# Un solo script: ogni lettura ha il suo try, un'app che non risponde non toglie il resto.
SCRIPT = '''
on dato(v)
    try
        if v is missing value then return ""
        return v as text
    on error
        return ""
    end try
end dato
set {nome, pacchetto, titolo, ruolo, etichetta, scelto, indirizzo} to {"", "", "", "", "", "", ""}
tell application "System Events"
    set p to first application process whose frontmost is true
    set nome to my dato(name of p)
    set pacchetto to my dato(bundle identifier of p)
    try
        set titolo to my dato(name of front window of p)
    end try
    try
        set f to value of attribute "AXFocusedUIElement" of p
        try
            set ruolo to my dato(role description of f)
        end try
        try
            set etichetta to my dato(description of f)
        end try
        if etichetta is "" then
            try
                set etichetta to my dato(title of f)
            end try
        end if
        if etichetta is "" then
            try
                set etichetta to my dato(value of attribute "AXPlaceholderValue" of f)
            end try
        end if
        try
            set scelto to my dato(value of attribute "AXSelectedText" of f)
        end try
    end try
end tell
if pacchetto is "com.apple.Safari" then
    try
        tell application "Safari" to set indirizzo to my dato(URL of current tab of front window)
    end try
end if
set AppleScript's text item delimiters to (character id 31)
return {nome, pacchetto, titolo, ruolo, etichetta, scelto, indirizzo} as text
'''


def _corto(testo, limite):
    testo = " ".join(str(testo).split())
    return testo if len(testo) <= limite else testo[:limite - 1] + "…"


def _indirizzo(url):
    """Sito e percorso bastano per capire dove si è. Parametri e frammenti possono contenere chiavi."""
    parti = urlsplit(url)
    if parti.scheme not in ("http", "https") or not parti.hostname:
        return ""
    if parti.hostname == "127.0.0.1":
        return ""  # la pagina del microfono non è una destinazione
    return _corto(parti.hostname + parti.path.rstrip("/"), 90)


def _davanti():
    r = subprocess.run(["/usr/bin/osascript", "-e", SCRIPT], capture_output=True, text=True, timeout=1.5)
    campi = r.stdout.rstrip("\n").split(SEP)
    if r.returncode or len(campi) != 7:
        return {}
    nome, pacchetto, titolo, ruolo, etichetta, scelto, url = campi
    return {"app": nome, "bundle": pacchetto, "finestra": _corto(titolo, 110), "ruolo": _corto(ruolo, 40),
            "etichetta": _corto(etichetta, 60), "selezione": _corto(scelto, 300), "selezione_lunga": len(scelto),
            "scheda": _indirizzo(url)}


def _finestre():
    """App con una finestra visibile in questo spazio, dalla più avanti. Il driver delle mani le conosce già."""
    r = subprocess.run([CUA, "call", "--socket", str(SOCK), "list_windows",
                        json.dumps({"on_screen_only": True, "session": "occhi"})],
                       capture_output=True, text=True, timeout=1.5)
    finestre = [w for w in json.loads(r.stdout).get("windows", [])
                if w.get("layer") == 0 and w.get("is_on_screen") and w.get("on_current_space", True)]
    nomi = []
    for w in sorted(finestre, key=lambda w: -w.get("z_index", 0)):
        if w.get("app_name") and w["app_name"] not in nomi:
            nomi.append(w["app_name"])
    return nomi[:6]


def scena():
    """Raccoglie tutto insieme. Quello che non risponde in tempo manca, il resto arriva."""
    esito = {}

    def prova(chiave, funzione):
        try:
            esito[chiave] = funzione()
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            pass
    inizio = time.monotonic()
    fili = [threading.Thread(target=prova, args=a, daemon=True) for a in (("davanti", _davanti), ("finestre", _finestre))]
    for f in fili:
        f.start()
    for f in fili:
        f.join(max(0.05, 1.6 - (time.monotonic() - inizio)))
    s = dict(esito.get("davanti") or {})
    if esito.get("finestre"):
        s["visibili"] = esito["finestre"]
    return s


def descrivi(s):
    """Una riga, in parole. Vuota se non si è visto niente."""
    if not s or not (s.get("app") or s.get("visibili")):
        return ""
    pezzi = []
    if s.get("app"):
        pezzi.append("davanti " + s["app"] + (f", finestra «{s['finestra']}»" if s.get("finestra") else ""))
    if s.get("scheda"):
        pezzi.append("scheda " + s["scheda"])
    if s.get("ruolo") or s.get("etichetta"):
        pezzi.append("a fuoco " + (s.get("ruolo") or "elemento") + (f" «{s['etichetta']}»" if s.get("etichetta") else ""))
    if s.get("selezione"):
        lunga = s.get("selezione_lunga", 0)
        pezzi.append(f"selezionato «{s['selezione']}»" + (f" ({lunga} caratteri in tutto)" if lunga > 300 else ""))
    altre = [n for n in s.get("visibili", []) if n != s.get("app")]
    if altre:
        pezzi.append("altre finestre visibili " + ", ".join(altre))
    return "; ".join(pezzi)


def fotografa(percorso, lato=1000):
    """Immagine della finestra davanti, presa dal driver delle mani. True se il file c'è."""
    r = subprocess.run([CUA, "call", "--socket", str(SOCK), "list_windows",
                        json.dumps({"on_screen_only": True, "session": "occhi"})],
                       capture_output=True, text=True, timeout=1.5)
    finestre = [w for w in json.loads(r.stdout).get("windows", []) if w.get("layer") == 0 and w.get("is_on_screen")]
    if not finestre:
        return False
    w = max(finestre, key=lambda w: w.get("z_index", 0))
    subprocess.run([CUA, "call", "--socket", str(SOCK), "--screenshot-out-file", str(percorso), "get_window_state",
                    json.dumps({"pid": w["pid"], "window_id": w["window_id"], "session": "occhi",
                                "include_screenshot": True, "include_accessibility_tree": False,
                                "screenshot_format": "jpeg", "max_dimension": lato})],
                   capture_output=True, text=True, timeout=4)
    return Path(percorso).is_file() and Path(percorso).stat().st_size > 0


if __name__ == "__main__":
    t = time.time()
    visto = scena()
    print(f"{time.time() - t:.2f}s", descrivi(visto) or "(niente)")
