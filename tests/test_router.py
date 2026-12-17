import os
from pathlib import Path
import sys
import threading
import time
import unittest
from unittest.mock import patch
import json

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src/router"))
os.environ["VOCE_CONFIG"] = str(ROOT / "config/config.example.json")
import mac_veloce as r

OPEN = {"passi": [{"azione": "apri_app", "app": "safari"}], "da": "jev"}
REQUEST = "Fammi vedere Safari"
DECIDE = r.decidi


class Router(unittest.TestCase):
    def setUp(self):
        r._anticipi.clear()
        self.model = self.enterContext(patch.object(r, "decidi", return_value=OPEN))
        self.action = self.enterContext(patch.object(r, "esegui", side_effect=lambda d: {"gestita": True}))
        self.enterContext(patch.object(r.subprocess, "run", side_effect=AssertionError("no Mac actions")))

    def test_direct(self):
        for phrase in ("Come va?", "No, non aprire Safari", "Dimmi cosa vedi", "Apri Safari e poi dimmi cosa vedi",
                       "Controlla la posta", "Apri il report e confrontalo con il mese scorso"):
            r.anticipa(phrase, "1")
            self.assertFalse(r.prova(phrase, "1")["gestita"])
        self.model.assert_not_called()
        self.action.assert_not_called()

    def test_sequence(self):
        self.assertEqual(r.clausole("Porta Safari in primo piano e apri YouTube."),
                         ["porta safari in primo piano", "apri youtube"])
        self.assertEqual(len(r.clausole("Ok, apri Safari, poi vai su YouTube e poi alza il volume")), 3)
        for phrase in ("Apri Safari e Note", "Apri Safari e dimmi cosa vedi", "Apri Safari",
                       "Apri il report di ieri sera che mi ha mandato Marco e chiudi Safari",
                       "Apri Safari e apri Note e apri Musica e apri Finder"):
            self.assertIsNone(r.clausole(phrase), phrase)
        self.assertEqual(r.percorso("Porta Safari in primo piano e apri YouTube"), "modello")
        self.assertEqual(r.percorso("Apri Safari e non aprire YouTube"), "claude")
        self.model.side_effect = DECIDE   # the real decision, with Jev mocked below
        site = {"passi": [{"azione": "vai_sito", "sito": "youtube"}], "da": "jev"}
        with patch.object(r, "app_davanti", return_value="Finder"), \
             patch.object(r, "decidi_jev", side_effect=lambda f, d: site if "youtube" in f else OPEN):
            with patch.object(r.time, "sleep"):
                self.assertTrue(r.prova("Porta Safari in primo piano e apri YouTube", "7")["gestita"])
            self.assertEqual([c.args[0] for c in self.action.call_args_list],
                             [{"azione": "apri_app", "app": "safari"}, {"azione": "vai_sito", "sito": "youtube"}])
            self.action.reset_mock()
        with patch.object(r, "app_davanti", return_value="Finder"), \
             patch.object(r, "decidi_jev", side_effect=lambda f, d: None if "youtube" in f else OPEN):
            self.assertFalse(r.prova("Porta Safari in primo piano e apri YouTube", "8")["gestita"])
            self.action.assert_not_called()   # one uncertain command: nothing runs, Claude gets the whole phrase

    def test_local(self):
        r.anticipa("Apri Safari", "2")
        r.anticipa("Vai su YouTube", "2")
        r.prova("Passa alla scheda precedente", "2")
        self.action.assert_called_once_with({"azione": "scheda_precedente"})
        self.model.assert_not_called()

    def test_page(self):
        with patch.object(r, "NOTION_PAGINE", {"Vendite": "a" * 32}):
            r.prova("Apri su Notion Vendite", "1")
            self.action.assert_called_once_with({"azione": "notion_apri", "pagina": "Vendite"})
            self.assertIsNone(r.regola("Apri su Notion Vendite e sposta"))
        self.model.assert_not_called()

    def test_ready(self):
        r.anticipa(REQUEST, "3")
        r.anticipa(REQUEST, "3")
        self.assertTrue(next(iter(r._anticipi.values()))[1][0].wait(1))
        self.action.assert_not_called()
        out = r.prova(REQUEST + ".", "3")
        self.assertEqual(json.loads(out["veloce"].split("s ", 1)[1])["anticipo"], "pronta")
        self.assertNotIn(REQUEST, out["veloce"])
        self.model.assert_called_once()
        self.action.assert_called_once()
        self.assertFalse(r._anticipi)

    def test_correction(self):
        r.anticipa(REQUEST, "a")
        r.prova(REQUEST + ", no aspetta", "a")
        self.assertFalse(r._anticipi)
        self.action.assert_not_called()

    def test_isolation(self):
        r.anticipa(REQUEST, "a")
        self.assertTrue(next(iter(r._anticipi.values()))[1][0].wait(1))
        r.prova(REQUEST, "b")
        self.assertEqual(self.model.call_count, 2)
        r.scarta("a")
        self.assertFalse(r._anticipi)

    def test_timeout(self):
        release = threading.Event()
        self.model.side_effect = lambda _: (release.wait(1), OPEN)[1]
        r.anticipa(REQUEST, "t")
        done = next(iter(r._anticipi.values()))[1][0]
        with patch.object(r, "ATTESA_JEV", .01):
            out = r.prova(REQUEST, "t")
        release.set()
        self.assertTrue(done.wait(1))
        self.assertFalse(out["gestita"])
        self.assertIn("TimeoutError", out["veloce"])
        self.action.assert_not_called()
        self.model.assert_called_once()

    def test_in_flight(self):
        release = threading.Event()
        self.model.side_effect = lambda _: (release.wait(1), OPEN)[1]
        r.anticipa(REQUEST, "t")
        threading.Timer(.04, release.set).start()
        self.assertIn("in_corso", r.prova(REQUEST, "t")["veloce"])
        self.model.assert_called_once()
        self.action.assert_called_once()

    def test_expired(self):
        r.anticipa(REQUEST, "old")
        self.assertTrue(next(iter(r._anticipi.values()))[1][0].wait(1))
        with patch.object(r, "DURATA_ANTICIPO", 0):
            self.assertIn("assente", r.prova(REQUEST, "old")["veloce"])
        self.assertEqual(self.model.call_count, 2)

    def test_second_step_exception_does_not_repeat_first(self):
        self.model.return_value = {"passi": OPEN["passi"] * 2, "da": "jev"}
        self.action.side_effect = [{"gestita": True}, OSError("second action failed")]
        with patch.object(r.time, "sleep"):
            result = r.prova(REQUEST)
        self.assertEqual(self.action.call_count, 2)
        self.assertTrue(result["gestita"])
        self.assertTrue(result["avviso"])

    def test_first_step_failure(self):
        self.action.side_effect = OSError("no action")
        self.assertFalse(r.prova(REQUEST)["gestita"])

    def test_failure(self):
        self.model.side_effect = OSError()
        r.anticipa(REQUEST, "a")
        self.assertFalse(r.prova(REQUEST, "a")["gestita"])
        self.model.assert_called_once()
        self.action.assert_not_called()
