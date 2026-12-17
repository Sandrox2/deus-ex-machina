"""Trascrizione nel cloud, al posto di Parakeet o accanto: solo libreria standard.

«trascrizione» in config/config.json sceglie il motore delle lingue fissate (Italiano, English nel menu di Voce):
"locale" (Whisper sul Mac, il default), "elevenlabs", "openai" o "groq". "openai" e "groq" usano la stessa
interfaccia: «trascrizione_indirizzo» la punta a un altro servizio compatibile. «parole» (nomi e sigle) va al
servizio come vocabolario. Con la lingua automatica trascrive Parakeet; il cloud solo se Parakeet non c'è.
Al servizio scelto va l'audio di ogni frase finita: mai le parziali, mai le chiavi nel registro.
"""
import json
import uuid
import urllib.error
import urllib.request

import config

SERVIZI = {
    # Misurato il 17/12/2026: 0,5-0,6 s a frase corta; sulle frasi di una o due parole sbaglia meno di Parakeet.
    "elevenlabs": {"indirizzo": "https://api.elevenlabs.io/v1/speech-to-text", "chiave": "ELEVENLABS_API_KEY",
                   "modello": "scribe_v2"},
    "openai": {"indirizzo": "https://api.openai.com/v1/audio/transcriptions", "chiave": "OPENAI_API_KEY",
               "modello": "gpt-4o-mini-transcribe"},
    "groq": {"indirizzo": "https://api.groq.com/openai/v1/audio/transcriptions", "chiave": "GROQ_API_KEY",
             "modello": "whisper-large-v3-turbo"},
}
MAX_PAROLE = 100     # ElevenLabs: un termine per campo, senza virgole né simboli strani
MAX_PROMPT = 600     # OpenAI e Groq: un suggerimento di testo, oltre i 224 token Whisper lo taglia


class Errore(Exception):
    """Il servizio non ha risposto o ha rifiutato la richiesta: chi chiama può ripiegare su Parakeet."""


def servizio(cfg=None) -> "dict | None":
    """None se si trascrive in locale. Un nome sconosciuto è un errore di configurazione, non un ripiego silenzioso."""
    cfg = cfg if cfg is not None else config.CONFIG
    nome = str(cfg.get("trascrizione") or "locale").strip().lower()
    if nome == "locale":
        return None
    if nome not in SERVIZI:
        raise ValueError(f"trascrizione «{nome}» sconosciuta: usa locale, {', '.join(SERVIZI)}")
    s = dict(SERVIZI[nome], nome=nome)
    s["modello"] = cfg.get("trascrizione_modello") or s["modello"]
    s["indirizzo"] = cfg.get("trascrizione_indirizzo") or s["indirizzo"]
    s["chiave"] = cfg.get("trascrizione_chiave") or s["chiave"]
    return s


def _modulo(campi, wav: bytes) -> "tuple[bytes, str]":
    confine = uuid.uuid4().hex
    corpo = b"".join(f'--{confine}\r\nContent-Disposition: form-data; name="{n}"\r\n\r\n{v}\r\n'.encode()
                     for n, v in campi)
    corpo += (f'--{confine}\r\nContent-Disposition: form-data; name="file"; filename="frase.wav"\r\n'
              "Content-Type: audio/wav\r\n\r\n").encode() + wav + f"\r\n--{confine}--\r\n".encode()
    return corpo, f"multipart/form-data; boundary={confine}"


def vocabolario(parole) -> list:
    """Termini puliti: ElevenLabs rifiuta l'intera richiesta per un solo termine con caratteri che non accetta."""
    puliti = []
    for p in parole or []:
        p = " ".join(str(p).replace(",", " ").split())
        if p and len(p) <= 50 and p not in puliti:
            puliti.append(p)
    return puliti[:MAX_PAROLE]


def richiesta(s: dict, wav: bytes, parole, chiave: str, lingua: "str | None" = "it") -> urllib.request.Request:
    """lingua None: la riconosce il servizio. Altrimenti il codice di due lettere, «it» o «en»."""
    termini = vocabolario(parole)
    if s["nome"] == "elevenlabs":
        campi = [("model_id", s["modello"])] + ([("language_code", lingua)] if lingua else [])
        campi += [("tag_audio_events", "false")]
        campi += [("keyterms", p) for p in termini]
        intestazioni = {"xi-api-key": chiave}
    else:
        campi = [("model", s["modello"])] + ([("language", lingua)] if lingua else [])
        campi += [("response_format", "json"), ("temperature", "0")]
        suggerimento = ""
        for p in termini:
            if len(suggerimento) + len(p) + 2 > MAX_PROMPT:
                break
            suggerimento += (", " if suggerimento else "") + p
        if suggerimento:
            campi.append(("prompt", suggerimento))
        intestazioni = {"Authorization": f"Bearer {chiave}"}
    corpo, tipo = _modulo(campi, wav)
    return urllib.request.Request(s["indirizzo"], data=corpo, headers={**intestazioni, "Content-Type": tipo})


def trascrivi(s: dict, wav: bytes, parole=(), attesa: float = 6, lingua: "str | None" = "it") -> str:
    chiave = config.chiave(s["chiave"], obbligatoria=False)
    if not chiave:
        raise Errore(f"manca {s['chiave']}")
    try:
        with urllib.request.urlopen(richiesta(s, wav, parole, chiave, lingua), timeout=attesa) as r:
            return str(json.load(r).get("text") or "").strip()
    except urllib.error.HTTPError as ex:
        ex.close()
        raise Errore(f"HTTP {ex.code}") from None   # il corpo dell'errore può ripetere la richiesta: non si registra
    except (OSError, ValueError) as ex:
        raise Errore(type(ex).__name__) from None
