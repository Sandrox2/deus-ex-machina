# Architettura di voce-mac

Il sistema mette insieme quattro capitoli, ognuno ottimizzabile da solo (vedi README):
`orecchie/`, `voce/`, `smistatore/`, `mani/`. `src/config.py` è condiviso.

## Flusso di una frase

```
microfono (Safari, pagina su 127.0.0.1:8770)
   |  VAD Silero nel browser: capisce inizio e fine frase (silenzio ~0,45 s)
   v
Parakeet MLX (voce_stt.py, 127.0.0.1:8771)
   |  parziali ogni ~0,4 s  -> /live/<id>/parziale
   |  frase intera          -> /live/<id>/fine  (+ seconda lettura Whisper se sospetta)
   v
regole fisse (note_live.py): apri app, siti, musica, volume, schede, dettatura in Note
   |  gestita? si -> eseguita sul Mac, la frase non va a Claude
   v no
smistatore (mac_veloce.py): Jev (TypeSafe) sceglie un'azione da un elenco chiuso;
   |  Gemini Flash Lite come riserva (SOLO_JEV = False)
   |  azione? si -> eseguita (osascript / cua-driver / deep link), la frase non va a Claude
   v no
POST /richiesta sull'MCP «voce» (8770) -> coda -> Claude Code legge con voce_ascolta
   v
Claude risponde con voce_rispondi -> /risposta (la pagina chiede) -> /tts_flusso
   |  ElevenLabs in streaming (PCM 24 kHz) -> Web Audio, parte al primo pezzo
   v
altoparlante (se l'utente parla sopra, la voce si ferma: barge-in)
```

Le azioni sul Mac passano da `osascript` (veloce, solo per ciò che AppleScript sa fare) o da Cua Driver
(`run_steps`, le «mani»: clic, tasti, menu, in qualsiasi app).

## Porte e processi

| Cosa | Dove | Chi lo avvia |
|---|---|---|
| Pagina, API per la pagina (`/sessione`, `/tts`, `/tts_flusso`, `/richiesta`, `/risposta`, `/coda`) e server MCP | 127.0.0.1:8770 | Claude Code, con `claude mcp add voce` |
| Trascrizione (`/stt`, `/live/...`, `/comando`, `/stato`) | 127.0.0.1:8771 | `voce_apri` (se non è già acceso) |
| Demone Cua Driver | `~/.cua-driver/mani.sock` | `src/mani/cua-mani` |

Tutto ascolta solo su 127.0.0.1. Le richieste POST con un `Origin` diverso dalla pagina vengono rifiutate.

## Latenze misurate (indicative, Apple Silicon)

| Passo | Tempo |
|---|---|
| Parakeet, una frase | 0,1-0,3 s |
| Jev (TypeSafe), scelta dell'azione | ~0,35-0,5 s |
| Gemini Flash Lite, scelta dell'azione | ~0,7-0,9 s |
| Notion, deep link `notion://` | < 0,1 s |
| ElevenLabs, primo audio in streaming | ~0,3 s |
| osascript, un'azione semplice | ~0,05-0,3 s |
| Cua Driver `run_steps` | ~0,5-1 s |
| Notion, ricerca Cmd+K | ~2-3 s |

Con i parziali ogni ~0,4 s lo smistatore può cominciare a decidere (`mac_veloce.anticipa`) mentre l'utente
sta ancora parlando: a fine frase la decisione è spesso già pronta.

## Sicurezza dei comandi

1. Il modello sceglie solo nomi da elenchi chiusi; gli indirizzi dei siti e gli id delle pagine stanno in config.
2. Il testo libero (ricerca Google, parola di una scheda) entra negli script come argomento, mai come codice.
3. La scheda Safari con il microfono non viene mai chiusa, ricaricata o navigata dai comandi.
4. Nel dubbio la frase va a Claude: ogni errore, lentezza o incertezza dello smistatore ripiega su di lui.
5. Il demone Cua Driver è «bounded»: solo gli strumenti e le app del manifest.

## Dati sul disco

`data/` (ignorata da git) contiene il registro dei tempi `voce_registro.jsonl` e il log `voce_stt.log`.
Il registro contiene le frasi riconosciute (troncate a 300 caratteri): è personale, non pubblicarlo.
