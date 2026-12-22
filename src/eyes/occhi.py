"""Occhi: che cosa c'è sullo schermo nel momento in cui l'utente parla. Solo lettura, solo su questo Mac.

Una frase arrivava a Claude come testo nudo: per sapere dove si trova l'utente doveva spendere un giro di
strumenti prima di agire, oppure agiva alla cieca. La scena si raccoglie in un decimo di secondo e
viaggia con la frase: app davanti, finestra, elemento a fuoco, testo selezionato, scheda di Safari, finestre
visibili. Serve anche a verificare un'azione appena fatta, con un solo sguardo.

La scena va solo alla sessione di Claude dell'utente. Non entra nei registri su disco.
"""
import difflib
import json
import re
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
from pathlib import Path
from urllib.parse import urlsplit

CUA = "/Applications/CuaDriver.app/Contents/MacOS/cua-driver"
SOCK = Path.home() / ".cua-driver/mani.sock"
DAVANTI = Path(__file__).with_name("davanti.py")
TETTO = 0.5  # la frase aspetta la sua scena 0,6 secondi (voce_mcp.py): meglio una scena incompleta che nessuna
CON_CALMA = 1.5  # chi chiede di guardare aspetta volentieri qualche decimo in più, se il Mac è carico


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


def app_davanti():
    """L'app davanti. Lo dice il sistema, non l'app: pochi millesimi, anche quando lei non risponde."""
    def chiedi(*cosa):
        return subprocess.run(["/usr/bin/lsappinfo", *cosa], capture_output=True, text=True, timeout=0.5).stdout
    r = chiedi("info", "-only", "name,bundleid,pid", chiedi("front").strip())
    nome, bundle, pid = (re.search(e, r, re.M) for e in (r'^"(.*)" ASN:', r'bundleID="([^"]*)"', r"\bpid = (\d+)"))
    return {"app": nome[1] if nome else "", "bundle": bundle[1] if bundle else "", "pid": int(pid[1]) if pid else 0}


def _finestra(pid, limite=0.4):
    """Titolo, elemento a fuoco e selezione di un'app. Se è lenta manca solo ciò che non ha detto in tempo."""
    try:
        righe = subprocess.run([sys.executable, str(DAVANTI), str(pid)], capture_output=True, timeout=limite).stdout
    except subprocess.TimeoutExpired as ex:
        righe = ex.stdout or b""
    letto = {}
    for riga in righe.splitlines():
        try:
            campo, valore, lunghezza = json.loads(riga)
        except ValueError:  # tagliata a metà
            continue
        letto[campo] = valore
        if campo == "selezione":
            letto["selezione_lunga"] = lunghezza
    return letto


def _scheda():
    """Solo Safari: l'indirizzo della pagina lo sa lui, tra i dati della finestra non c'è."""
    r = subprocess.run(["/usr/bin/osascript", "-e",
                        'tell application "Safari" to return URL of current tab of front window'],
                       capture_output=True, text=True, timeout=1)
    return _indirizzo(r.stdout.strip())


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


def scena(tetto=TETTO):
    """Raccoglie tutto insieme. Ciò che non risponde in tempo manca, il resto arriva: l'app davanti c'è sempre."""
    fine = time.monotonic() + tetto
    esito = {}

    def prova(chiave, funzione, *argomenti):
        try:
            esito[chiave] = funzione(*argomenti)
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            pass
    prova("app", app_davanti)
    app = esito.get("app") or {}
    letture = [("visibili", _finestre)]
    if app.get("pid"):
        letture.append(("finestra", _finestra, app["pid"], tetto - 0.1))
    if app.get("bundle") == "com.apple.Safari":
        letture.append(("scheda", _scheda))
    fili = [threading.Thread(target=prova, args=a, daemon=True) for a in letture]
    for f in fili:
        f.start()
    for f in fili:
        f.join(max(0.05, fine - time.monotonic()))
    w = esito.get("finestra") or {}
    s = {**app, "finestra": _corto(w.get("titolo", ""), 110), "ruolo": _corto(w.get("ruolo", ""), 40),
         "etichetta": _corto(w.get("etichetta", ""), 60), "selezione": _corto(w.get("selezione", ""), 300),
         "selezione_lunga": w.get("selezione_lunga"), "scheda": esito.get("scheda"), "visibili": esito.get("visibili")}
    return {campo: valore for campo, valore in s.items() if valore}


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


# --- «Apri X»: prima tra ciò che è già a schermo ---
# «Apri GPT Live 1.2» con il video in pagina è stato cercato sul web invece di premere il link visibile.
# Leggere la finestra davanti costa due decimi di secondo: si fa prima di cercare, e senza modello.
CHIEDE = re.compile(
    r"^(?:(?:ok|okay|allora|ora|adesso|dai|ehi|sì|si|poi|e)[,.\s]+)*"
    r"(?:(?:apri(?:mi)?|clicca(?:mi)?(?:\s+su)?|premi|schiaccia|metti|fai\s+partire|riproduci|seleziona|scegli|mostrami)\s+|"
    r"vai\s+(?:(?:all|sull)['’]\s*|(?:allo|alla|al|a|sullo|sulla|sul|su)\s+))"
    r"(?:(?:(?:il|lo|la|i|gli|le|un|una|quel|quello|quella|questo|questa)\s+|l['’]\s*))?"
    r"(?:(?:video|link|pulsante|bottone|tasto|scheda|pagina|canzone|brano|file|cartella|risultato|articolo|post)\s+"
    r"(?:(?:di|del|della|su|sul|sulla|chiamat[oa]|intitolat[oa])\s+)?)?(.+?)[.!?\s]*$", re.I)
CORTESE = re.compile(r"[,.\s]+(?:per favore|grazie|per piacere)[.!?\s]*$", re.I)
VUOTE = {"il", "lo", "la", "i", "gli", "le", "un", "una", "mio", "mia", "miei", "mie", "tuo", "tua", "di", "del", "della"}
RUOLI = {"AXLink": "link", "AXButton": "pulsante", "AXRadioButton": "scheda", "AXTab": "scheda",
         "AXMenuItem": "voce di menu", "AXMenuButton": "menu", "AXCheckBox": "casella", "AXPopUpButton": "menu"}


def chiesto(frase):
    """Il nome di ciò che l'utente chiede di aprire, premere o raggiungere; None se la frase non è di quel tipo."""
    m = CHIEDE.match(CORTESE.sub("", " ".join(str(frase).split())))
    # «vai sul mio profilo e aggiorna la pagina»: il nome finisce dove comincia il comando dopo.
    nome = re.split(r"[,;:]\s|\s(?:e\s+poi|poi|e)\s", m[1], maxsplit=1)[0].strip(" ,.;:«»\"'") if m else ""
    return nome if nome and len(nome.split()) <= 8 and any(len(p) >= 3 for p in _parole(nome)) else None


def _parole(testo):
    """Minuscolo, senza accenti né segni: «GPT-Live 1.2» e «gpt live 1 2» sono le stesse parole."""
    piano = "".join(c for c in unicodedata.normalize("NFD", str(testo)) if unicodedata.category(c) != "Mn")
    return re.sub(r"[^\w\s]|_", " ", piano.casefold()).split()


def somiglia(nome, etichetta):
    """Da 0 a 100. Contano le parole intere («play» non è «multiplayer»); una parola lunga può essere storpiata."""
    n, e = _parole(nome), _parole(etichetta)
    n = [p for p in n if p not in VUOTE] or n   # «il mio profilo» a schermo è «Profilo»
    if not n or not e:
        return 0
    if n == e:
        return 100
    if e[:len(n)] == n:
        return 90

    def presente(p):
        return p in e or (len(p) >= 5 and any(len(q) >= 5 and difflib.SequenceMatcher(None, p, q).ratio() >= 0.8
                                                for q in e))
    trovate = sum(presente(p) for p in n)
    if trovate == len(n):
        return 80
    # Una parola su tre o più sentita male: il nome resta riconoscibile, ma non abbastanza per premere da soli.
    return 60 if len(n) >= 3 and trovate == len(n) - 1 else 0


def _finestra_davanti(sessione):
    """La finestra che l'utente ha davanti; None se non ce n'è. Mai indovinare: tra più finestre senza sapere quale, errore."""
    pid = app_davanti()["pid"]
    if not pid:
        return None
    titolo = _finestra(pid).get("titolo")
    r = subprocess.run([CUA, "call", "--socket", str(SOCK), "list_windows",
                        json.dumps({"pid": pid, "on_screen_only": True, "session": sessione})],
                       capture_output=True, text=True, timeout=1.5)
    finestre = [w for w in json.loads(r.stdout).get("windows", [])
                if w.get("layer") == 0 and w.get("on_current_space") is not False]
    stesse = [w for w in finestre if titolo and w.get("title") == titolo]
    scelta = stesse if len(stesse) == 1 else finestre
    if len(scelta) > 1:
        raise ValueError("quale finestra?")
    if not scelta or "Voce · Claude" in str(scelta[0].get("title")):
        return None  # la pagina del microfono non è mai una destinazione
    return scelta[0]


def a_schermo(nome, sessione="occhi", limite=4):
    """Gli elementi premibili della finestra davanti che portano quel nome, dal più somigliante.
    Chi poi preme deve usare la stessa sessione: il riferimento all'elemento vale lì."""
    w = _finestra_davanti(sessione)
    if not w:
        return []
    r = subprocess.run([CUA, "call", "--socket", str(SOCK), "get_window_state",
                        json.dumps({"pid": w["pid"], "window_id": w["window_id"], "session": sessione,
                                    "include_screenshot": False, "tree_format": "elements", "max_elements": 600})],
                       capture_output=True, text=True, timeout=2.5)
    stato = json.loads(r.stdout)
    if "elements" not in stato:
        raise ValueError(stato.get("code") or "finestra non letta")  # non letta non vuol dire «a schermo niente»
    bordo = w.get("bounds") or {}
    trovati = {}
    for e in stato["elements"]:
        etichetta = " ".join(str(e.get("label") or "").split())
        if not etichetta or "AXPress" not in (e.get("actions") or []) or e.get("enabled") is False:
            continue
        punti = somiglia(nome, etichetta)
        if not punti:
            continue
        f = e.get("frame") or {}
        cx, cy = f.get("x", 0) + f.get("w", 0) / 2, f.get("y", 0) + f.get("h", 0) / 2
        visibile = bool(bordo) and (bordo["x"] <= cx <= bordo["x"] + bordo["width"]
                                    and bordo["y"] <= cy <= bordo["y"] + bordo["height"])
        # Lo stesso bersaglio compare più volte (miniatura e titolo, pulsante e testo dentro): è uno solo.
        chiave = (tuple(_parole(etichetta)), e.get("url") or (round(cx), round(cy)))
        c = {"etichetta": _corto(etichetta, 80), "ruolo": RUOLI.get(e.get("role"), "elemento"), "punti": punti,
             "visibile": visibile, "token": e.get("element_token"), "pid": w["pid"], "window_id": w["window_id"]}
        if chiave not in trovati or (visibile, punti) > (trovati[chiave]["visibile"], trovati[chiave]["punti"]):
            trovati[chiave] = c
    return sorted(trovati.values(), key=lambda c: (-c["punti"], not c["visibile"]))[:limite]


def unico(candidati):
    """Il candidato da premere senza chiedere: nome pieno, e nessun altro che gli stia vicino. Altrimenti None."""
    if not candidati or candidati[0]["punti"] < 80 or not candidati[0].get("token"):
        return None
    primo, altri = candidati[0], candidati[1:]
    if any(c["punti"] > primo["punti"] - 10 and (c["visibile"] or not primo["visibile"]) for c in altri):
        return None
    return primo


def elenca(nome, candidati):
    """Una riga per Claude: che cosa c'è già a schermo con quel nome, numerato; o che non c'è niente."""
    if not candidati:
        return f"a schermo niente che si chiami «{_corto(nome, 60)}»"
    return f"a schermo per «{_corto(nome, 60)}»: " + "; ".join(
        f"{i}) {c['ruolo']} «{c['etichetta']}»" + ("" if c["visibile"] else " (fuori vista, nella pagina)")
        for i, c in enumerate(candidati, 1))


# --- «Guarda», «seguimi» ---
# «Guarda, secondo me…» è un modo di dire e «guarda cosa ho domani» parla dell'agenda: serve anche qualcosa che stia
# sullo schermo, oppure la parola da sola.
SCHERMO = (r"(?:mac|schermo|schermata|monitor|qui|qua|finestra|pagina|davanti|screen|here|"
           r"this(?!\s+(?:week|month|year|time|morning|afternoon|evening|weekend)\b)|"
           r"quest[oaie](?!\s+(?:sera|mattina|pomeriggio|notte|settimana|volta|mese|anno|fine|weekend|giorni)\b)|"
           r"(?:cosa|quello\s+che)\s+(?:sto\s+\w+ndo|vedo|ho\s+(?:aperto|scritto))|cosa\s+c['’]è(?:\s+scritto|\s*(?:$|[.?!])))")
VEDERE = re.compile(
    r"^\W*(?:(?:ok|okay|allora|ora|adesso|dai|ehi|claude|e)\W+)*(?:guarda|guardalo|guardala|vedi|dai\s+un['’\s]*occhiata|look)"
    r"(?:\s+(?:un\s+(?:po['’]?|attimo|momento)|adesso|ora|bene|here))*\W*$|"
    r"\b(?:guarda(?:mi)?|guardi|guardare|vedi(?!\s+di\b)|leggi|osserva|occhiata|look\s+at|see|read|"
    r"(?:puoi|potresti|riesci\s+a|prova\s+a|ti\s+faccio)\s+(?:vedere|leggere))\b[^.?!]{0,30}?\b" + SCHERMO + r"(?!\w)|"
    r"\b(?:cosa|che)\s+vedi\b|\b(?:lo|la|li|le|mi)\s+vedi(?=\s*(?:$|[?.!,]|(?:qui|qua|anche|adesso|ora|bene)\b))|"
    r"\bcosa\s+(?:c['’]è|ho)\s+(?:qui|qua|davanti|aperto|(?:a|su|sullo|sul|nello|in)\s+(?:quest[oa]\s+)?"
    r"(?:schermo|schermata|monitor|mac|video|pagina|finestra))\b|\bwhat\s+do\s+you\s+see\b", re.I)
# «Mi segui?» e «segui quello che c'è scritto» non chiedono di guardare che cosa fa.
SEGUIRE = re.compile(
    r"\bseguimi\b(?!\s+(?:(?:anche\s+)?su\s+(?!quest)|nel\s+(?:ragionamento|discorso)\b))|"
    r"\bmi\s+segui\s+(?:passo|mentre|nel\s+fare|sullo\s+schermo|sul\s+mac)\b|"
    r"\bsegui\s+(?:passo|(?:quello\s+che|cosa|ciò\s+che)\s+(?:sto|faccio)|i\s+miei\s+(?:passi|passaggi|clic|movimenti)|"
    r"lo\s+schermo|il\s+mac)\b|\bguarda\s+(?:come|cosa|quello\s+che)\s+faccio\b|"
    r"\bfollow\s+(?:me(?!\s+on\b)|along|what\s+i)\b|\bwatch\s+(?:me|what\s+i)\b", re.I)
# «Basta cliccare su Salva?» e «ho finito il primo campo» sono passi, non la fine: conta la parola da sola. Nel dubbio
# si continua: la frase arriva comunque a Claude, che smette quando la capisce così.
PRIMA = r"^\W*(?:(?:ok|okay|va\s+bene|perfetto|no|ecco|grazie|allora|dai|claude)\W+)*"
DOPO = r"(?:\s+(?:così|qui|qua|grazie|pure|tutto|ora|adesso|per\s+(?:ora|adesso|oggi)))*\s*(?:$|[,.;!…])"
BASTA = re.compile(
    PRIMA + r"(?:(?:stop|fermati)\b|(?:basta|smetti|smettila|finito|enough)" + DOPO + r")|"
    r"(?<!non )\bbasta\s+così" + DOPO + r"|(?<!non )(?<!quando )(?<!appena )(?<!se )\b(?:ho|abbiamo)\s+finito" + DOPO + r"|"
    r"\bbasta\s+(?:seguirmi|guardare)\b|\bsmett\w*\s+di\s+(?:seguir|guardar)\w*|\bnon\s+(?:mi\s+seguire|seguirmi)\b|"
    r"\bstop\s+(?:following|watching)\b", re.I)


def vuole_vedere(frase):
    """L'utente chiede di guardare lo schermo: l'immagine parte con la frase, presa mentre parla."""
    return bool(VEDERE.search(str(frase)) or SEGUIRE.search(str(frase)))


def vuole_guida(frase):
    """L'utente chiede di essere seguito passo passo."""
    return bool(SEGUIRE.search(str(frase)))


def basta_guida(frase):
    """L'utente, che si faceva seguire, dice che ha finito."""
    return bool(BASTA.search(str(frase)))


def foto(lato=1600):
    """Tutto lo schermo in JPEG, in memoria: circa 0,15 secondi. None se non si riesce a prenderlo."""
    with tempfile.TemporaryDirectory(prefix="voce-occhi-") as cartella:
        percorso = Path(cartella) / "schermo.jpg"
        try:
            return percorso.read_bytes() if fotografa_schermo(percorso, lato) else None
        except (OSError, subprocess.SubprocessError):
            return None


def fotografa_schermo(percorso, lato=1600):
    """Tutto lo schermo, barra dei menu compresa, con screencapture. True se il file c'è."""
    subprocess.run(["/usr/sbin/screencapture", "-x", "-t", "jpg", str(percorso)],
                   capture_output=True, timeout=4)
    if not (Path(percorso).is_file() and Path(percorso).stat().st_size > 0):
        return False
    subprocess.run(["/usr/bin/sips", "-Z", str(lato), str(percorso)], capture_output=True, timeout=4)
    return True


def fotografa(percorso, lato=1000):
    """Immagine dello schermo intero; se non riesce, della finestra davanti dal driver delle mani."""
    try:
        if fotografa_schermo(percorso):
            return True
    except (OSError, subprocess.SubprocessError):
        pass
    return fotografa_finestra(percorso, lato)


def fotografa_finestra(percorso, lato=1000):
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
