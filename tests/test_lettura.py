import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src/ears"))
sys.path.insert(0, str(ROOT / "src/router"))
os.environ["VOCE_CONFIG"] = str(ROOT / "config/config.example.json")
import lettura as l
import mac_veloce as r


def answer(action, confidence, app="nessuna_app", sure=0.9):
    return {"answers": {"azione": {"choice": action, "confidence": confidence},
                        "app": {"choice": app, "confidence": sure},
                        "sito": {"choice": "nessun_sito", "confidence": 0.9},
                        "pagina": {"choice": "nessuna_pagina", "confidence": 0.9}}}


class Reading(unittest.TestCase):
    def test_short_phrases_are_read_twice(self):
        for text in ("File login", "See", "Entra go speed.", "Poste italiane."):
            self.assertTrue(l.serve_seconda(text, 1.5), text)
        self.assertFalse(l.serve_seconda("", 1.5))                      # noise: Whisper would invent a phrase
        self.assertFalse(l.serve_seconda("Apri Safari.", 1.0, sicura=True))
        self.assertFalse(l.serve_seconda("Ah esatto, ti sto dicendo io cosa fare.", 6.0))
        self.assertTrue(l.serve_seconda("Okay, it's what you said about the", 6.0))
        self.assertTrue(l.serve_seconda("Спін.", 6.0))
        self.assertFalse(l.serve_seconda("Well, the screen", 9.0))

    def test_choice(self):
        self.assertEqual(l.scegli("File login", "Fai il login."), "Fai il login.")
        self.assertEqual(l.scegli("See", "Sì."), "Sì.")
        for nothing in (None, "", "[BLANK_AUDIO]", "(musica)", "Спін"):
            self.assertEqual(l.scegli("Poste italiane.", nothing), "Poste italiane.")
        # Whisper invents courtesy phrases on unclear audio: they count only if Parakeet heard the same.
        self.assertEqual(l.scegli("Login.", "Grazie."), "Login.")
        self.assertEqual(l.scegli("Entra con speed", "Sottotitoli a cura di QTSS"), "Entra con speed")
        self.assertEqual(l.scegli("Grazie", "Grazie."), "Grazie.")
        # Seen with padded audio on 17/12: Whisper made a correct Parakeet reading worse.
        self.assertEqual(l.scegli("No", "e"), "No")
        self.assertEqual(l.scegli("Vai.", "Bye."), "Vai.")
        self.assertEqual(l.scegli("C", "C."), "C.")

    def test_fillers(self):
        for text in ("Mm mm.", "Ehm", "Um, uh", "Hmm.", "M m m m"):
            self.assertTrue(l.riempitivo(text), text)
        for text in ("", "Sì", "Ok", "No", "Mm, apri Safari", "Okay, it's um"):
            self.assertFalse(l.riempitivo(text), text)


class Anchor(unittest.TestCase):
    """Jev answers «open the app already in front» when it does not understand: such a phrase must reach Claude."""

    def decide(self, phrase, front, reply):
        with patch.object(r, "jev", return_value=reply):
            return r.decidi_jev(phrase, front)

    def test_misheard_phrases_reach_claude(self):
        self.assertIsNone(self.decide("Entra con Speed", "Terminal", answer("apri_app", 0.97, "terminale", 0.8)))
        self.assertIsNone(self.decide("Entra con Speed", "Terminale", answer("apri_app", 0.97, "terminale", 0.8)))
        self.assertIsNone(self.decide("Entra go speed.", "Terminal", answer("apri_app", 0.88, "terminale", 0.8)))
        self.assertIsNone(self.decide("Entra con Speed", "Safari", answer("apri_app", 0.92, "safari", 0.8)))
        self.assertIsNone(self.decide("I login su lay su contest", "Terminal", answer("apri_app", 0.66, "terminale", 0.64)))
        self.assertIsNone(self.decide("Apri il login", "Safari", answer("apri_app", 0.9, "safari", 0.9)))
        self.assertIsNone(self.decide("Entra con Speed", "Safari", answer("apri_app", 0.9, "spotify", 0.9)))

    def test_commands_still_run(self):
        for phrase, front, app in (("Apri Safari", "Terminal", "safari"), ("a presafari", "Finder", "safari"),
                                   ("Abrispark", "Safari", "spark"), ("Apri money", "Safari", "note"),
                                   ("Abrin Ocean", "Safari", "notion"), ("Safari", "Terminal", "safari"),
                                   ("Portami sul terminale", "Terminal", "terminale"),
                                   ("Fammi vedere Safari", "Safari", "safari"), ("Chiudi TextEdit", "TextEdit", "textedit")):
            action = "chiudi_app" if phrase.startswith("Chiudi") else "apri_app"
            self.assertEqual(self.decide(phrase, front, answer(action, 0.95, app)),
                             {"passi": [{"azione": action, "app": app}], "da": "jev"}, phrase)

    def test_front_app(self):
        with patch.object(r.occhi, "app_davanti", return_value={"app": "Note", "bundle": "com.apple.Notes", "pid": 4}):
            self.assertEqual(r.app_davanti(), "Note")
        with patch.object(r.occhi, "app_davanti", return_value={"app": "", "bundle": "", "pid": 0}):
            self.assertEqual(r.app_davanti(), "sconosciuta")
        with patch.object(r.occhi, "app_davanti", side_effect=OSError):
            self.assertEqual(r.app_davanti(), "sconosciuta")

    def test_fixed_rules(self):
        self.assertTrue(r.fissa("Apri Safari."))
        self.assertTrue(r.fissa("Scorri"))
        self.assertFalse(r.fissa("File login"))


if __name__ == "__main__":
    unittest.main()
