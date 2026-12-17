# voce-mac

Parla con Claude Code a voce, sul Mac, e comanda il Mac a voce.

1. **Orecchie locali.** Il microfono è in una pagina di Safari. Un rilevatore di voce (Silero VAD) capisce quando
   hai finito la frase e Parakeet (MLX, sul tuo Mac) la trascrive in circa un decimo di secondo. L'audio non esce dal Mac.
2. **Voce.** Le risposte di Claude Code sono lette da ElevenLabs in streaming, parola per parola. Se parli sopra, la voce si ferma.
3. **Comandi istantanei.** I comandi semplici («apri Note», «vai su YouTube», «pausa», «scorri») non passano da Claude:
   prima regole fisse, poi un router veloce (Jev di TypeSafe, con Gemini Flash Lite come riserva) sceglie un'azione
   da un elenco chiuso. Solo il resto arriva a Claude.
4. **Mani.** Per usare le app del Mac (clic, tasti, menu) Claude usa Cua Driver, in un demone limitato da un manifest.

Flusso completo, porte e latenze: [docs/ARCHITETTURA.md](docs/ARCHITETTURA.md).

## Requisiti

1. macOS su Apple Silicon (Parakeet gira con MLX).
2. [Claude Code](https://claude.com/claude-code).
3. [uv](https://docs.astral.sh/uv/) (gli script si avviano con `uv run --script`, le dipendenze si risolvono da sole).
4. [Cua Driver](https://github.com/trycua) installato in `/Applications/CuaDriver.app` (le mani).
5. Chiavi API: ElevenLabs (voce), Gemini (riserva del router e della voce), TypeSafe (Jev, il router principale).
6. Facoltativo: `whisper-cli` (Homebrew) e un modello ggml per la seconda lettura delle frasi dubbie.

## Installazione

1. Clona il progetto, per esempio in `~/voce-mac`.
2. Chiavi: copia `config/env.example` in `~/.config/voce-mac/.env` e compila i tre valori
   (`ELEVENLABS_API_KEY`, `GEMINI_LIVE_API_KEY`, `TYPESAFE_API_KEY`). In alternativa mettile nell'ambiente, oppure
   indica un altro file con `VOCE_ENV_FILE`. Il file non va mai in git.
3. Impostazioni personali: copia `config/config.example.json` in `config/config.json` (ignorato da git) e cambia
   nome, voce ElevenLabs, siti che vuoi aprire a voce, pagine di Notion. Senza il file valgono i default.
4. Mani: copia `config/manifest-mani.example.yaml` in `~/.cua-driver/manifest-mani.yaml` e tieni solo le app che vuoi
   far toccare a Claude. Il wrapper `src/mani/cua-mani` avvia il demone limitato e fa da server MCP (`cua-mani mcp|on|off|stato`);
   mettilo nel PATH e registralo: `claude mcp add mani -s user -- cua-mani mcp`.
5. Voce: `claude mcp add voce -s user -- uv run --script ~/voce-mac/src/voce/voce_mcp.py`
   (adatta il percorso). Se servono, le chiavi si passano anche con `-e NOME=valore`.
6. Skill: copia `skills/voce` e `skills/mani` in `~/.claude/skills/`. Nel front matter di `skills/voce/SKILL.md`
   ci sono i hook che tengono la finestra giusta davanti: correggi il percorso di `voce_focus.py` se hai clonato altrove.
7. Permessi del Mac: microfono per Safari, Accessibilità e Registrazione schermo per Cua Driver.
8. In una sessione di Claude Code dì «parliamo a voce»: Claude chiama `voce_apri`, si apre la pagina, premi **Parla**.

Cartelle: `data/` (registro dei tempi e log, ignorata da git) viene creata da sola. `VOCE_DATA` e `VOCE_CONFIG` permettono di cambiare posto.

## Come parlano i pezzi

1. **8770**: il server MCP «voce» serve la pagina (`voce_mcp.html`) e le sue API: coda delle frasi per Claude,
   risposte da dire, sintesi vocale. Gira dentro la sessione di Claude Code, solo su 127.0.0.1.
2. **8771**: `voce_stt.py` trascrive e prova i comandi veloci. `voce_apri` lo avvia se non è già acceso.
3. **Router**: `note_live.py` (regole fisse) e `mac_veloce.py` (Jev e Gemini) vivono dentro `voce_stt.py`.
   Se un comando è gestito, la frase non arriva a Claude. Se il router non è sicuro, o va in errore, decide Claude.
4. **Mani**: osascript per le azioni semplici, `cua-driver` per clic e tasti.

## I capitoli

Ogni capitolo sta in una cartella di `src/` e si può migliorare senza toccare gli altri. I moduli si importano
per nome (ogni file aggiunge da solo le cartelle dei capitoli a `sys.path`), quindi funzionano anche come script `uv run --script`.

### orecchie/ (riconoscimento vocale)

File: `src/orecchie/voce_stt.py`; il rilevatore di voce sta nella pagina (`src/voce/voce_mcp.html`).
Modello: Parakeet TDT 0.6b v3 su MLX. Un solo thread carica il modello e trascrive (MLX lega i suoi stream al thread).

**Trascrizione in diretta** (mentre parli). La pagina manda l'audio accumulato a `/live/<id>/parziale` ogni circa 0,4 s
(6400 campioni a 16 kHz). Serve a due cose: la dettatura in Note (che scrive solo le parole stabili in due letture
concordi) e per far partire il router in anticipo (`mac_veloce.anticipa`), così a fine frase la decisione è già pronta.
Leve:

1. intervallo dei parziali: `d.prossimo = d.n + 6400` nella pagina (meno campioni = più reattivo, più carico);
2. quando smettere di ritrascrivere una conversazione normale: `d.n > 32000` (circa 2 s) e la parola «apri»;
3. numero minimo di parole per anticipare il router: 2, in `anticipa`;
4. frame di attacco tenuti prima dell'inizio frase: 8, in `ascoltoLive`.

**Trascrizione finale** (a fine frase, `/live/<id>/fine`). Parakeet rilegge tutta la frase, poi:

1. `riascolta`: se il testo contiene parole tipiche di errori (regex `INCERTO`: inglese o portoghese comparsi per sbaglio),
   la frase è più corta di 8 s ed esiste il modello Whisper, `whisper-cli` rifà la lettura in italiano (timeout 5 s);
   altrimenti resta Parakeet. Le sigle dette a lettere (per esempio VPN) si correggono lì, con una regex;
2. le regole fisse (`note_live`) e poi il router (`mac_veloce`);
3. il tempo totale finisce in `data/voce_registro.jsonl` (evento `stt_live`).

Leve della fine frase:

1. silenzio che chiude la frase: `redemptionMs: 450` (più basso = più veloce ma tagli le pause);
2. soglie di voce: `positiveSpeechThreshold` 0,5 e `negativeSpeechThreshold` 0,35, più alte (0,8 e 0,6) mentre parla Claude per evitare l'eco;
3. `minSpeechMs: 200` e `preSpeechPadMs: 250` contro i rumori brevi;
4. scelta del modello: `from_pretrained("mlx-community/parakeet-tdt-0.6b-v3")` in `carica()` (multilingue; altri modelli Parakeet MLX si cambiano lì);
5. elenco `INCERTO` e `WHISPER` per la seconda lettura, che si può spegnere togliendo il modello.

### voce/ (la voce di Claude e il server MCP)

File: `src/voce/voce_mcp.py` (server MCP, strumenti `voce_apri`, `voce_ascolta`, `voce_rispondi`) e `src/voce/voce_mcp.html` (la pagina).
La pagina chiede le risposte a `/risposta` e le legge da `/tts_flusso`: ElevenLabs in PCM a 24 kHz, suonato con Web Audio
mentre arriva. Se ElevenLabs fallisce: Gemini TTS, poi la voce del Mac (`say`).
Leve:

1. latenza: `optimize_streaming_latency=4` in `apri_flusso`, modello `elevenlabs_model_id` (default `eleven_flash_v2_5`, il più veloce);
2. voce e carattere: `elevenlabs_voice_id` in config; `stability`, `similarity_boost`, `style` e `speed` (1,15) in `apri_flusso`;
3. quanto si dice: il testo delle istruzioni MCP (al massimo tre frasi) e la skill `voce`, che decide lo stile del parlato;
4. barge-in: `soglie()` e `eco()` nella pagina (quando la tua voce ferma la sua, e quali frasi sono eco);
5. `soloRicevuta`: le conferme tipo «fatto» non vengono lette.

### smistatore/ (router veloce)

File: `src/smistatore/mac_veloce.py`. Una frase che le regole fisse non prendono arriva qui. Jev (TypeSafe) risponde a
quattro domande a scelta chiusa (azione, app, sito, pagina Notion) con un punteggio di confidenza; Gemini Flash Lite (schema JSON) fa lo stesso
con un elenco di azioni e può combinare fino a tre passi. Nel dubbio: «nessuna», e decide Claude.
Leve:

1. `SOGLIA_JEV` (0,8 per chiudere; 0,65 per aprire e spostarsi: sbagliare costa poco);
2. `SOLO_JEV`: True = niente Gemini (default); False = Jev e Gemini partono insieme, vince Jev se è sicuro;
3. `MODELLO` di Gemini e il timeout (2,5 s); timeout di Jev 1,5 s;
4. `AZIONI` e i testi dei criteri (`CONTESTO`, `ISTRUZIONI`): nuove azioni si aggiungono all'elenco e a `esegui`;
5. config: `siti`, `notion_pagine`, `sinonimi_pagine` (come dici a voce una pagina) migliorano molto il riconoscimento dei nomi.

### mani/ (azioni sul Mac)

File: `src/mani/note_live.py` (regole fisse e dettatura in Note), `src/mani/voce_focus.py` (hook che tiene davanti la
finestra giusta e ferma i gesti se hai parlato), `src/mani/cua-mani` (avvio del demone Cua Driver).
Le regole fisse sono regex su frasi intere: app, siti, schede di Safari, musica, volume, scorrimento, nuova nota.

**Velocità dei gesti** (misure indicative):

1. `osascript`: circa 0,05-0,3 s. È la strada più rapida, ma solo per ciò che AppleScript espone (Safari, Note, Musica, volume, aprire app);
2. `cua-driver run_steps`: circa 0,5-1 s per un gruppo di passi. `delivery_mode="foreground"` porta la finestra davanti e simula l'input vero
   (affidabile, più lento, ruba il focus); `background` non disturba ma non tutte le app lo accettano;
3. Notion: il deep link `notion://www.notion.so/<id>` è istantaneo (sotto 0,1 s) ma serve l'id della pagina (in config);
   la ricerca con Cmd+K, scrittura del titolo e Invio costa circa 2-3 s perché i risultati arrivano dal server di Notion;
4. verificare dopo ogni gesto (finestra davanti, titolo) è la parte che costa di più dopo il gesto stesso.

**Cosa ottimizzare dopo:** più pagine Notion e app come deep link; frasi composte con più passi senza pause (`time.sleep(0.7)` tra i passi in `prova`);
raggruppare i passi nello stesso `run_steps`; passare da `foreground` a `background` dove l'app lo permette; sostituire le regex con il router
dove la frase varia molto; riusare finestra e sessione già identificate invece di rielencarle.

## Privacy

1. **L'audio resta sul Mac.** Microfono, VAD e Parakeet girano in locale; l'audio non viene inviato a nessuno.
2. **Il testo che Claude dice** va a ElevenLabs per la sintesi (e a Google se ricade su Gemini TTS). Non farti leggere dati sensibili.
3. **Il testo dei comandi** che le regole fisse non gestiscono va a TypeSafe (Jev) per la scelta dell'azione e, se attivi Gemini, a Google.
   Insieme alla frase viaggia il nome dell'app in primo piano.
4. Quello che dici a Claude segue le regole del tuo account Claude Code.
5. Il registro `data/voce_registro.jsonl` contiene le frasi riconosciute: resta sul disco, ignorato da git. Cancellalo quando vuoi.
6. Le chiavi non stanno mai nel codice: ambiente o file `.env` fuori dal progetto.

## Note

Le pagine HTML caricano `onnxruntime-web` e `vad-web` da jsDelivr (CDN) per il rilevatore di voce.
Licenza: da scegliere.
