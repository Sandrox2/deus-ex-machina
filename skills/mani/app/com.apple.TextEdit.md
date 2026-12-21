# TextEdit

Usa una stessa etichetta `session` e la coppia `pid`, `window_id` della finestra verificata per titolo. Per scrivere in un campo, `click` sul suo `element_token` può limitarsi a dargli il focus. Controlla la posizione di inserimento. Dopo ogni nuova lettura usa solo i token di quella lettura. `type_text` con `literal=true` e `delivery_mode="background"` inserisce al cursore. Verifica il testo con `get_window_state` (basta `include_screenshot=false` se il testo è leggibile). In caso di esito incerto, rileggi prima di ripetere per evitare doppioni.

Per salvare in TextEdit italiano usa `invoke_menu` con `path=["File","Salva"]` e verifica l'esito. In background anche Cmd+S può passare dal menu. Alla chiusura la finestra può restare per poco nell'elenco come `off-screen`. Ricontrolla la finestra e gli elementi dopo il cambio.
