# Note, Notes

1. **Note con molte righe**: per orientarti e verificare visivamente usa `{"include_accessibility_tree":false,"include_screenshot":true,"screenshot_format":"jpeg","max_dimension":900}` in `get_window_state` o in `observe`. La sola `query` può attraversare migliaia di elementi. Se serve un elemento accessibile usa una lettura mirata senza immagine, inizialmente con `timeout_ms=500`. Un albero troncato non dimostra l'assenza del campo. Evita le scansioni da 5–8 secondi in serie.
2. Con cursore già verificato nel corpo della nota attiva, per aggiungere una riga usa in un solo blocco Cmd+Freccia giù, Invio, `type_text` con `literal=true` e osservazione finale.
