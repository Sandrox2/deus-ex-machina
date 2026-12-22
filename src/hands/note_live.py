"""Gesti locali limitati. Solo Note può partire prima della fine della frase."""
import html
import json
from pathlib import Path
import re
import subprocess
import threading
import time
from dataclasses import dataclass
# I capitoli stanno in cartelle separate: tutti i moduli si importano per nome (import note_live, import config...).
import sys as _sys
from pathlib import Path as _P
_SRC = _P(__file__).resolve().parent.parent
for _d in (_SRC, *(_SRC / _c for _c in ("ears", "voice", "router", "hands"))):
    if str(_d) not in _sys.path:
        _sys.path.insert(0, str(_d))
import config
from voce_focus import mostra

PREFISSO = r"^(?:(?:ok|okay|ehi|allora|per favore|sì|si|dai|ora|adesso|mi|lo)[,.\s]+){0,4}(?:apri|abri|apre|aprì)(?:mi)?\s+(?:l['’]app\s+)?"
APRI = re.compile(PREFISSO + r"(?:le\s+)?note\b", re.I)
APP_ID = {"safari":"com.apple.Safari", "calcolatrice":"com.apple.calculator",
          "textedit":"com.apple.TextEdit", "finder":"com.apple.finder",
          # Solo le app ammesse nel manifest di mani.
          "musica":"com.apple.Music", "spotify":"com.spotify.client", "calendario":"com.apple.iCal",
          "promemoria":"com.apple.reminders", "anteprima":"com.apple.Preview",
          "terminale":"com.apple.Terminal", "pages":"com.apple.iWork.Pages",
          "numbers":"com.apple.iWork.Numbers", "keynote":"com.apple.iWork.Keynote",
          "impostazioni":"com.apple.systempreferences",
          # Spark e Messaggi: solo aprirli e portarli davanti; dentro non si tocca niente (mani li esclude).
          "spark":"com.readdle.SparkDesktop.appstore", "mail":"com.readdle.SparkDesktop.appstore",
          "posta":"com.readdle.SparkDesktop.appstore", "messaggi":"com.apple.MobileSMS",
          "notion":"notion.id"}  # Notion come app sul Mac, non il sito
APP = re.compile(PREFISSO + r"(?:(?:la|il|i|lo|le|l['’])\s*)?(" + "|".join(APP_ID) + r")(?:\s+di sistema)?[.?!,\s]*$", re.I)

# Musica: Spotify se sta suonando o è aperto, altrimenti Musica. Nessun testo dal parlato entra nello script.
# «Avanti», «indietro», «riprendi», «salta» da soli sono parole di conversazione: valgono solo con «canzone» o «musica».
_BRANO = r"\s+(?:la\s+)?(?:musica|canzone|brano)"
MUSICA = re.compile(r"^(?:(?:ok|dai|ora|adesso|metti|fai)[,\s]+)*(?:(?:la|il)\s+)?(?:"
                    r"(pausa|play|prossima|precedente|canzone successiva|canzone precedente|stop alla musica|"
                    r"ferma la musica|fai partire la musica)(?:" + _BRANO + r")?"
                    r"|(avanti|indietro|salta|riprendi|successiva)" + _BRANO + r")[.!?\s]*$", re.I)
VOLUME = re.compile(r"^(?:(?:ok|dai|ora|adesso)[,\s]+)*(?:(alza|abbassa)(?:\s+(?:il|un po['’]? il))?\s+(?:il\s+)?volume"
                    r"(?:\s+(?:di\s+)?(?:un po['’]?|tanto|molto))?|volume\s+(?:al?\s+)?(\d{1,3})(?:\s*(?:%|per cento))?|"
                    r"(muto|togli l['’]audio|silenzia))[.!?\s]*$", re.I)
CHIUDI_SCHEDA = re.compile(r"^(?:(?:ok|okay|dai|ora|adesso)[,.\s]+)*chiudi\s+(?:la\s+|l['’]ultima\s+|questa\s+)?(?:scheda|pagina|tab)"
                           r"(?:\s+(?:di|del|della|su)\s+(.+?))?[.!?\s]*$", re.I)
# Siti: solo questi indirizzi, scelti in config. Dal parlato arriva il nome, mai l'URL.
SITI = config.CONFIG["siti"]  # siti pubblici di default + quelli personali di config/config.json
VAI_SITO = re.compile(r"^(?:(?:ok|okay|perfetto|ora|adesso|dai)[,.\s]+)*(?:(?:apri|abri|a\s?pre)\s*safari[,\s]+(?:e\s+)?)?(?:vai|apri|abri|mostrami|aprimi|portami|fammi vedere)\s+(?:su|a|in|l['’])?\s*"
                      r"(" + "|".join(sorted((re.escape(s) for s in SITI), key=len, reverse=True)) + r")"
                      r"(?:\s+su safari)?[.!?\s]*$", re.I)
SCROLL = re.compile(r"^(?:(?:ok|dai|ora|vai)[, ]+)?(?:scrolla|scorri)(?: (?:un (?:altro )?po['’]?|ancora|a quella velocità|più lentamente|più piano|più veloce))?(?: (?:verso (?:l['’]|il )?|in )?(su|giù|giu|alto|basso))?(?:[, ]+vai)?[.! ]*$", re.I)
# «Vai su» da solo no: può essere una risposta, o l'inizio di «vai su YouTube».
IN_CIMA = re.compile(r"^(?:(?:ok|okay|dai|ora|adesso)[,. ]+)*(?:torna su|(?:torna|vai) (?:in cima|tutto su))(?: (?:alla|della) pagina)?[.!? ]*$", re.I)
FINO_IN_FONDO = 50  # scatti: il massimo che il driver accetta; una pagina che si muove da sé arriva fino all'estremo
NUOVA_SCHEDA = re.compile(r"^(?:(?:vai su|apri) safari[, ]+)?apri (?:una )?nuova scheda(?: (?:su|in|di) safari)?[.! ]*$", re.I)
CORTESE = re.compile(r"[,.\s]+(?:per favore|grazie|per piacere)[.!?\s]*$", re.I)
VAI_SCHEDA = re.compile(r"^(?:(?:ok|okay|perfetto|ora|adesso|vabbè)[,.\s]+)*(?:vai (?:qui )?(?:su|in quella schermata di)|apri|mostrami|torna su)\s+(x|ics|twitter|you\s?tube)(?:[, ]+e\s+((?:fai|fa|f['’]) una scrollata|scorri|scrolla))?[.!?\s]*$", re.I)
NUOVA = re.compile(r"^una (?:nuova )?nota\b(?:\s+(?:con scritto|con il testo|che dice))?[\s:,.—-]*", re.I)
SCRIVI = re.compile(r"^(?:e\s+)?(?:poi\s+)?scrivi(?:ci)?\b", re.I)
ALTRO = re.compile(r"^(?:su|in|nel|nella|nelle|alla|sotto|sopra|a|ad|qui|questa nota|una (?:nuova )?nota|un messaggio|una mail|un['’]email)\b", re.I)
STOP = re.compile(r"(?:^|[,.!?:;]\s*|\s+)(?:fermati|annulla|lascia stare|stop|aspetta un attimo|no[, ]+non scrivere)\b", re.I)

# --- La prima parte della frase parte mentre l'utente dice il resto ---
# «Apri YouTube e cerca…»: YouTube si apre appena «e cerca» chiude la clausola, non alla fine della frase.
# Parte solo ciò che una frase dopo può correggere (un'app, un sito, una scheda già aperta, uno scorrimento) e solo
# con le regole fisse: nessun modello decide su un parziale. Si spegne con «anticipo»: false in config.json.
ANTICIPO = config.CONFIG.get("anticipo", True) is not False
ANTICIPABILI = (SCROLL, VAI_SCHEDA, VAI_SITO, APP)
# All'inizio di una pausa la frase può essere già tutta lì («Apri YouTube»): parte senza aspettare che il silenzio
# la chiuda. Solo aprire: uno scorrimento partito su «Scorri» non si corregge se la frase finiva con «su».
IN_PAUSA = (VAI_SCHEDA, VAI_SITO, APP)
TAGLIO = re.compile(r"[,.;:!?]+\s+(?=\S)|\s+(?=(?:e\s+poi|poi|e)\s+\S)", re.I)
LEGAME = re.compile(r"^(?:(?:e\s+poi|poi|e)\s+)+", re.I)
NEGA = re.compile(r"\b(?:non|no|annulla|aspetta|fermati|stop|basta|lascia stare)\b", re.I)


def anticipabile(testo):
    semplice = CORTESE.sub("", testo.strip())
    return any(r.fullmatch(semplice) for r in ANTICIPABILI)


def prima_clausola(frase):
    """(comando, resto) se la frase comincia con un comando anticipabile già chiuso da una virgola, da «e» o da «poi»
    seguiti da altre parole. Chi racconta («gli dico: apri YouTube e…») non comincia con il comando: None."""
    frase = frase.strip()
    for m in TAGLIO.finditer(frase):
        clausola = frase[:m.start()]
        if len(clausola.split()) > 6:
            break
        if anticipabile(clausola):
            return clausola, LEGAME.sub("", frase[m.end():]).strip()
    return None

SCHEDA = '''
if application "Safari" is not running then return 0
tell application "Safari"
    set candidato to missing value
    repeat with w in windows
        repeat with t in tabs of w
            set indirizzo to URL of t
            if indirizzo starts with "https://DOMINIO1/" or indirizzo starts with "https://DOMINIO2/" then
                if id of w is id of front window and index of t is index of current tab of w then
                    activate
                    return id of w
                end if
                if candidato is not missing value then return 0
                set candidato to {w, t}
            end if
        end repeat
    end repeat
    if candidato is missing value then return 0
    set {winX, tabX} to candidato
    set current tab of winX to tabX
    set index of winX to 1
    activate
    if URL of current tab of front window is not URL of tabX then return 0
    return id of winX
end tell'''


SCORRI_PAGINA = '''on run argv
    if application "Safari" is not running then return ""
    tell application "Safari"
        if not frontmost or (count of windows) is 0 then return ""
        if URL of current tab of front window starts with "http://127.0.0.1:18770/" then return ""
        return do JavaScript "(function(v){var e=document.scrollingElement,ferma=[document.documentElement,document.body].some(function(n){return n&&/hidden|clip/.test(getComputedStyle(n).overflowY)});if(!e||ferma||e.scrollHeight<innerHeight*1.25||(v>0?scrollY+innerHeight>=e.scrollHeight-2:scrollY<=2))return 0;scrollBy({top:v*innerHeight,behavior:'smooth'});return 1})(" & item 1 of argv & ")" in current tab of front window
    end tell
end run'''


def scorri_pagina(direzione, quanti):
    """La pagina si muove da sé, in un decimo di secondo. False se non è il documento a scorrere (riquadri interni, un
    dialogo aperto, JavaScript dagli eventi Apple spento): allora resta la rotellina. None se Safari non risponde in
    tempo: può averlo fatto lo stesso, e un secondo gesto farebbe due schermate."""
    passi = (10 ** 6 if quanti >= FINO_IN_FONDO else 0.8 if quanti == 10 else quanti * 0.08) * (1 if direzione == "down" else -1)
    try:
        r = subprocess.run(["/usr/bin/osascript", "-e", SCORRI_PAGINA, "--", f"{passi:.2f}"],
                           capture_output=True, text=True, timeout=2)
        return r.stdout.strip() in ("1", "1.0")
    except subprocess.TimeoutExpired:
        return None
    except (OSError, subprocess.SubprocessError):
        return False


def scorri_safari(wid=None, direzione="down", quanti=10):
    """Un solo scorrimento. Se cambia l'app o la finestra, non inviare altri eventi."""
    fatto = not wid and scorri_pagina(direzione, quanti)
    if fatto or fatto is None:
        return {"gestita": True, "azione": "scroll"} if fatto else {"gestita": True, "avviso": "Scorrimento non verificato."}
    try:
        primo = int(subprocess.check_output(["/usr/bin/osascript", "-e", '''
            if application "Safari" is not running then return 0
            tell application "Safari"
                if not frontmost or (count of windows) is 0 then return 0
                if URL of current tab of front window starts with "http://127.0.0.1:18770/" then return 0
                return id of front window
            end tell'''], timeout=2, text=True))
        if not primo or (wid and primo != wid):
            return {"gestita": bool(wid), "avviso": "Finestra cambiata." if wid else ""}
        driver = ["/Applications/CuaDriver.app/Contents/MacOS/cua-driver", "call", "--socket",
                  str(Path.home() / ".cua-driver/mani.sock")]

        def chiama(nome, **args):
            return json.loads(subprocess.check_output(driver + [nome, json.dumps(args)], timeout=3))

        elenco = chiama("list_windows", app="Safari", on_screen_only=True)
        # Il numero di finestra di AppleScript non è quello del driver: si prende la finestra a schermo di Safari
        # più in alto (z_index più basso), senza pretendere che sia proprio la zero.
        win = min((w for w in elenco["windows"] if w.get("layer", 0) == 0 and w.get("z_index") is not None),
                  key=lambda w: w["z_index"])
        if "Voce · Claude" in win["title"]:
            return {"gestita": True, "avviso": "La scheda Voce è riservata al microfono."}
        # Rotellina in un punto della pagina, in background: 0,15 s contro 1,3 s in primo piano, e arriva
        # dove la tastiera no (lo scroll da tastiera su Safari spesso non si muove). Punto spostato a destra: fuori dalla barra laterale.
        x, y = int(win["bounds"]["width"] * 0.6), int(win["bounds"]["height"] * 0.55)
        esito = chiama("run_steps", pid=win["pid"], window_id=win["window_id"], session="voce-live",
                       steps=[{"scroll": {"direction": direzione, "amount": quanti, "x": x, "y": y}}])
        if esito.get("ok"):
            return {"gestita": True, "azione": "scroll"}
    except (ValueError, KeyError, OSError, StopIteration, subprocess.SubprocessError) as e:
        print(f"scorri_safari: {type(e).__name__} {str(e)[:120]}", file=_sys.stderr)
    return {"gestita": True, "avviso": "Scorrimento non verificato."}


def vai_scheda(sito, scorri):
    """Solo una scheda esistente e univoca. Nessun URL o codice arriva dal parlato."""
    try:
        domini = ("www.youtube.com", "youtube.com") if sito.lower().startswith("you") else ("x.com", "twitter.com")
        script = SCHEDA.replace("DOMINIO1", domini[0]).replace("DOMINIO2", domini[1])
        wid = int(subprocess.check_output(["/usr/bin/osascript", "-e", script], timeout=3, text=True))
        if not wid:
            return {"gestita": False}
        if not mostra(app="com.apple.Safari", wid=wid):
            return {"gestita": True, "avviso": "Non vedo la scheda richiesta in primo piano."}
        if scorri:
            return scorri_safari(wid)
        return {"gestita": True, "azione": "scheda"}
    except (ValueError, KeyError, OSError, StopIteration, subprocess.SubprocessError):
        return {"gestita": True, "avviso": "Non riesco a verificare la scheda di Safari."}


SITO = '''
on run argv
    set {dominio, indirizzo, esatto} to argv
    tell application "Safari"
        if (count of windows) is 0 then make new document
        set w to front window
        repeat with t in tabs of w
            set u to URL of t
            if u is not missing value and (u starts with "https://" & dominio & "/" or u starts with "https://www." & dominio & "/") then
                set current tab of w to t
                if esatto is "1" and u is not indirizzo then set URL of t to indirizzo
                activate
                return id of w
            end if
        end repeat
        tell w to set current tab to (make new tab at end of tabs with properties {URL:indirizzo})
        activate
        return id of w
    end tell
end run'''


def vai_sito(nome):
    """Scheda esistente del sito nella finestra principale, altrimenti una scheda nuova lì. Mai la scheda Voce."""
    indirizzo = SITI[re.sub(r"\s+", " ", nome.casefold())]
    dominio = re.sub(r"^www\.", "", indirizzo.split("/")[2])
    esatto = "1" if indirizzo.rstrip("/").count("/") > 2 else "0"
    try:
        wid = int(subprocess.check_output(["/usr/bin/osascript", "-e", SITO, "--", dominio, indirizzo, esatto],
                                          timeout=4, text=True))
        if not mostra(app="com.apple.Safari", wid=wid):
            return {"gestita": True, "avviso": "Non vedo Safari in primo piano."}
        return {"gestita": True, "azione": "sito"}
    except (ValueError, OSError, subprocess.SubprocessError):
        return {"gestita": True, "avviso": "Non riesco ad aprire il sito."}


CHIUDI = '''
on run argv
    set {parola} to argv
    tell application "Safari"
        if (count of windows) is 0 then return "0"
        set w to front window
        if parola is "" then
            set t to current tab of w
        else
            set u0 to URL of current tab of w
            if u0 is not missing value and ((u0 contains parola) or ((name of current tab of w) contains parola)) then
                if u0 starts with "http://127.0.0.1:18770/" then return "voce"
                close current tab of w
                return "1"
            end if
            set trovate to {}
            repeat with t2 in tabs of w
                set u to URL of t2
                if u is not missing value and ((u contains parola) or ((name of t2) contains parola)) then set end of trovate to t2
            end repeat
            if (count of trovate) is 0 then return "0"
            set t to item -1 of trovate
        end if
        if URL of t starts with "http://127.0.0.1:18770/" then return "voce"
        close t
        return "1"
    end tell
end run'''


def chiudi_scheda(nome):
    """Chiude la scheda attiva o l'ultima che nomina il sito. Mai la scheda Voce."""
    parola = ""
    if nome:
        n = re.sub(r"\s+", " ", nome.casefold().strip())
        parola = SITI.get(n, "").split("/")[2].replace("www.", "") if n in SITI else n.replace(" ", "")
    try:
        r = subprocess.check_output(["/usr/bin/osascript", "-e", CHIUDI, "--", parola], timeout=3, text=True).strip()
        if r == "1":
            return {"gestita": True, "azione": "chiudi"}
        return {"gestita": r == "voce", "avviso": "La scheda Voce non si chiude." if r == "voce" else ""}
    except (OSError, subprocess.SubprocessError):
        return {"gestita": False}


def musica(comando):
    c = comando.casefold()
    c = {"avanti":"prossima", "salta":"prossima", "successiva":"prossima", "indietro":"precedente"}.get(c, c)
    verbo = ("pause" if c in ("pausa", "stop alla musica", "ferma la musica") else
             "play" if c in ("play", "riprendi", "fai partire la musica") else
             "previous track" if c in ("precedente", "indietro", "canzone precedente") else "next track")
    script = f'''
        if application "Spotify" is running then
            tell application "Spotify" to {verbo}
            return "spotify"
        end if
        tell application "Music" to {verbo}
        return "musica"'''
    try:
        subprocess.run(["/usr/bin/osascript", "-e", script], check=True, capture_output=True, timeout=4)
        return {"gestita": True, "azione": "musica"}
    except (OSError, subprocess.SubprocessError):
        return {"gestita": True, "avviso": "La musica non risponde."}


def volume(verso, livello, muto):
    if muto:
        script = "set volume output muted true"
    elif livello is not None:
        script = f"set volume output volume {max(0, min(100, int(livello)))} without output muted"
    else:
        passo = 12 if verso.casefold() == "alza" else -12
        script = ("set v to output volume of (get volume settings)\n"
                  f"set volume output volume (v + ({passo})) without output muted")
    try:
        subprocess.run(["/usr/bin/osascript", "-e", script], check=True, capture_output=True, timeout=3)
        return {"gestita": True, "azione": "volume"}
    except (OSError, subprocess.SubprocessError):
        return {"gestita": True, "avviso": "Volume non cambiato."}


def apri_app(bundle):
    subprocess.run(["/usr/bin/open", "-b", bundle], check=True, timeout=3, capture_output=True)
    if bundle.startswith("com.readdle.") or bundle == "com.apple.MobileSMS":  # fuori dal manifest di mani: solo davanti, senza verifica Cua
        subprocess.run(["/usr/bin/osascript", "-e", f'tell application id "{bundle}" to activate'],
                       check=True, timeout=3, capture_output=True)
        return
    if bundle == "com.apple.Safari":
        # La scheda con il microfono non può essere la destinazione dei comandi successivi.
        subprocess.run(["/usr/bin/osascript", "-e", '''
            tell application "Safari"
                if (count of windows) is 0 then
                    make new document
                else if URL of current tab of front window starts with "http://127.0.0.1:18770/" then
                    -- mai una finestra nuova: si passa a un'altra scheda della finestra principale
                    set w to front window
                    if (count of tabs of w) > 1 then
                        set i to (index of current tab of w) - 1
                        if i < 1 then set i to 2
                        set current tab of w to tab i of w
                    else
                        tell w to set current tab to (make new tab at end of tabs)
                    end if
                end if
                activate
            end tell'''], check=True, capture_output=True, timeout=3)
    if not mostra(app=bundle):
        raise OSError("Finestra non visibile")
# Il testo entra come dato, mai come sorgente. Nessun tasto sulla finestra in primo piano.
SCRIPT = """
on run argv
    set {ident, precedente, contenuto} to argv
    tell application "Notes"
        if not frontmost then error "focus"
        if ident is "" then
            set cartella to default folder of default account
            if shared of cartella then error "shared"
            set bozza to make new note at cartella with properties {body:contenuto}
            set ident to id of bozza
            show bozza
        else
            set corrente to selection
            if (count of corrente) is not 1 then error "selection"
            if id of item 1 of corrente is not ident then error "changed"
            set bozza to note id ident
            if shared of bozza or password protected of bozza then error "shared"
            if (count of attachments of bozza) is not 0 then error "attachment"
            considering case
                if body of bozza is not precedente then error "edited"
            end considering
            set body of bozza to contenuto
        end if
        return ident & linefeed & (body of bozza) & linefeed & "<<<VOCE>>>" & (plaintext of bozza)
    end tell
end run
"""


def scrivi(ident, precedente, testo):
    corpo = "<div>" + html.escape(testo).replace("\n", "<br>") + "</div>"
    r = subprocess.run(["/usr/bin/osascript", "-e", SCRIPT, "--", ident, precedente, corpo],
                       timeout=4, check=True, capture_output=True, text=True)
    nuovo_id, _, resto = r.stdout.partition("\n")
    salvato, separatore, verifica = resto.rpartition("\n<<<VOCE>>>")
    if not nuovo_id or not separatore or verifica.split() != testo.split():
        raise ValueError("verifica")
    return nuovo_id, salvato


@dataclass
class Dettatura:
    aperta: bool = False
    ultima: str = ""
    ident: str = ""
    corpo: str = ""
    scritto: str = ""
    finita: bool = False
    errore: str = ""
    anticipo: "tuple | None" = None  # (comando, esito) della prima clausola, partita su un parziale

    def applica(self, frase, fine, pausa=False):
        if self.finita:
            return {"gestita": True, "avviso": self.errore}
        self.finita = fine
        frase = frase.strip()
        semplice = CORTESE.sub("", frase)
        if self.anticipo:
            if not fine:
                return {"gestita": False}
            comando, esito = self.anticipo
            taglio = prima_clausola(frase)
            if not taglio and anticipabile(frase):
                return esito  # la frase era tutta lì: è già fatta, non si ripete
            # Il resto lo decide chi chiama. Se la lettura finale non comincia più con quel comando, Claude lo sa e rimedia.
            return {"gestita": False, "anticipo": {"testo": comando, **esito}, "resto": taglio[1] if taglio else ""}
        if ANTICIPO and not fine and not self.aperta and not self.ident and not NEGA.search(frase):
            taglio = prima_clausola(frase)
            comando = taglio[0] if taglio else frase if pausa and any(r.fullmatch(semplice) for r in IN_PAUSA) else ""
            if comando:
                esito = Dettatura().applica(comando, True)  # le stesse regole e verifiche della frase finita
                if esito.get("gestita"):
                    self.anticipo = (comando, esito)
                    return {"gestita": False, "partita": esito.get("azione") or "ferma",
                            "bersaglio": CORTESE.sub("", comando).strip(" .,!?")}
        if fine and not self.aperta and IN_CIMA.fullmatch(semplice):
            return scorri_safari(direzione="up", quanti=FINO_IN_FONDO)
        if fine and not self.aperta and (s := SCROLL.fullmatch(semplice)):
            direzione = "up" if (s[1] or "").lower() in ("su", "alto") else "down"
            quanti = 5 if re.search("piano|lentamente", semplice, re.I) else 15 if re.search("veloc", semplice, re.I) else 10
            return scorri_safari(direzione=direzione, quanti=quanti)
        if fine and not self.aperta and "safari" in semplice.lower() and NUOVA_SCHEDA.fullmatch(semplice):
            try:
                subprocess.run(["/usr/bin/osascript", "-e", '''
                    tell application "Safari"
                        if (count of windows) is 0 then
                            make new document
                        else
                            tell front window to set current tab to (make new tab at end of tabs)
                        end if
                        activate
                    end tell'''], check=True, capture_output=True, timeout=3)
                return {"gestita": True, "azione":"scheda"}
            except (OSError, subprocess.SubprocessError):
                return {"gestita": True, "avviso":"Non posso verificare la nuova scheda."}
        if fine and not self.aperta and (x := VAI_SCHEDA.fullmatch(semplice)):
            esito = vai_scheda(x[1], x[2] is not None)
            if esito.get("gestita"):
                return esito
        if fine and not self.aperta and (s := VAI_SITO.fullmatch(semplice)):
            return vai_sito(s[1])
        if fine and not self.aperta and (c := CHIUDI_SCHEDA.fullmatch(semplice)):
            esito = chiudi_scheda(c[1])
            if esito.get("gestita"):
                return esito
        if fine and not self.aperta and (m := MUSICA.fullmatch(semplice)):
            return musica(m[1] or m[2])
        if fine and not self.aperta and (v := VOLUME.fullmatch(semplice)):
            return volume(v[1] or "", v[2], bool(v[3]))
        app =APP.fullmatch(semplice) if fine and not self.aperta else None
        if app:
            try:
                apri_app(APP_ID[app[1].casefold()])
                return {"gestita": True, "azione": app[1].lower()}
            except (OSError, ValueError, subprocess.SubprocessError):
                return {"gestita": False}
        comando = APRI.match(frase)
        if not comando or STOP.search(frase):
            if self.ident:
                self.finita = True
                self.errore = "Dettatura interrotta. Controlla la bozza in Note."
                return {"gestita": True, "avviso": self.errore}
            if comando and STOP.search(frase):
                self.finita = True
                return {"gestita": True}
            return {"gestita": False}
        resto = frase[comando.end():].lstrip(" ,.:;!—-")
        if not semplice[comando.end():].strip(" ,.:;!?—-"):
            resto = ""
        dettato = SCRIVI.match(resto)
        if resto and not dettato and not self.ident:
            self.ultima = ""
            return {"gestita": False}
        try:
            if not self.aperta:
                apri_app("com.apple.Notes")
                self.aperta = True
            testo = resto[dettato.end():].lstrip(" ,.:;—-") if dettato else ""
            testo = NUOVA.sub("", testo)
            if not testo or ALTRO.match(testo):
                if self.ident and fine:
                    raise ValueError("dettato cambiato")
                self.ultima = ""
                return {"gestita": not resto, "azione": "note" if not resto else None}
            # Due letture concordi. Tieni indietro l'ultima parola ancora in formazione.
            parole = testo.split()
            stabili = []
            for prima, ora in zip(self.ultima.split(), parole[:-1]):
                if prima.casefold().rstrip(".,!?") != ora.casefold().rstrip(".,!?"):
                    break
                stabili.append(ora)
            self.ultima = testo
            bozza = testo if fine else " ".join(stabili)
            if bozza and bozza != self.scritto and (fine or len(bozza) > len(self.scritto)):
                self.ident, self.corpo = scrivi(self.ident, self.corpo, bozza)
                self.scritto = bozza
            return {"gestita": True, "scritta": bool(self.ident)}
        except (OSError, ValueError, subprocess.SubprocessError):
            self.finita = True
            self.errore = "Dettatura ferma. Verifica Note prima di riprovare."
            return {"gestita": True, "avviso": self.errore}


_lock = threading.Lock()
_giri = {}


def aggiorna(chiave, testo, fine, pausa=False):
    with _lock:
        ora = time.monotonic()
        for k, (t, _) in list(_giri.items()):
            if ora - t > 120:
                del _giri[k]
        giro = _giri[chiave][1] if chiave in _giri else Dettatura()
        risultato = giro.applica(testo, fine, pausa)
        if giro.finita:
            giro.corpo = giro.ultima = giro.scritto = giro.ident = ""
            giro.anticipo = None
        _giri[chiave] = (ora, giro)
        return risultato
