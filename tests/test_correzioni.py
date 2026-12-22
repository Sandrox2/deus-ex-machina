"""What the person has written in correzioni.json replaces a whole phrase, in every reading of it."""
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src/ears"))
import lettura
from test_startup import functions


class Corrections(unittest.TestCase):
    def test_whole_phrase_only(self):
        pairs = {"see": "Sì", "...": "Sì", "speed": None}
        for heard, meant in (("See.", "Sì"), ("See it", "See it"), ("...", "..."), ("Speed", "Speed"), ("", "")):
            self.assertEqual(lettura.correggi(heard, pairs), meant)

    def test_file(self):
        log = []
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "correzioni.json"
            fix = functions("ears/voce_stt.py", {"corretta"}, lettura=lettura, json=json, CORREZIONI=file,
                            registra=lambda *line: log.append(line))["corretta"]
            self.assertEqual(fix("See.", True), "See.")                         # no file: nothing to say
            self.assertFalse(log)
            for text in ('{"see": "Sì"}', '\ufeff{"see": "Sì"}'):
                file.write_text(text, encoding="utf-8")
                self.assertEqual(fix("See.", False), "Sì")                      # a command may start before the end
            self.assertFalse(log)
            self.assertEqual(fix("See.", True), "Sì")
            for text in ('{"see": "Sì",}', "[]"):                               # a slip of the pen: said once per phrase
                file.write_text(text, encoding="utf-8")
                self.assertEqual((fix("See.", False), fix("See.", True)), ("See.", "See."))
        self.assertEqual([event for event, _ in log], ["corretta", "correzioni_ko", "correzioni_ko"])


if __name__ == "__main__":
    unittest.main()
