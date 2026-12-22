"""Smistatore veloce dei comandi sul Mac.

Una frase finita che le regole fisse di note_live non riconoscono passa da qui: Jev (TypeSafe, circa 0,35-0,5 s) o,
se SOLO_JEV è False, Gemini Flash Lite (circa 0,7-0,9 s) sceglie UNA azione da un elenco chiuso, oppure «nessuna»
e la frase va a Claude come sempre.
Il modello sceglie solo nomi da elenchi chiusi; gli indirizzi stanno in config (siti); il testo libero
(ricerca Google, parola di una scheda) entra negli script come argomento, mai come codice. La scheda Voce non si tocca mai.
"""
# I capitoli stanno in cartelle separate: tutti i moduli si importano per nome.
import sys as _sys
from pathlib import Path as _P
_SRC = _P(__file__).resolve().parent.parent
for _d in (_SRC, *(_SRC / _c for _c in ("ears", "voice", "router", "hands", "eyes"))):
    if str(_d) not in _sys.path:
        _sys.path.insert(0, str(_d))
import difflib
import json
import re
import subprocess
import threading
import time
import urllib.parse
import urllib.request
from pathlib import Path

import config
import note_live as nl
import occhi
from mani_mcp import OFF as MANI_SPENTE, irreversibile

MODELLO = "gemini-3.5-flash-lite"
URL = f"https://generativelanguage.googleapis.com/v1beta/models/{MODELLO}:generateContent"
_chiave = None


def chiave():
    global _chiave
    if _chiave is None:
        _chiave = config.chiave("GEMINI_LIVE_API_KEY")
    return _chiave


# Pagine di Notion: titolo -> id (da config/config.json, chiave «notion_pagine»). Si aprono al colpo con notion://
NOTION_PAGINE = config.CONFIG["notion_pagine"]
ELENCO_PAGINE = ", ".join(NOTION_PAGINE) or "(nessuna pagina configurata)"

AZIONI = ["nessuna", "apri_app", "vai_sito", "cerca_google", "nuova_scheda", "scheda_prossima",
          "scheda_precedente", "vai_scheda", "chiudi_scheda", "pagina_indietro", "pagina_avanti",
          "ricarica", "scorri_giu", "scorri_su", "musica_pausa", "musica_play", "musica_prossima",
          "musica_precedente", "volume_su", "volume_giu", "volume_muto", "nuova_nota", "chiudi_app", "apri_chat", "notion_apri", "notion_cerca", "notion_indietro"]

PASSO = {
    "type": "OBJECT",
    "properties": {
        "azione": {"type": "STRING", "enum": AZIONI},
        "app": {"type": "STRING", "enum": list(nl.APP_ID) + ["note"]},
        "sito": {"type": "STRING", "enum": sorted(nl.SITI)},
        **({"pagina": {"type": "STRING", "enum": list(NOTION_PAGINE)}} if NOTION_PAGINE else {}),  # enum vuoto non è valido
        "testo": {"type": "STRING"},
    },
    "required": ["azione"],
}
SCHEMA = {"type": "OBJECT", "properties": {"passi": {"type": "ARRAY", "items": PASSO, "maxItems": 3}},
          "required": ["passi"]}

ISTRUZIONI = (
    "Sei lo smistatore dei comandi vocali dell'utente sul suo Mac. La frase arriva da una trascrizione automatica "
    "in italiano e può avere parole storpiate (es. «abri» = apri, «a presafari» = apri Safari, «Apri money» = apri Note, «Abrispark» = apri Spark, non Spotify, «Abre messagem» = apri Messaggi). "
    "Con Notion in primo piano, un nome che somiglia a una pagina dell'elenco è quella pagina (notion_apri), non un'app. "
    "Se la frase è solo il nome storpiato di una pagina dell'elenco di Notion o di un'app, con o senza «apri», è un comando. "
    "Se la frase è un comando immediato sul Mac fatto di una, due o tre azioni dell'elenco, metti i passi in ordine "
    "(es. «vai su YouTube e scorri un po'» = vai_sito youtube, scorri_giu). "
    "Se anche un solo pezzo della frase non è un'azione dell'elenco, un solo passo «nessuna» e decide Claude. "
    "Sempre «nessuna» per: domande, conversazione, lavori su posta, calendario, documenti, ricerche da ragionare, "
    "dettare o scrivere testo, qualcosa che non è nell'elenco, dubbi. "
    "Nel dubbio sempre «nessuna». "
    "apri_app: apre un'app (campo app). vai_sito: apre un sito noto (campo sito). cerca_google: cerca su Google (campo testo = cosa cercare). "
    "vai_scheda: passa alla scheda di Safari che nomina un sito o un titolo (campo testo = una parola, es. forbes). "
    "chiudi_scheda: chiude la scheda attiva (testo vuoto) o quella che nomina un sito (testo = parola). "
    "scheda_prossima / scheda_precedente: scheda a destra / a sinistra. pagina_indietro / pagina_avanti: cronologia. "
    "chiudi_app: esce da un'app (campo app; «chiudi» può arrivare storpiato, es. «QD»). Mai Safari se la frase non lo dice chiaramente. "
    "apri_chat: apre in Messaggi la conversazione con una persona (testo = il nome, es. «apri Marco», «apri la chat di Giulia», «scrivi a Marco» senza testo del messaggio). "
    f"notion_apri: apre al colpo una pagina di Notion dell'elenco (campo pagina; pagine: {ELENCO_PAGINE}): usala sempre quando la pagina chiesta è lì. "
    "notion_cerca: solo per le pagine fuori elenco; apre in Notion la pagina o il database cercato (testo = cosa cercare; i titoli in Notion possono essere in inglese, quindi traduci se serve; i nomi propri restano uguali). "
    "notion_indietro: torna alla pagina precedente in Notion (solo se la frase nomina Notion o se si sta parlando di Notion). "
    "nuova_nota: crea una nota vuota nuova in Note (se c'è anche testo da scrivere: «nessuna»). "
    "«Chiudi la voce», «basta», «ciao» sono per Claude: «nessuna»."
)


# --- Jev davanti, Gemini di riserva ---
# Prova su 20 frasi vere: Jev 18/20 in 0,36 s; i due errori avevano confidenza sotto 0,65. Quindi: Jev decide
# se è sicuro (azione e nome sopra SOGLIA_JEV) e l'azione è a scelta chiusa; altrimenti decide Gemini, partito in parallelo.
SOGLIA_JEV = 0.8
# True = niente Gemini: se Jev non è sicuro, o serve testo libero, decide Claude.
SOLO_JEV = True
_chiave_jev = None


def chiave_jev():
    global _chiave_jev
    if _chiave_jev is None:
        _chiave_jev = config.chiave("TYPESAFE_API_KEY")
    return _chiave_jev


CONTESTO = ("Frase detta a voce dall'utente al suo Mac, trascritta in automatico in italiano: le parole possono essere storpiate "
            "(«abri», «a presa», «aplica» = apri; «QD», «chiude» = chiudi; «Apri money» = apri Note; «Abrispark» = apri Spark; «Abrin Ocean», «apri nozione» = apri Notion; «a presa fari», «a presafari» = apri Safari). "
            "Nel dubbio sul nome, scegli l'app o la pagina dell'elenco che suona più simile. ")
AZIONI = {
  "nessuna": "non è un comando immediato sul Mac: domanda, conversazione, commento («ok perfetto», «che stai facendo?»), lavoro su posta, calendario, documenti, scrivere testo, ricerche da ragionare, o dubbio",
  "apri_app": "aprire o portare davanti un'app del Mac (Safari, Note, Spark o Mail, Spotify, Musica, Messaggi, Notion, Terminale, Calendario, Finder, Promemoria, TextEdit, Calcolatrice, Impostazioni)",
  "chiudi_app": "chiudere o uscire da un'app (es. «chiudi TextEdit», «QD text edit»)",
  "vai_sito": "aprire un sito web in Safari (" + ", ".join(sorted(set(nl.SITI))) + ")",
  "notion_apri": "aprire una pagina di Notion tra: " + ELENCO_PAGINE,
  "scheda_prossima": "passare alla scheda successiva di Safari («prossima», «bella prossima», «vai alla prossima scheda»)",
  "scheda_precedente": "tornare alla scheda precedente di Safari",
  "chiudi_scheda": "chiudere la scheda di Safari («chiudi questa», «chiudi la scheda»)",
  "pagina_indietro": "tornare indietro alla pagina precedente",
  "scorri_giu": "scorrere la pagina in giù («scorri», «scrolla un po'»)",
  "scorri_su": "scorrere la pagina in su",
  "musica_pausa": "mettere in pausa la musica",
  "musica_play": "far ripartire la musica",
  "musica_prossima": "canzone successiva",
  "volume_su": "alzare il volume",
  "volume_giu": "abbassare il volume",
  "apri_chat_persona": "aprire la conversazione con una persona (un nome di persona: «apri Marco», «apri la chat di Giulia»)",
  "altro_comando": "comando sul Mac che richiede un testo libero: cercare su Google, aprire la chat di una persona in Messaggi, cercare una pagina di Notion fuori elenco, andare alla scheda di un sito nominato, più azioni insieme",
}
JAPP = {**{k: k for k in list(nl.APP_ID) + ["note"]}, "nessuna_app": "la frase non nomina nessuna di queste app (per esempio nomina una persona, una pagina o un sito)"}
JSITI = {**{k: k for k in sorted(set(nl.SITI))}, "nessun_sito": "la frase non nomina nessuno di questi siti"}
SINONIMI_PAG = config.CONFIG["sinonimi_pagine"]  # titolo -> come lo si dice a voce (config/config.json)
JPAG = {**{k: f"{k}: {SINONIMI_PAG.get(k, k)}" for k in NOTION_PAGINE}, "nessuna_pagina": "la frase non nomina nessuna di queste pagine"}

def domande():
    return {
      "azione": {"type": "choice", "instructions": CONTESTO + "Quale azione chiede l'utente?", "criteria": AZIONI},
      "app": {"type": "choice", "instructions": CONTESTO + "Se la frase nomina un'app da aprire o chiudere, quale? (Spark = posta; «money» = note)", "criteria": JAPP},
      "sito": {"type": "choice", "instructions": CONTESTO + "Se la frase nomina un sito web, quale?", "criteria": JSITI},
      "pagina": {"type": "choice", "instructions": CONTESTO + "Se la frase nomina una pagina di Notion, quale?", "criteria": JPAG},
    }
Q = domande()

def jev(frase, app_davanti="Safari"):
    """Jev (TypeSafe), circa 0,35 s: solo scelte chiuse."""
    body = {"state": {"app_in_primo_piano": app_davanti, "frase": frase}, "model": "jev-latest", "questions": Q}
    req = urllib.request.Request("https://api.typesafe.ai/v1/systemone", data=json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {chiave_jev()}", "Content-Type": "application/json", "Accept": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=1.5))



# Come si sente dire il nome di un'app, comprese le storpiature viste nel registro, e come la chiama il sistema.
DETTA = {"note": ("note", "notes", "nota", "money"), "notion": ("notion", "nozione", "ocean"),
         "messaggi": ("messaggi", "messagem", "messages"), "terminale": ("terminale", "terminal"),
         "calendario": ("calendario", "calendar"), "musica": ("musica", "music"),
         "impostazioni": ("impostazioni", "settings"), "promemoria": ("promemoria", "reminders"),
         "anteprima": ("anteprima", "preview"), "calcolatrice": ("calcolatrice", "calculator"),
         "spark": ("spark", "posta", "mail"), "mail": ("mail", "posta", "spark"), "posta": ("posta", "mail", "spark")}
COMANDO = re.compile(r"(?:(?:ok|okay|allora|ora|adesso|dai|ehi|sì|si|mi|e) )*(?:apri\w*|abri\w*|abre\w*|apre\w*|a pre\w*|"
                     r"aplica|apli|chiud\w*|qd|esci|porta\w*|vai|torna|mostrami|metti|passa|lancia|avvia)\b")


def nomina(frase, app):
    """La frase contiene il nome dell'app, anche storpiato o attaccato al verbo («a presafari», «Abrispark»)."""
    parole = _norma(frase).split()
    pezzi = parole + [a + b for a, b in zip(parole, parole[1:])]
    return any((len(nome) >= 4 and nome in pezzo) or difflib.SequenceMatcher(None, nome, pezzo).ratio() >= 0.75
               for nome in DETTA.get(app, (app,)) for pezzo in pezzi)


def ancorata(frase, app, davanti):
    """Jev, quando non capisce una frase, risponde volentieri «apri l'app che è già davanti»: «Entra con Speed» (era
    «entra con SPID») è diventata «apri Terminale», non è successo niente di visibile e Claude non l'ha mai ricevuta.
    Un'app vale solo se la frase la nomina o se comincia come un comando, e quella già davanti solo se la nomina."""
    nominata = nomina(frase, app)
    davanti = davanti.casefold()
    stessa = any(davanti.startswith(nome) for nome in DETTA.get(app, (app,)))
    return nominata or (not stessa and bool(COMANDO.match(_norma(frase))))


def decidi_jev(frase, davanti):
    """Passi come quelli di Gemini, oppure None se Jev non è sicuro o serve testo libero."""
    r = jev(frase, davanti)["answers"]
    a, c = r["azione"]["choice"], r["azione"]["confidence"]
    # Aprire e spostarsi costa poco se sbagliato: soglia più bassa. Chiudere resta a SOGLIA_JEV.
    soglia = SOGLIA_JEV if a.startswith("chiudi") else 0.65
    if c < soglia or a in ("altro_comando", "apri_chat_persona"):
        return None
    campo = {"apri_app": "app", "chiudi_app": "app", "vai_sito": "sito", "notion_apri": "pagina"}.get(a)
    passo = {"azione": a}
    if campo:
        if r[campo]["confidence"] < soglia - 0.05 or r[campo]["choice"].startswith("nessun"):
            return None
        if campo == "app" and not ancorata(frase, r[campo]["choice"], davanti):
            return None
        passo[campo] = r[campo]["choice"]
    return {"passi": [passo], "da": "jev"}


def app_davanti():
    try:
        return occhi.app_davanti()["app"] or "sconosciuta"
    except (OSError, subprocess.SubprocessError):
        return "sconosciuta"


def decidi_sequenza(parti, davanti):
    """Ogni comando si decide da solo e tutti insieme. Uno solo incerto e l'intera frase va a Claude."""
    esiti = [None] * len(parti)

    def uno(i):
        try:
            passo = regola(parti[i])
            esiti[i] = {"passi": [passo]} if passo else decidi_jev(parti[i], davanti)
        except Exception:
            esiti[i] = None
    fili = [threading.Thread(target=uno, args=(i,), daemon=True) for i in range(len(parti))]
    for f in fili:
        f.start()
    for f in fili:
        f.join(1.6)
    if not all(esiti):
        return {"passi": [{"azione": "nessuna"}], "da": "jev"}
    return {"passi": [p for e in esiti for p in e["passi"]], "da": "jev"}


def decidi(frase):
    """Jev e Gemini partono insieme. Vince Jev se è sicuro, altrimenti si aspetta Gemini."""
    davanti = app_davanti()
    parti = clausole(frase)
    if parti:
        return decidi_sequenza(parti, davanti)
    if SOLO_JEV:
        return decidi_jev(frase, davanti) or {"passi": [{"azione": "nessuna"}], "da": "jev"}
    esiti = {}

    def con_gemini():
        try:
            esiti["gemini"] = decidi_gemini(frase, davanti)
        except Exception as ex:
            esiti["gemini_errore"] = ex
    g = threading.Thread(target=con_gemini, daemon=True)
    g.start()
    try:
        d = decidi_jev(frase, davanti)
        if d:
            return d
    except Exception:
        pass
    g.join(2.5)
    if "gemini" in esiti:
        return {**esiti["gemini"], "da": "gemini"}
    raise esiti.get("gemini_errore") or TimeoutError("gemini")


def decidi_gemini(frase, davanti):
    # L'app davanti aiuta a sciogliere i dubbi: «prossima» in Spotify è la canzone, in Safari la scheda; un nome storpiato con Notion davanti è una pagina.
    corpo = {
        "systemInstruction": {"parts": [{"text": ISTRUZIONI}]},
        "contents": [{"role": "user", "parts": [{"text": f"App in primo piano: {davanti}\nFrase: {frase}"}]}],
        "generationConfig": {"responseMimeType": "application/json", "responseSchema": SCHEMA,
                             "temperature": 0, "maxOutputTokens": 300,
                             "thinkingConfig": {"thinkingLevel": "low"}},
    }
    req = urllib.request.Request(URL, data=json.dumps(corpo).encode(),
                                 headers={"Content-Type": "application/json", "x-goog-api-key": chiave()})
    d = json.load(urllib.request.urlopen(req, timeout=2.5))
    return json.loads(d["candidates"][0]["content"]["parts"][0]["text"])


SAFARI = '''
on run argv
    set {azione, parola} to argv
    tell application "Safari"
        if (count of windows) is 0 then make new document
        set w to front window
        set n to count of tabs of w
        set i to index of current tab of w
        if azione is "prossima" or azione is "precedente" then
            set passo to 1
            if azione is "precedente" then set passo to -1
            repeat 2 times
                set i to i + passo
                if i > n then set i to 1
                if i < 1 then set i to n
                if URL of tab i of w does not start with "http://127.0.0.1:18770/" then exit repeat
            end repeat
            set current tab of w to tab i of w
        else if azione is "vai" then
            set trovata to missing value
            repeat with t in tabs of w
                set u to URL of t
                if u is not missing value and u does not start with "http://127.0.0.1:18770/" then
                    ignoring case
                        if (u contains parola) or ((name of t) contains parola) then set trovata to t
                    end ignoring
                end if
            end repeat
            if trovata is missing value then return "0"
            set current tab of w to trovata
        else
            set t to current tab of w
            if URL of t starts with "http://127.0.0.1:18770/" then return "voce"
            if azione is "indietro" then
                tell t to do JavaScript "history.back()"
            else if azione is "avanti" then
                tell t to do JavaScript "history.forward()"
            else if azione is "ricarica" then
                set URL of t to (URL of t)
            end if
        end if
        activate
        return "1"
    end tell
end run'''


def safari(azione, parola=""):
    r = subprocess.check_output(["/usr/bin/osascript", "-e", SAFARI, "--", azione, parola], timeout=3, text=True).strip()
    if r == "1":
        return {"gestita": True, "azione": "scheda"}
    if r == "voce":
        return {"gestita": True, "avviso": "La scheda Voce è riservata al microfono."}
    return {"gestita": False}


def _senza_accenti(t):
    """Minuscolo, senza accenti e senza doppie: «José» e «Jose» diventano uguali."""
    import unicodedata
    t = "".join(c for c in unicodedata.normalize("NFD", t) if unicodedata.category(c) != "Mn").casefold()
    return re.sub(r"(.)\1+", r"\1", t)


def apri_chat(nome):
    """Messaggi davanti e clic sulla conversazione che porta il nome (barra laterale). Nessun invio."""
    from voce_focus import mani
    subprocess.run(["/usr/bin/open", "-b", "com.apple.MobileSMS"], check=True, timeout=3, capture_output=True)
    subprocess.run(["/usr/bin/osascript", "-e", 'tell application id "com.apple.MobileSMS" to activate'],
                   check=True, timeout=3, capture_output=True)
    w = next((w for w in mani("list_windows", app="com.apple.MobileSMS", on_screen_only=True, session="voce-veloce")
              .get("windows", []) if w.get("layer", 0) == 0), None)
    if not w:
        return {"gestita": False}
    cerca = _senza_accenti(nome.split()[0])[:5]
    stato = mani("get_window_state", pid=w["pid"], window_id=w["window_id"], include_screenshot=False,
                 tree_format="elements", max_elements=400, session="voce-veloce")
    for e in stato.get("elements", []):
        # Solo le righe della barra laterale (AXStaticText «Nome, anteprima, data»): il nome è prima della virgola.
        etichetta = _senza_accenti(str(e.get("label") or "").split(",")[0])
        if e.get("role") == "AXStaticText" and cerca in etichetta and "AXPress" in (e.get("actions") or []):
            mani("click", pid=w["pid"], window_id=w["window_id"], element_token=e["element_token"], session="voce-veloce")
            return {"gestita": True, "azione": "chat"}
    return {"gestita": False}


def notion(testo=None):
    """Notion (app, Electron): Cmd+K, testo, Invio apre il primo risultato (circa 2 s). Il clic AX sui risultati non apre: tastiera.
    Solo lettura: nessuna scrittura nelle pagine."""
    from voce_focus import mani
    subprocess.run(["/usr/bin/open", "-b", "notion.id"], check=True, timeout=3, capture_output=True)
    w = next((w for w in mani("list_windows", app="notion.id", on_screen_only=True, session="voce-veloce")
              .get("windows", []) if w.get("layer", 0) == 0), None)
    if not w:
        return {"gestita": False}
    passi = ([{"hotkey": {"keys": ["cmd", "k"]}}, {"type_text": {"text": testo[:120], "literal": True}}]
             if testo else [{"hotkey": {"keys": ["cmd", "["]}}])
    r = mani("run_steps", pid=w["pid"], window_id=w["window_id"], session="voce-veloce",
             delivery_mode="foreground", steps=passi)
    if not r.get("ok"):
        return {"gestita": True, "avviso": "Notion non ha risposto."}
    if testo:
        time.sleep(1.0)  # i risultati arrivano dal server di Notion
        mani("run_steps", pid=w["pid"], window_id=w["window_id"], session="voce-veloce",
             delivery_mode="foreground", steps=[{"press_key": {"key": "return"}}])
    return {"gestita": True, "azione": "notion"}


def mani_lento(nome, **args):
    """Come voce_focus.mani, con più tempo: lo scorrimento a pixel può superare i 2 s alla prima chiamata."""
    cmd = ["/Applications/CuaDriver.app/Contents/MacOS/cua-driver", "call", "--socket",
           str(Path.home() / ".cua-driver/mani.sock"), nome, json.dumps(args)]
    return json.loads(subprocess.check_output(cmd, timeout=5, stderr=subprocess.DEVNULL))


def scorri(giu=True, quanti=8):
    """Scorre la finestra davanti, qualsiasi app (Safari, Notion, Note…). Mai la scheda Voce."""
    from voce_focus import mani
    davanti = app_davanti()
    if davanti == "Safari":
        return nl.scorri_safari(direzione="down" if giu else "up", quanti=quanti)
    elenco = mani("list_windows", on_screen_only=True, session="voce-veloce").get("windows", [])
    w = max((w for w in elenco if w.get("layer", 0) == 0 and w.get("z_index") is not None),
            key=lambda w: w["z_index"], default=None)
    if not w:
        return {"gestita": False}
    # Il centro della finestra, spostato a destra: fuori dalla barra laterale.
    x, y = int(w["bounds"]["width"] * 0.6), int(w["bounds"]["height"] * 0.55)
    r = mani_lento("run_steps", pid=w["pid"], window_id=w["window_id"], session="voce-veloce",
             steps=[{"scroll": {"direction": "down" if giu else "up", "amount": quanti, "x": x, "y": y}}])
    return {"gestita": True, "azione": "scroll"} if r.get("ok") else {"gestita": False}


def esegui(d):
    a, testo = d.get("azione", "nessuna"), (d.get("testo") or "").strip()
    if a == "notion_apri" and d.get("pagina") in NOTION_PAGINE:
        subprocess.run(["/usr/bin/open", "notion://www.notion.so/" + NOTION_PAGINE[d["pagina"]]], check=True, timeout=3,
                       capture_output=True)
        return {"gestita": True, "azione": "notion"}
    if a == "notion_cerca" and testo:
        return notion(testo)
    if a == "notion_indietro":
        return notion()
    if a == "apri_chat" and testo:
        return apri_chat(testo)
    if a == "nuova_nota":
        subprocess.run(["/usr/bin/osascript", "-e", '''tell application "Notes"
            set n to make new note at default folder of default account with properties {body:""}
            show n
            activate
        end tell'''], check=True, capture_output=True, timeout=4)
        return {"gestita": True, "azione": "nota"}
    if a == "chiudi_app" and d.get("app") in (set(nl.APP_ID) | {"note"}) - {"safari", "terminale"}:
        bundle = "com.apple.Notes" if d["app"] == "note" else nl.APP_ID[d["app"]]
        # quit normale: se c'è da salvare, l'app chiede lei. Safari (microfono) e Terminale (sessioni) mai da qui.
        subprocess.run(["/usr/bin/osascript", "-e", f'tell application id "{bundle}" to quit'],
                       check=True, capture_output=True, timeout=4)
        return {"gestita": True, "azione": "chiudi_app"}
    if a == "apri_app" and d.get("app") == "note":
        nl.apri_app("com.apple.Notes")
        return {"gestita": True, "azione": "note"}
    if a == "apri_app" and d.get("app") in nl.APP_ID:
        nl.apri_app(nl.APP_ID[d["app"]])
        return {"gestita": True, "azione": d["app"]}
    if a == "vai_sito" and d.get("sito") in nl.SITI:
        return nl.vai_sito(d["sito"])
    if a == "cerca_google" and testo:
        indirizzo = "https://www.google.com/search?q=" + urllib.parse.quote(testo[:200])
        subprocess.run(["/usr/bin/osascript", "-e", '''
            on run argv
                tell application "Safari"
                    if (count of windows) is 0 then make new document
                    tell front window to set current tab to (make new tab at end of tabs with properties {URL:item 1 of argv})
                    activate
                end tell
            end run''', "--", indirizzo], check=True, capture_output=True, timeout=3)
        return {"gestita": True, "azione": "cerca"}
    if a == "nuova_scheda":
        subprocess.run(["/usr/bin/osascript", "-e", '''tell application "Safari"
            if (count of windows) is 0 then
                make new document
            else
                tell front window to set current tab to (make new tab at end of tabs)
            end if
            activate
        end tell'''], check=True, capture_output=True, timeout=3)
        return {"gestita": True, "azione": "scheda"}
    if a in ("scheda_prossima", "scheda_precedente"):
        return safari(a.split("_")[1])
    if a == "vai_scheda" and testo:
        return safari("vai", testo.split()[0])
    if a == "chiudi_scheda":
        return nl.chiudi_scheda(testo or None)
    if a in ("pagina_indietro", "pagina_avanti", "ricarica"):
        return safari(a.removeprefix("pagina_"))
    if a in ("scorri_giu", "scorri_su"):
        return scorri(a == "scorri_giu")
    if a.startswith("musica_"):
        return nl.musica({"musica_pausa": "pausa", "musica_play": "play", "musica_prossima": "prossima",
                          "musica_precedente": "precedente"}[a])
    if a.startswith("volume_"):
        return nl.volume("alza" if a == "volume_su" else "abbassa", None, a == "volume_muto")
    return {"gestita": False}


# Un parziale può solo preparare una scelta. Solo la frase finale autorizza il gesto.
_anticipi = {}
_lock = threading.Lock()
_posti = threading.BoundedSemaphore(4)
ATTESA_JEV = 0.60
DURATA_ANTICIPO = 4.0


def _norma(testo):
    return " ".join(re.sub(r"[^\w\s]", " ", testo.casefold()).split())


VERBI = r"(?:apri\w*|abri|chiudi\w*|vai|torna|portami|porta|metti|mostrami|scorri|scrolla|alza|abbassa|passa)"


def clausole(testo):
    """«Porta Safari davanti e apri YouTube»: due o tre comandi brevi, ognuno con il suo verbo. Altrimenti None.
    A Claude un comando così costa una ventina di secondi, qui meno di due."""
    frase = _norma(nl.CORTESE.sub("", testo))
    parti = re.split(r" (?:e poi|poi|e) (?=" + VERBI + r"\b)", frase)
    inizio = r"(?:(?:ok|okay|allora|ora|adesso|dai) )*" + VERBI + r"\b"
    if not 2 <= len(parti) <= 3 or any(len(p.split()) > 6 or not re.match(inizio, p) for p in parti):
        return None
    return parti


# «Aggiorna» è un verbo di tutti i giorni: vale come ricarica solo da solo (o con «pagina») e con Safari davanti.
RICARICA = re.compile(r"(?:(?:ok|okay|dai|ora|adesso) )*(?:fai (?:un |il )?)?(?:aggiorna|ricarica|refresh)(?: (?:la |questa |della )?pagina)?")


def ricarica(testo):
    return RICARICA.fullmatch(_norma(nl.CORTESE.sub("", testo))) is not None


def percorso(testo):
    """Classificazione locale conservativa, senza leggere lo schermo o inviare testo."""
    frase = _norma(testo)
    if not frase or re.search(r"\b(non|no|annulla|aspetta|fermati|stop|basta|lascia stare)\b", frase):
        return "claude"
    if clausole(testo) or ricarica(testo):
        return "modello"
    if re.match(r"^(?:(?:ok|sì|si|allora|ma|e|quindi|ora|adesso) )*"
                r"(?:come|chi|che|cosa|perché|perche|quando|quanto|dove|quale|quali|cos è|"
                r"dimmi|raccontami|spiega\w*|analizza|confronta|verifica|scrivi\w*|leggi\w*|"
                r"riassumi\w*|controlla\w*|prepara\w*|grazie|ciao|perfetto|bene|ok|sì|si)\b", frase):
        # Un saluto o una conferma possono anche precedere un vero comando.
        if not re.match(r"^(?:(?:ok|sì|si|allora|perfetto|bene|grazie|ciao) )+"
                        r"(?:apri\w*|chiudi\w*|vai|portami|scorri|scrolla|mostrami|alza|abbassa)\b", frase):
            return "claude"
    if SOLO_JEV and (len(frase.split()) > 7 or re.search(r"\b(?:e poi|e dimmi|e scrivi|e confronta)\b", frase)):
        return "claude"
    return "modello"


def regola(testo):
    """Solo riferimenti espliciti, nessuna app dedotta dal contesto."""
    frase = _norma(nl.CORTESE.sub("", testo))
    scheda = re.fullmatch(r"(?:(?:vai alla|passa alla|apri la) )?(?:scheda (successiva|prossima|precedente)|"
                          r"(successiva|prossima|precedente) scheda)(?: (?:su|di) safari)?", frase)
    if scheda:
        verso = "precedente" if "precedente" in scheda.groups() else "prossima"
        return {"azione": "scheda_" + verso}
    pagina = re.fullmatch(r"(?:apri|mostrami|portami su) (?:su )?notion (.+)", frase)
    if pagina:
        titoli = [k for k in NOTION_PAGINE if _norma(k) == pagina[1]]
        if len(titoli) == 1:
            return {"azione": "notion_apri", "pagina": titoli[0]}
    if ricarica(testo) and app_davanti() == "Safari":
        return {"azione": "ricarica"}
    return None


def _avvia(testo):
    evento, risultato = threading.Event(), {}
    posti = _posti
    if not posti.acquire(blocking=False):
        raise TimeoutError("router occupato")
    def lavora():
        try:
            risultato["d"] = decidi(testo)
        except Exception as ex:
            risultato["errore"] = ex
        finally:
            posti.release()
            evento.set()
    try:
        threading.Thread(target=lavora, daemon=True).start()
    except RuntimeError:
        posti.release()
        raise
    return evento, risultato


def scarta(giro):
    with _lock:
        for k in list(_anticipi):
            if k[0] == giro:
                del _anticipi[k]


def fissa(testo):
    """La frase è già un comando delle regole fisse di note_live: non serve né il modello né una seconda lettura."""
    semplice = nl.CORTESE.sub("", testo.strip())
    return any(r.fullmatch(semplice) for r in (nl.APP, nl.SCROLL, nl.IN_CIMA, nl.VAI_SITO, nl.VOLUME,
                                                nl.MUSICA, nl.VAI_SCHEDA, nl.CHIUDI_SCHEDA))


def anticipa(testo, giro=""):
    """Avvia al massimo quattro richieste contemporanee. Non esegue azioni."""
    if len(_norma(testo).split()) < 2 or percorso(testo) == "claude" or regola(testo) or fissa(testo):
        return
    chiave = (giro, _norma(testo))
    with _lock:
        ora = time.monotonic()
        for k, (t0, _) in list(_anticipi.items()):
            if ora - t0 > DURATA_ANTICIPO:
                del _anticipi[k]
        if chiave not in _anticipi:
            try:
                _anticipi[chiave] = (ora, _avvia(testo))
            except (TimeoutError, RuntimeError):
                pass


def _decidi_presto(frase, giro):
    with _lock:
        voce = _anticipi.pop((giro, _norma(frase)), None)
    scarta(giro)
    if percorso(frase) == "claude":
        return {"passi": [], "da": "diretto"}, "saltata"
    passo = regola(frase)
    if passo:
        return {"passi": [passo], "da": "regola"}, "locale"
    valida = voce is not None and time.monotonic() - voce[0] <= DURATA_ANTICIPO
    evento, risultato = voce[1] if valida else _avvia(frase)
    stato = ("pronta" if evento.is_set() else "in_corso") if valida else "assente"
    # Una sequenza decide più comandi insieme: mezzo secondo in più costa meno dei venti di Claude.
    if not evento.wait((ATTESA_JEV + (0.6 if clausole(frase) else 0)) if SOLO_JEV else 2.5):
        raise TimeoutError("router")
    if "errore" in risultato:
        raise risultato["errore"]
    return risultato["d"], stato


def guarda(frase):
    """«Apri X» che non è un'app né un sito noto: mentre il modello decide si legge la finestra davanti.
    Se X è già lì, uno solo e con il nome pieno, lo si preme invece di mandare Claude a cercarlo."""
    nome = occhi.chiesto(frase)
    if not nome or percorso(frase) == "claude" or fissa(frase) or MANI_SPENTE.exists():
        return None
    evento, esito = threading.Event(), {}

    def lavora():
        try:
            esito["candidati"] = occhi.a_schermo(nome, sessione="voce-veloce")
        except Exception:
            pass
        finally:
            evento.set()
    threading.Thread(target=lavora, daemon=True).start()
    return evento, esito


def premi_a_schermo(vista):
    """Solo un bersaglio certo e innocuo. Più candidati, nessuno, o un nome che invia o cancella: decide Claude."""
    if not vista or not vista[0].wait(1.2):
        return None
    c = occhi.unico(vista[1].get("candidati") or [])
    if not c or irreversibile(c["etichetta"]):
        return None
    from voce_focus import mani
    r = mani("click", pid=c["pid"], window_id=c["window_id"], element_token=c["token"], session="voce-veloce")
    if r.get("ok") is False or r.get("error"):
        return None
    return {"gestita": True, "azione": "schermo", "bersaglio": c["etichetta"]}


def prova(frase, giro=""):
    """Un timeout consegna la frase a Claude. Il thread tardivo non può agire."""
    t = time.monotonic()
    stato = "errore"
    inizio_gesto = None
    completati = 0
    vista = guarda(frase)
    try:
        d, stato = _decidi_presto(frase, giro)
        passi = d.get("passi") or []
        if not passi or any(p.get("azione") == "nessuna" for p in passi):
            inizio_gesto = time.monotonic()
            esito = premi_a_schermo(vista)
            if esito:
                d = {"da": "schermo"}
            else:
                esito, inizio_gesto = {"gestita": False}, None
        else:
            inizio_gesto = time.monotonic()
            for i, p in enumerate(passi):
                if i:
                    time.sleep(0.7)  # la pagina appena aperta deve esserci prima del passo dopo
                esito = esegui(p)
                if not esito.get("gestita") or esito.get("avviso"):
                    # Primo passo fallito: decide Claude. Passi già fatti: non si rifanno, si avvisa.
                    esito = {"gestita": True, "avviso": "Comando fatto a metà."} if i else esito
                    break
                completati += 1
    except Exception as ex:
        # Never offer the entire request to Claude after completing a step.
        d = {"errore": type(ex).__name__}
        esito = {"gestita": True, "avviso": "Comando fatto a metà."} if completati else {"gestita": False}
    fine = time.monotonic()
    metriche = {"via": d.get("da", d.get("errore", "modello")), "anticipo": stato,
                "decisione_ms": round(((inizio_gesto or fine) - t) * 1000),
                "gesto_ms": round((fine - (inizio_gesto or fine)) * 1000)}
    esito["veloce"] = f"{fine - t:.2f}s {json.dumps(metriche)}"
    return esito


if __name__ == "__main__":
    import sys
    for f in sys.argv[1:]:
        t = time.time()
        print(f"{time.time()-t:.2f}s", f, "→", decidi(f), f"{time.time()-t:.2f}s")
