"""The first command of a phrase runs while the rest is still being said, once, and only if it can be corrected."""
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src/hands"))
os.environ["VOCE_CONFIG"] = str(ROOT / "config/config.example.json")
import note_live as nl

SITE = {"gestita": True, "azione": "sito"}


class Early(unittest.TestCase):
    def setUp(self):
        nl._giri.clear()
        self.site = self.enterContext(patch.object(nl, "vai_sito", return_value=dict(SITE)))
        self.tab = self.enterContext(patch.object(nl, "vai_scheda", return_value={"gestita": False}))
        self.app = self.enterContext(patch.object(nl, "apri_app"))
        self.scroll = self.enterContext(patch.object(nl, "scorri_safari", return_value={"gestita": True, "azione": "scroll"}))
        self.enterContext(patch.object(nl.subprocess, "run", side_effect=AssertionError("no Mac actions")))
        self.enterContext(patch.object(nl.subprocess, "check_output", side_effect=AssertionError("no Mac actions")))

    def test_clause(self):
        self.assertEqual(nl.prima_clausola("Apri YouTube e cerca il video di ieri"), ("Apri YouTube", "cerca il video di ieri"))
        self.assertEqual(nl.prima_clausola("Ok, apri Safari, poi vai su YouTube"), ("Ok, apri Safari", "vai su YouTube"))
        self.assertEqual(nl.prima_clausola("Apri YouTube. E poi scorri"), ("Apri YouTube", "scorri"))
        for phrase in ("Apri YouTube", "Apri YouTube e", "Apri YouTube.", "Apri YouTube Music e metti una canzone",
                       "Gli dico: apri YouTube e fai questo", "Apri il report e confrontalo", "Chiudi Safari e apri Note",
                       "Apri Note e scrivi ciao", "Alza il volume e apri Safari"):
            self.assertIsNone(nl.prima_clausola(phrase), phrase)

    def test_runs_once_while_speaking(self):
        self.assertEqual(nl.aggiorna("a", "Apri You", False), {"gestita": False})
        self.assertEqual(nl.aggiorna("a", "Apri YouTube.", False), {"gestita": False})       # nothing closes it yet
        self.site.assert_not_called()
        self.assertEqual(nl.aggiorna("a", "Apri YouTube e cerca", False),
                         {"gestita": False, "partita": "sito", "bersaglio": "Apri YouTube"})
        self.site.assert_called_once_with("YouTube")
        self.assertEqual(nl.aggiorna("a", "Apri YouTube e cerca il video", False), {"gestita": False})
        done = nl.aggiorna("a", "Apri YouTube e cerca il video di ieri.", True)
        self.assertEqual(done, {"gestita": False, "anticipo": {"testo": "Apri YouTube", **SITE}, "resto": "cerca il video di ieri."})
        self.site.assert_called_once()                                                        # never twice

    def test_final_reading(self):
        nl.aggiorna("b", "Apri Safari e vai", False)
        self.app.assert_called_once_with("com.apple.Safari")
        self.assertEqual(nl.aggiorna("b", "Apri Safari.", True), {"gestita": True, "azione": "safari"})   # the tail was noise: done
        nl.aggiorna("c", "Apri Safari, poi dimmi", False)
        changed = nl.aggiorna("c", "A presa fari poi dimmi che ore sono", True)               # final reading lost the command
        self.assertEqual((changed["gestita"], changed["resto"], changed["anticipo"]["testo"]), (False, "", "Apri Safari"))
        nl.aggiorna("d", "Scorri giù e apri", False)
        stopped = nl.aggiorna("d", "", True)                                                  # the phrase was dropped: Claude still learns
        self.assertEqual(stopped["anticipo"]["azione"], "scroll")
        self.assertEqual(self.app.call_count, 2)
        self.scroll.assert_called_once()

    def test_pause(self):
        self.assertEqual(nl.aggiorna("p", "Apri YouTube.", False), {"gestita": False})           # mid-speech: wait
        early = nl.aggiorna("p", "Apri YouTube.", False, True)                                   # a pause begins: go
        self.assertEqual(early, {"gestita": False, "partita": "sito", "bersaglio": "Apri YouTube"})
        self.assertEqual(nl.aggiorna("p", "Apri YouTube.", True), SITE)                          # the end adds nothing
        self.site.assert_called_once()
        nl.aggiorna("q", "Apri Safari", False, True)
        more = nl.aggiorna("q", "Apri Safari e vai su YouTube", True)                            # the speaker went on
        self.assertEqual((more["resto"], more["anticipo"]["azione"]), ("vai su YouTube", "safari"))
        for phrase in ("Scorri", "Scorri giù", "Apri", "Apri il report", "Alza il volume", "No, apri Safari"):
            self.assertNotIn("partita", nl.aggiorna(phrase, phrase, False, True), phrase)
        self.scroll.assert_not_called()                # a scroll started on "Scorri" could not be taken back for "su"

    def test_top_of_the_page(self):
        for phrase in ("Torna su", "Ok, torna su.", "Vai in cima alla pagina", "Torna tutto su, per favore"):
            self.assertNotIn("partita", nl.aggiorna(phrase, phrase, False, True), phrase)
            self.assertEqual(nl.aggiorna(phrase, phrase, True)["azione"], "scroll", phrase)
            self.scroll.assert_called_with(direzione="up", quanti=nl.FINO_IN_FONDO)
        self.scroll.reset_mock()
        for phrase in ("Vai su", "Dai, vai su.", "Torna su quella mail", "Non tornare su"):
            self.assertEqual(nl.aggiorna(phrase, phrase, True), {"gestita": False}, phrase)
        self.scroll.assert_not_called()

    def test_held_back(self):
        for phrase in ("No, apri YouTube e cerca", "Apri YouTube e non cercare", "Aspetta, apri Safari e vai",
                       "Chiudi la scheda e apri Safari", "Apri Note e scrivi ciao a tutti"):
            with patch.object(nl, "scrivi", return_value=("id", "corpo")):
                self.assertNotIn("partita", nl.aggiorna(phrase, phrase, False), phrase)
        self.site.assert_not_called()
        self.site.return_value = {"gestita": False}                                           # a failed early step is not claimed
        self.assertEqual(nl.aggiorna("e", "Apri YouTube e cerca", False), {"gestita": False})
        self.site.return_value = dict(SITE)
        self.assertTrue(nl.aggiorna("e", "Apri YouTube", True)["gestita"])
        with patch.object(nl, "ANTICIPO", False):                                             # the switch in config.json
            self.assertEqual(nl.aggiorna("f", "Apri YouTube e cerca", False), {"gestita": False})



class Page(unittest.TestCase):
    """A page that moves by itself needs no mouse wheel; when it cannot be told, there is no second gesture."""
    def scrolls(self, answer, **how):
        with patch.object(nl.subprocess, "run", side_effect=answer) as run, \
                patch.object(nl.subprocess, "check_output", return_value="0") as wheel:
            return nl.scorri_safari(**how), run.call_args.args[0][-1], wheel.called

    def test_page_or_wheel(self):
        moved, still = (lambda *a, **k: Mock(stdout="1.0\n")), (lambda *a, **k: Mock(stdout="0.0\n"))
        self.assertEqual(self.scrolls(moved), ({"gestita": True, "azione": "scroll"}, "0.80", False))
        self.assertEqual(self.scrolls(moved, direzione="up", quanti=5)[1:], ("-0.40", False))
        self.assertEqual(self.scrolls(moved, direzione="up", quanti=nl.FINO_IN_FONDO)[1:], ("-1000000.00", False))
        self.assertTrue(self.scrolls(still)[2])
        late, _, wheel = self.scrolls(nl.subprocess.TimeoutExpired("osascript", 2))
        self.assertEqual((late["gestita"], "avviso" in late, wheel), (True, True, False))


if __name__ == "__main__":
    unittest.main()
