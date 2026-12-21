# Mani sui siti web: portali con login in Safari

Riferimento della skill `mani`, da leggere prima di lavorare su un sito. Provato su un portale gestionale con login a più fattori e tabelle caricate dopo una ricerca. Qui sta il metodo. La mappa di un sito preciso (percorsi del menu, nomi dei campi, dati trovati) resta nelle note dell'utente, fuori da questa skill e dal repository.

## Metodo

1. **Aprire la pagina senza rubare il focus**: `open -g -a Safari "<url>"` dal terminale apre una scheda nella finestra principale e lascia davanti l'app che l'utente sta usando. Se l'utente vuole vederla `open -a`, senza `-g`: la scheda va davanti subito. Poi `list_windows` con `app:"Safari"` e `on_screen_only:true` per `pid` e `window_id`. Le finestre di Safari con titolo vuoto non si leggono (`ax_unresolved`): non cercare lì.
2. **Una scheda sola e propria.** Si lavora nella scheda aperta per il compito; mai Cmd+N, mai la scheda della voce o quelle dell'utente. Non si chiude a metà (un modulo si perde), si chiude a fine lavoro. Un solo agente alla volta sul browser.
3. **Il login lo fa l'utente**: portare la pagina al pulsante di accesso, premerlo, fermarsi e dire quale metodo è aperto. Mai credenziali, codici o PIN al posto suo. Se compare un captcha o una verifica insolita ci si ferma e si dice.
4. **Chi è loggato**: quando dice «fatto» rileggere la testata. Nome e organizzazione dicono con quale profilo si opera. Un profilo sbagliato ferma il lavoro lì.
5. **Leggere stretto.** `get_window_state` con `query` sulle parole che dicono dove si è (per esempio `Accedi|Esci`). Per il testo di una pagina `query:"AXStaticText|AXHeading"`, una riga per frase: circa un decimo di `tree_format:"elements"`, che serve solo quando occorrono frame e azioni. `query:"AXHeading"` per i titoli di un elenco, `query:"AXRadioButton"` per le schede. In una tabella di otto righe una lettura piena sono circa cento elementi: prima uno screenshot a 900 px per orientarsi, la lettura piena solo quando serve il dato.
6. **Poche chiamate, ognuna piena.** Il tempo lo fa il numero di giri. `run_steps` con tutti i passi già noti e un solo `observe` alla fine, mai una lettura dopo ogni clic.
7. **Agire per nome**: passi `{role, name}` (`{"click":{"role":"textfield","name":"<etichetta>"}}`, poi `set_value` o `type_text` con `literal:true`, poi `{"click":{"role":"button","name":"<nome>"}}`). I token `s…:N` valgono solo per la lettura che li ha prodotti e si perdono a ogni cambio di pagina.
8. **La finestra si indica con `pid` e `window_id`.** `window:"<titolo>"` va bene solo per il primo passo: il titolo cambia a ogni navigazione e il passo dopo non la trova più.
9. **Aspettare un testo che solo la pagina nuova contiene**: `wait_for` con `text`, e `gone:true` per un messaggio che deve sparire. Mai pause fisse. Una parola presente anche nel menu passa subito e fotografa la pagina ancora in caricamento: meglio una frase del titolo d'arrivo, o il titolo della finestra dopo «Caricamento in corso».
10. **Scorrere**: `scroll` con `by:"page"` e `amount:1`, una schermata alla volta, poi uno screenshot. Se il cursore della pagina è dentro un campo di testo le frecce e la rotella a righe non muovono niente: dopo aver scritto si preme `return` e si scorre per pagina.
11. **Checkpoint.** Su un portale con moduli si salva dopo ogni sezione (il tasto di salvataggio in bozza è un passo normale) e lo stato di ciò che è compilato si scrive subito in un file del lavoro: una sessione scaduta non perde niente.
12. **L'ultimo passo irreversibile non entra mai in `steps`.** Invio, pagamento, pubblicazione, firma, ritiro, cancellazione, prenotazione: si compila tutto, ci si ferma un passo prima, si dice cosa sta per succedere e si aspetta l'ok esplicito. Il ponte di Mani ferma da solo i clic su elementi con quei nomi (vedi «Conferme» nella skill); un pulsante con un nome diverso o un clic a coordinate passano, quindi la regola resta.
13. **Siti delicati** (social, profili di persone): solo lettura, ritmo umano e irregolare, pochi passi per sessione, nessuna azione senza ok esplicito.
14. **Scaricamenti** in `~/Downloads`, con il nome vero.

## Insidie viste

1. Il banner dei cookie copre i pulsanti in basso: si chiude per primo.
2. Una lista vuota può esserlo solo perché la ricerca è obbligatoria: l'avviso compare dopo il clic, non prima.
3. Le tabelle tagliano i valori: una colonna stretta mostrava una cifra con uno zero in meno. Un dato che non torna si controlla nel dettaglio, mai dalla lista.
4. I campi disabilitati di un dettaglio non espongono il valore nell'albero: si leggono dallo screenshot, scorrendo.
5. Una riga di tabella senza azione `press`: si cerca nella riga il link o il pulsante che la apre. Il clic a coordinate sposta il cursore vero ed è l'ultima risorsa.

## Quale strumento

Se l'utente dice con quale strumento lavorare, si usa quello. Altrimenti:

1. **Mani su Safari** è la scelta di partenza: pagine dell'utente, già aperte o con login, da leggere o da usare con clic e campi. Davanti se la sta guardando, altrimenti in background.
2. **Browser di automazione** (jev-browser o quello configurato): solo se l'utente lo nomina, oppure per un modulo lungo o una lista da filtrare con una domanda, e lo si dice prima di partire. Un agente alla volta.
3. **Ricerca web senza login**: lo strumento di ricerca, nessuno dei due.
4. **Una pagina, uno strumento.** I login dell'uno non valgono nell'altro: chi comincia finisce. Se non riesce lo si dice, e si cambia solo dopo averlo detto.
