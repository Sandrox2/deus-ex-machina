"""La finestra di un'app: titolo, elemento a fuoco, testo selezionato. Uso: davanti.py PID

Li chiede direttamente all'accessibilità di macOS, senza passare da System Events. Scrive una riga JSON per dato, appena
letto: [nome, valore, lunghezza intera]. Se l'app smette di rispondere a metà, ciò che è già arrivato resta buono.

È un programma a parte perché parla con le librerie di sistema: se cade, non porta giù la voce né le mani. Serve il
permesso di Accessibilità del programma da cui parte Claude Code; senza, non scrive niente.
"""
import ctypes
import json
import sys
from ctypes import POINTER, byref, c_bool, c_char_p, c_float, c_int32, c_long, c_uint32, c_void_p

AX = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
CF = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
UTF8 = 0x08000100
PAZIENZA = 0.25  # secondi per ogni domanda a un'app che non risponde: di fabbrica sono sei
BASTA = 2000     # caratteri: di un testo selezionato serve l'inizio, e quanto è lungo


def funzione(libreria, nome, esito, *argomenti):
    f = getattr(libreria, nome)
    f.restype, f.argtypes = esito, argomenti
    return f


stringa = funzione(CF, "CFStringCreateWithCString", c_void_p, c_void_p, c_char_p, c_uint32)
caratteri = funzione(CF, "CFStringGetLength", c_long, c_void_p)
copia = funzione(CF, "CFStringGetCString", c_bool, c_void_p, c_char_p, c_long, c_uint32)
tipo = funzione(CF, "CFGetTypeID", c_long, c_void_p)
TESTO = funzione(CF, "CFStringGetTypeID", c_long)()
applicazione = funzione(AX, "AXUIElementCreateApplication", c_void_p, c_int32)
sistema = funzione(AX, "AXUIElementCreateSystemWide", c_void_p)
pazienza = funzione(AX, "AXUIElementSetMessagingTimeout", c_int32, c_void_p, c_float)
attributo = funzione(AX, "AXUIElementCopyAttributeValue", c_int32, c_void_p, c_void_p, POINTER(c_void_p))


def chiedi(elemento, nome):
    valore = c_void_p()
    if elemento and attributo(elemento, stringa(None, nome.encode(), UTF8), byref(valore)) == 0:
        return valore.value
    return None


def testo(elemento, *nomi):
    """Il primo di quegli attributi che è un testo non vuoto."""
    for nome in nomi:
        valore = chiedi(elemento, nome)
        if valore and tipo(valore) == TESTO:
            spazio = ctypes.create_string_buffer(caratteri(valore) * 4 + 1)
            if copia(valore, spazio, len(spazio), UTF8) and spazio.value:
                return spazio.value.decode("utf-8", "replace")
    return ""


def guarda(pid):
    app = applicazione(pid)
    # Un pannello di conferma ha il fuoco ma non un titolo: vale quello della finestra su cui sta.
    yield "titolo", testo(chiedi(app, "AXFocusedWindow"), "AXTitle") or testo(chiedi(app, "AXMainWindow"), "AXTitle")
    fuoco = chiedi(app, "AXFocusedUIElement")
    yield "ruolo", testo(fuoco, "AXRoleDescription")
    yield "etichetta", testo(fuoco, "AXDescription", "AXTitle", "AXPlaceholderValue")
    yield "selezione", testo(fuoco, "AXSelectedText")


if __name__ == "__main__":
    pazienza(sistema(), PAZIENZA)  # sull'elemento di sistema vale per tutto il processo
    for nome, valore in guarda(int(sys.argv[1])):
        if valore:
            print(json.dumps([nome, valore[:BASTA], len(valore)]), flush=True)
