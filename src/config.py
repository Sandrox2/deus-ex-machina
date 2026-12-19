"""Configurazione e chiavi di Deus ex Machina, solo libreria standard.

Chiavi API: prima dall'ambiente (os.environ), poi dal file indicato da VOCE_ENV_FILE
(default ~/.config/deus-ex-machina/.env, righe NOME=valore, «export» facoltativo).
Impostazioni personali: config/config.json (ignorato da git; modello in config/config.example.json),
oppure il file indicato da VOCE_CONFIG. Mancando il file valgono i valori di default qui sotto.
"""
import json
import os
from pathlib import Path

RADICE = Path(__file__).resolve().parent.parent
DATI = Path(os.environ.get("VOCE_DATA") or RADICE / "data")  # registro e log: cartella ignorata da git
FILE_ENV = Path(os.environ.get("VOCE_ENV_FILE") or Path.home() / ".config/deus-ex-machina/.env").expanduser()
FILE_CONFIG = Path(os.environ.get("VOCE_CONFIG") or RADICE / "config/config.json").expanduser()

DEFAULT = {
    "nome_utente": "l'utente",
    "elevenlabs_voice_id": "nPczCjzI2devNBz1zQrb",  # voce ElevenLabs di default: cambiarla in config.json
    "elevenlabs_model_id": "eleven_flash_v2_5",
    "whisper_modello": "~/Library/Application Support/ru.starmel.OpenSuperWhisper/whisper-models/ggml-large-v3-turbo.bin",
    # Solo siti pubblici: gli indirizzi si scelgono qui, dal parlato arriva soltanto il nome.
    "siti": {
        "youtube": "https://www.youtube.com/", "you tube": "https://www.youtube.com/",
        "x": "https://x.com/", "ics": "https://x.com/", "twitter": "https://x.com/",
        "linkedin": "https://www.linkedin.com/feed/", "gmail": "https://mail.google.com/",
        "drive": "https://drive.google.com/", "google drive": "https://drive.google.com/",
        "calendar": "https://calendar.google.com/", "google calendar": "https://calendar.google.com/",
        "linear": "https://linear.app/",
        "claude": "https://claude.ai/", "chatgpt": "https://chatgpt.com/", "chat gpt": "https://chatgpt.com/",
        "google": "https://www.google.com/", "amazon": "https://www.amazon.it/",
        "github": "https://github.com/",
        "utilizzo di claude": "https://claude.ai/settings/usage", "uso di claude": "https://claude.ai/settings/usage",
    },
    "parole": [],            # nomi propri e sigle che dici spesso: il servizio cloud li riceve tutti, Whisper i primi
    "lingua": "auto",          # "auto" (Parakeet, 0,1 s), "it" o "en" (lingua fissata, circa 0,5 s); si cambia dal menu di Voce
    "trascrizione": "locale",  # motore delle lingue fissate: "locale" (Whisper) o "elevenlabs", "openai", "groq" (ears/cloud.py)
    "parakeet": True,          # false: niente Parakeet né MLX, anche «auto» passa dal motore qui sopra
    "seconda_lettura": True,   # con «auto» Whisper rilegge le frasi corte: meno errori, mezzo secondo in più
    "anticipo": True,          # «Apri YouTube e…»: il primo comando parte mentre si dice il resto; false lo spegne
    "notion_pagine": {},     # titolo della pagina -> id di 32 caratteri (aperta con notion://)
    "sinonimi_pagine": {},   # titolo della pagina -> come la si chiama a voce (aiuta Jev e Gemini)
}


def _carica() -> dict:
    cfg = json.loads(json.dumps(DEFAULT))
    if FILE_CONFIG.is_file():
        mio = json.loads(FILE_CONFIG.read_text(encoding="utf-8"))
        for k, v in mio.items():
            if k.startswith("_"):
                continue
            if k == "siti" and isinstance(v, dict):
                cfg["siti"].update(v)  # i siti personali si aggiungono a quelli pubblici
            else:
                cfg[k] = v
    return cfg


CONFIG = _carica()
NOME = CONFIG["nome_utente"]


def chiave(nome: str, obbligatoria: bool = True) -> "str | None":
    """Chiave API da os.environ o dal file env; mai stampata né registrata."""
    if os.environ.get(nome):
        return os.environ[nome].strip()
    try:
        for riga in FILE_ENV.read_text().splitlines():
            riga = riga.strip().removeprefix("export ")
            if riga.startswith(nome + "="):
                return riga.split("=", 1)[1].strip().strip('"').strip("'")
    except OSError:
        pass
    if obbligatoria:
        raise RuntimeError(f"Manca {nome}: mettila nell'ambiente o in {FILE_ENV}")
    return None
