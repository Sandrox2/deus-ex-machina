# Notion

Usa l'app in **sola lettura** (scrivere su Notion resta con l'ok dell'utente). È Electron: l'albero si legge bene (barra laterale, risultati, pagine), ma **il clic AX sui risultati della ricerca e sui link non apre niente**. Strada veloce, provata:
1. **Aprire una pagina nota (la via più veloce, istantanea):** `open "notion://www.notion.so/<id>"` dal terminale. Gli id delle pagine principali sono in `notion_pagine` di `config/config.json` (letto da `src/router/mac_veloce.py`); un id nuovo si trova con l'API Notion (ricerca per titolo, se la pagina è condivisa con il bot) oppure aprendo la pagina e premendo `cmd+l` (Copia link) e leggendo gli appunti, rimettendo dopo quelli di prima. Doppia strada: l'MCP Notion per trovare e leggere, l'app per mostrare.
2. **Cercare e aprire:** `run_steps` con `hotkey cmd+k`, poi `type_text` con il titolo (i titoli sono spesso in inglese), attesa di circa 1 s per i risultati, poi `press_key return`: apre il primo risultato. Circa 2-3 s in tutto. Verifica dal titolo della finestra («Progetti | Mostra tutto | …»).
3. **Indietro / avanti:** `cmd+[` e `cmd+]`.
4. **Leggere una pagina o un database:** `get_window_state` senza immagine: il contenuto della pagina sta in un `AXTextArea` grande; le righe di un database si vedono meglio nello screenshot. Per dati da riportare o analizzare preferisci l'MCP Notion se disponibile.
5. **Clic su un elemento che non si apre con AX:** clic a coordinate `x,y` (con `delivery_mode="foreground"`): pixel dello screenshot appena restituito, come dice la regola sulle coordinate qui sopra.
6. «Apri su Notion X» è diretto per un titolo configurato e univoco. Se la richiesta arriva a Claude verifica prima la pagina attiva.
