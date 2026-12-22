"""Dictation while it is spoken: what may be written, what waits, what the release settles. No audio model needed."""
from array import array
from pathlib import Path
import sys
import threading
import unittest
from unittest.mock import Mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src/ears"))
import dettato
from dettato import Dettato, HZ
from test_startup import functions


def suono(secondi, forza=0.1):
    return array("f", [forza] * int(secondi * HZ)).tobytes()


def parole(testo, da=0.0, ognuna=0.4):
    """Evenly spaced words: each lasts `ognuna` seconds, with a tenth of silence after it."""
    return [(p, da + i * ognuna, da + (i + 1) * ognuna - 0.1) for i, p in enumerate(testo.split())]


class Live(unittest.TestCase):
    def detta(self, *letture):
        self.lette = []
        fila = list(letture)

        def trascrivi(audio):
            self.lette.append(len(audio) / HZ)
            return fila.pop(0)
        return Dettato(trascrivi)

    def passi(self, d, quanti, secondi=0.5):
        out = []
        for _ in range(quanti):
            d.aggiungi(suono(secondi))
            out.append(d.passo())
        return out

    def test_a_word_needs_two_passes_and_its_end(self):
        d = self.detta(parole("Vorrei"), parole("Vorrei che"), parole("Vorrei che questa"))
        # At 0.5 s the word has just ended; at 1.0 s the second word is still too close to the end of the audio.
        self.assertEqual(self.passi(d, 3), ["", "Vorrei", "Vorrei che"])

    def test_a_written_word_changes_after_three_passes(self):
        giusta, sbagliata = parole("Apri il file"), parole("Apri il fail")
        d = self.detta(sbagliata, sbagliata, giusta, giusta, giusta)
        self.assertEqual(self.passi(d, 5, 1), ["", "Apri il fail", "Apri il fail", "Apri il fail", "Apri il file"])

    def test_one_odd_pass_changes_nothing(self):
        bene, male = parole("Apri il file adesso"), parole("Say hello")
        d = self.detta(bene, bene, male, bene)
        self.assertEqual(set(self.passi(d, 4, 1)[1:]), {"Apri il file adesso"})

    def test_punctuation_waits_and_then_follows(self):
        prima, dopo = parole("È semplice, in alto"), parole("È semplice. In alto.")
        d = self.detta(prima[:2], prima[:2], prima, prima, dopo, dopo, dopo)
        visti = self.passi(d, 7, 1)
        self.assertEqual(visti[1], "È semplice")                 # the comma waits for the next word
        self.assertEqual(visti[3], "È semplice, in alto")
        self.assertEqual(visti[-1], "È semplice. In alto")       # three passes agree: mark and capital together

    def test_a_finished_sentence_is_closed(self):
        frase = parole("Uno due tre quattro cinque sei sette otto nove dieci.")          # ends at 3.9 s
        tutto = frase + parole("Poi undici dodici tredici quattordici quindici", 4.5)
        d = self.detta(tutto, tutto, parole("Poi undici dodici", 0.1))
        self.passi(d, 2, 4.5)
        self.assertEqual([t for _, t in d.chiuse], ["Uno due tre quattro cinque sei sette otto nove dieci."])
        self.assertEqual(d.testo(), "Uno due tre quattro cinque sei sette otto nove dieci. "
                                    "Poi undici dodici tredici quattordici quindici")
        self.passi(d, 1, 0.5)
        self.assertLess(self.lette[-1], 6)                       # the closed sentence is not read again...
        self.assertGreater(self.lette[-1], dettato.RESTO)

    def test_the_release_reads_the_last_half_minute_whole(self):
        frase = parole("Uno due tre quattro cinque sei sette otto nove dieci.")
        coda = parole("Poi undici dodici tredici quattordici quindici", 4.5)
        d = self.detta(frase + coda, frase + coda, parole("Uno due tre, quattro cinque sei sette otto nove dieci. "
                                                          "Poi undici, dodici tredici quattordici quindici."))
        self.passi(d, 2, 4.5)
        fine = d.fine()
        self.assertEqual(self.lette[-1], 9)                      # ...until the end
        # A comma inside a closed sentence is left alone: the user would see the whole text rewritten for it.
        self.assertEqual(fine, "Uno due tre quattro cinque sei sette otto nove dieci. "
                               "Poi undici, dodici tredici quattordici quindici.")

    def test_the_release_corrects_a_wrong_word_anywhere(self):
        frase = parole("Uno due sbagliato quattro cinque sei sette otto nove dieci.")
        coda = parole("Poi undici dodici tredici quattordici quindici", 4.5)
        giusta = "Uno due tre quattro cinque sei sette otto nove dieci. Poi undici dodici tredici quattordici quindici."
        d = self.detta(frase + coda, frase + coda, parole(giusta))
        self.passi(d, 2, 4.5)
        self.assertEqual(d.fine(), giusta)

    def test_without_sentences_the_reading_stays_short(self):
        lunga = " ".join(["parola"] * 100)
        d = Dettato(lambda audio: parole(lunga, ognuna=0.4)[:int(len(audio) / HZ / 0.4)])
        massimo = 0
        for _ in range(40):
            d.aggiungi(suono(2))
            d.passo()
            massimo = max(massimo, (len(d.audio) - d.aperto) / HZ)
        self.assertLessEqual(massimo, dettato.MASSIMO)
        self.assertTrue(d.chiuse)

    def test_silence_is_not_read_again(self):
        bene = parole("Apri il file")
        d = self.detta(bene, bene, bene)
        self.passi(d, 3, 1)
        for _ in range(5):
            d.aggiungi(suono(0.5, forza=0.0005))
            self.assertEqual(d.passo(), "Apri il file")
        self.assertEqual(len(self.lette), 3)

    def test_a_failed_reading_loses_nothing(self):
        bene = parole("Apri il file.")
        d = self.detta(bene, bene, None, None)
        self.assertEqual(self.passi(d, 3, 1)[-1], "Apri il file")   # while speaking: what is written stays
        self.assertIsNone(d.fine())                                 # at the release: said, so that the app asks again


class Service(unittest.TestCase):
    def setUp(self):
        self.letti = []

        def leggi(audio):
            self.letti.append(len(audio))
            return parole("Ehm" if len(self.letti) < 3 else "Apri la vu pi enne")
        self.ns = functions("ears/voce_stt.py", {"dettatura", "rifinisci"}, dettati={}, modello=object(), dettato=dettato,
                            trascrivi_parole=leggi, registra=Mock(), re=__import__("re"),
                            lettura=__import__("lettura"))
        self.dal_vivo = self.ns["dettatura"]

    def test_only_the_new_audio_travels(self):
        self.assertEqual(self.dal_vivo("a", "parziale", 0, suono(1)), "")
        self.assertEqual(self.dal_vivo("a", "parziale", HZ, suono(1)), "")          # a filler is not a text
        self.assertEqual(self.dal_vivo("a", "fine", 2 * HZ, suono(1)), "Apri la VPN")
        self.assertEqual(self.letti, [HZ, 2 * HZ, 3 * HZ])
        self.assertEqual(self.ns["dettati"], {})
        # The log never holds the text of a dictation.
        self.assertNotIn("VPN", str(self.ns["registra"].call_args_list))

    def test_a_lost_thread_is_said(self):
        self.assertIsNone(self.dal_vivo("b", "parziale", 8000, suono(1)))           # the service was restarted
        self.dal_vivo("b", "parziale", 0, suono(1))
        self.assertIsNone(self.dal_vivo("b", "parziale", 100, suono(1)))
        self.ns["modello"] = None
        self.assertIsNone(self.dal_vivo("c", "parziale", 0, suono(1)))

    def test_a_failed_reading_is_not_an_empty_text(self):
        self.dal_vivo("d", "parziale", 0, suono(1))
        self.ns["dettati"]["d"].trascrivi = lambda audio: None
        self.assertIsNone(self.dal_vivo("d", "fine", HZ, suono(1)))                 # the app sends all the audio again
        intera = functions("ears/voce_stt.py", {"detta", "rifinisci"}, modello=object(), re=__import__("re"),
                           pezzi=lambda audio: audio, leggi=lambda parte: parte, lettura=__import__("lettura"))["detta"]
        self.assertEqual(intera([{"testo": "Prima parte."}, {"testo": ""}, {"testo": "Seconda."}]), "Prima parte. Seconda.")
        self.assertEqual(intera([{"testo": "Prima parte."}, {}]), "Prima parte. […]")   # a hole in the text is seen
        self.assertIsNone(intera([{}]))

    def test_a_cancelled_dictation_is_forgotten(self):
        self.dal_vivo("a", "parziale", 0, suono(1))
        self.assertEqual(self.dal_vivo("a", "stop", 0, b""), "")
        self.assertEqual(self.ns["dettati"], {})
        for nome in "defg":                                                         # nor do abandoned ones pile up
            self.dal_vivo(nome, "parziale", 0, suono(0.3))
        self.assertLessEqual(len(self.ns["dettati"]), 2)


if __name__ == "__main__":
    unittest.main()
