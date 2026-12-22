"""Quale lettura di una frase vale: Parakeet o la seconda lettura di Whisper in italiano. Solo libreria standard.

Parakeet è veloce e sceglie la lingua da solo: sulle frasi lunghe la indovina, su quelle di un paio di secondi no
(«Fai il login» diventa «File login», «Sì» diventa «See», «SPID» diventa «Speed»). Whisper con la lingua fissata
non ha questo problema, ma su rumore e silenzio inventa frasi di cortesia: per questo si interroga soltanto
quando Parakeet ha sentito delle parole, e una frase inventata vale solo se Parakeet ha sentito lo stesso.
"""
import difflib
import re
import unicodedata

BREVE = 4.0   # secondi: fin qui la lingua scelta da Parakeet non è affidabile, si rilegge sempre
LUNGA = 8.0   # oltre la seconda lettura costa troppo e Parakeet ha abbastanza contesto

# Segni di una lingua sbagliata in una frase più lunga di BREVE.
INCERTO = re.compile(r"\b(?:well|the|pretty|you|up is|screen|scream|counter|place of|please|file you|open|write|i'm|"
                     r"it's|what|with|yeah|bye|abre|essa|fácil|obrigado|você|gracias|por favor)\b|[ãõñ¿¡]", re.I)
RIEMPITIVI = {"m", "mm", "mmm", "mh", "mhm", "hm", "hmm", "um", "uh", "uhm", "ehm", "em", "eh", "ah", "oh"}
# Frasi che Whisper scrive quando non c'è niente da sentire.
INVENTATE = {"grazie", "grazie a tutti", "grazie mille", "grazie per l attenzione", "grazie per la visione",
             "grazie per l ascolto", "ciao", "ciao a tutti", "a presto", "alla prossima", "buona visione",
             "iscrivetevi al canale", "amara org"}


def norma(testo: str) -> str:
    return " ".join(re.sub(r"[^\w\s]", " ", testo.casefold()).split())


def correggi(testo: str, mappa: dict) -> str:
    """La frase intera, se è fra le correzioni dell'utente ({"sentito": "voluto"}), diventa quella voluta."""
    return {norma(k): v for k, v in mappa.items() if norma(k) and isinstance(v, str)}.get(norma(testo), testo)


def altro_alfabeto(testo: str) -> bool:
    """«Спін» per «SPID»: lettere che in italiano non esistono."""
    return any(c.isalpha() and "LATIN" not in unicodedata.name(c, "") for c in testo)


def riempitivo(testo: str) -> bool:
    """Solo versi («Mm mm», «Ehm»): non è una frase, non deve interrompere né arrivare a Claude."""
    parole = norma(testo).split()
    return bool(parole) and all(p in RIEMPITIVI for p in parole)


def serve_seconda(testo: str, secondi: float, sicura: bool = False) -> bool:
    """sicura: Parakeet ha già scritto un comando delle regole fisse, non c'è niente da ricontrollare."""
    if not testo.strip() or sicura or secondi > LUNGA:
        return False
    return secondi <= BREVE or bool(INCERTO.search(testo)) or altro_alfabeto(testo)


def scegli(parakeet: str, whisper: "str | None") -> str:
    italiano = (whisper or "").strip()
    if not italiano or italiano.startswith(("[", "(", "*")) or altro_alfabeto(italiano):
        return parakeet
    detta, sentita = norma(italiano), norma(parakeet)
    # Una lettera sola («e», «C») non è una frase: Whisper la scrive quando non capisce, e «No» diventava «e».
    if len(detta.replace(" ", "")) <= 1 < len(sentita.replace(" ", "")):
        return parakeet
    # Whisper scrive inglese anche con l'italiano fissato («Vai» → «Bye»): in quel caso vale Parakeet, se è italiano.
    if INCERTO.search(italiano) and not INCERTO.search(parakeet):
        return parakeet
    if detta in INVENTATE or detta.startswith("sottotitoli"):
        if difflib.SequenceMatcher(None, detta, sentita).ratio() < 0.5:
            return parakeet
    return italiano
