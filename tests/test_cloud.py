"""Cloud transcription is an option: the default stays local, a failing service falls back to Parakeet, keys stay out."""
import ast
import io
import os
import re
import sys
import unittest
import urllib.error
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "src"
sys.path.insert(0, str(SRC))
sys.path.insert(0, str(SRC / "ears"))
os.environ["VOCE_CONFIG"] = str(ROOT / "config/config.example.json")
import cloud


def fields(request):
    body = request.data.decode("latin-1")
    return re.findall(r'name="([^"]+)"\r\n\r\n([^\r]*)\r\n', body)


class Service(unittest.TestCase):
    def test_default_is_local(self):
        self.assertIsNone(cloud.servizio({}))
        self.assertIsNone(cloud.servizio({"trascrizione": "locale"}))
        self.assertIsNone(cloud.servizio(cloud.config.CONFIG))         # the example config ships local
        with self.assertRaises(ValueError):
            cloud.servizio({"trascrizione": "parakeet-cloud"})

    def test_overrides(self):
        s = cloud.servizio({"trascrizione": "openai", "trascrizione_modello": "m",
                            "trascrizione_indirizzo": "https://example.test/v1/audio/transcriptions"})
        self.assertEqual((s["nome"], s["modello"], s["chiave"]), ("openai", "m", "OPENAI_API_KEY"))
        self.assertEqual(s["indirizzo"], "https://example.test/v1/audio/transcriptions")

    def test_vocabulary(self):
        words = ["SPID", "SPID", "Nuvola@Blu", "a, b", "x" * 51, ""] + [f"w{i}" for i in range(200)]
        clean = cloud.vocabolario(words)
        self.assertEqual(clean[:3], ["SPID", "Nuvola@Blu", "a b"])
        self.assertEqual(len(clean), cloud.MAX_PAROLE)

    def test_elevenlabs_request(self):
        r = cloud.richiesta(cloud.servizio({"trascrizione": "elevenlabs"}), b"RIFF", ["SPID", "Zefiro"], "k")
        self.assertEqual(r.full_url, "https://api.elevenlabs.io/v1/speech-to-text")
        self.assertEqual(r.get_header("Xi-api-key"), "k")
        got = fields(r)
        self.assertIn(("model_id", "scribe_v2"), got)
        self.assertIn(("language_code", "it"), got)
        self.assertEqual([v for n, v in got if n == "keyterms"], ["SPID", "Zefiro"])   # one field per term
        self.assertIn(b"RIFF", r.data)

    def test_openai_compatible_request(self):
        for name, url in (("openai", "https://api.openai.com/v1/audio/transcriptions"),
                          ("groq", "https://api.groq.com/openai/v1/audio/transcriptions")):
            r = cloud.richiesta(cloud.servizio({"trascrizione": name}), b"RIFF", ["SPID", "Zefiro"], "k")
            self.assertEqual(r.full_url, url)
            self.assertEqual(r.get_header("Authorization"), "Bearer k")
            got = dict(fields(r))
            self.assertEqual((got["language"], got["prompt"]), ("it", "SPID, Zefiro"))

    def test_errors_hide_the_key_and_the_body(self):
        s = cloud.servizio({"trascrizione": "elevenlabs"})
        with patch.object(cloud.config, "chiave", return_value=None):
            with self.assertRaisesRegex(cloud.Errore, "ELEVENLABS_API_KEY"):
                cloud.trascrivi(s, b"RIFF")
        refused = urllib.error.HTTPError(s["indirizzo"], 401, "no", {}, io.BytesIO(b"secret-echo"))
        with patch.object(cloud.config, "chiave", return_value="k"), \
             patch.object(cloud.urllib.request, "urlopen", side_effect=refused):
            with self.assertRaises(cloud.Errore) as caught:
                cloud.trascrivi(s, b"RIFF")
        self.assertEqual(str(caught.exception), "HTTP 401")

    def test_text(self):
        reply = Mock()
        reply.__enter__ = Mock(return_value=io.BytesIO(b'{"text": " Entra con SPID "}'))
        reply.__exit__ = Mock(return_value=False)
        with patch.object(cloud.config, "chiave", return_value="k"), \
             patch.object(cloud.urllib.request, "urlopen", return_value=reply):
            self.assertEqual(cloud.trascrivi(cloud.servizio({"trascrizione": "groq"}), b"RIFF"), "Entra con SPID")


def ears(servizio, modello):
    """The real trascrivi_frase of the ears service, with Parakeet and the network replaced."""
    path = SRC / "ears/voce_stt.py"
    names = {"trascrivi_frase", "rifinisci", "pronto", "dal_cloud", "smista", "frase_finita"}
    body = [n for n in ast.parse(path.read_text()).body if getattr(n, "name", "") in names]
    log = Mock()
    ns = {"SERVIZIO": servizio, "modello": modello, "PAROLE": ["SPID"], "registra": log, "time": __import__("time"),
          "re": re, "cloud": cloud, "_wav": lambda a: b"RIFF", "trascrivi": Mock(return_value="parakeet"),
          "riascolta": Mock(side_effect=lambda a, t: t + " riletto"), "config": cloud.config,
          "lettura": __import__("lettura"),
          "uuid": __import__("uuid"), "note_live": SimpleNamespace(aggiorna=Mock(return_value={"gestita": False})),
          "mac_veloce": SimpleNamespace(fissa=lambda t: t == "Apri Safari.", regola=lambda t: None,
                                        _norma=lambda t: " ".join(re.sub(r"[^\w\s]", " ", t.casefold()).split()),
                                        prova=Mock(return_value={"gestita": False, "veloce": ""}))}
    exec(compile(ast.Module(body=body, type_ignores=[]), str(path), "exec"), ns)
    return ns, log


class SecondReading(unittest.TestCase):
    def test_off_means_parakeet_alone(self):
        path = SRC / "ears/voce_stt.py"
        body = [n for n in ast.parse(path.read_text()).body if getattr(n, "name", "") in {"riascolta", "rifinisci"}]
        whisper = Mock(return_value="Fai il login")
        ns = {"SECONDA_LETTURA": False, "WHISPER": SimpleNamespace(is_file=lambda: True), "registra": Mock(), "re": re,
              "time": __import__("time"), "lettura": __import__("lettura"), "whisper_servizio": whisper,
              "whisper_comando": whisper, "mac_veloce": SimpleNamespace(fissa=lambda t: False)}
        exec(compile(ast.Module(body=body, type_ignores=[]), str(path), "exec"), ns)
        self.assertEqual(ns["riascolta"]([0.0] * 16000, "File login"), "File login")
        whisper.assert_not_called()
        ns["SECONDA_LETTURA"] = True
        self.assertEqual(ns["riascolta"]([0.0] * 16000, "File login"), "Fai il login")


class Ears(unittest.TestCase):
    def test_local_is_unchanged(self):
        ns, _ = ears(None, object())
        self.assertEqual(ns["trascrivi_frase"]([0.0], True), "parakeet riletto")
        self.assertEqual(ns["trascrivi_frase"]([0.0], False), "parakeet")

    def test_cloud_final_and_local_partials(self):
        s = cloud.servizio({"trascrizione": "elevenlabs"})
        ns, log = ears(s, object())
        with patch.object(cloud, "trascrivi", return_value="Entra con SPID") as call:
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "Entra con SPID")
            self.assertEqual(ns["trascrivi_frase"]([0.0], False), "parakeet")   # captions never go to the cloud
        call.assert_called_once()
        self.assertIn("stt_cloud", [c.args[0] for c in log.call_args_list])

    def test_commands_stay_local(self):
        ns, log = ears(cloud.servizio({"trascrizione": "elevenlabs"}), object())
        ns["trascrivi"].return_value = "Apri Safari."
        with patch.object(cloud, "trascrivi") as call:
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "Apri Safari.")
        call.assert_not_called()                                              # a fixed command never waits for the cloud
        ns["trascrivi"].return_value = "File login"
        with patch.object(cloud, "trascrivi", return_value="Fai il login") as call:
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "Fai il login")
        call.assert_called_once()

    def test_fast_path_uses_parakeet_text(self):
        """Jev prepared its choice on Parakeet's partials: the final decision must use Parakeet's words too."""
        ns, log = ears(cloud.servizio({"trascrizione": "elevenlabs"}), object())
        ns["trascrivi"].return_value = "Vai su YouTube"
        ns["mac_veloce"].prova.return_value = {"gestita": True, "azione": "sito", "veloce": ""}
        with patch.object(cloud, "trascrivi") as call:
            self.assertEqual(ns["frase_finita"]([0.0], "g1"), ("Vai su YouTube", {"gestita": True, "azione": "sito"}))
        call.assert_not_called()
        ns["mac_veloce"].prova.assert_called_once_with("Vai su YouTube", "g1")

    def test_claude_gets_the_cloud_text(self):
        ns, log = ears(cloud.servizio({"trascrizione": "elevenlabs"}), object())
        ns["trascrivi"].return_value = "File login"
        with patch.object(cloud, "trascrivi", return_value="Fai il login"):
            testo, esito = ns["frase_finita"]([0.0], "g2")
        self.assertEqual((testo, esito["gestita"]), ("Fai il login", False))
        phrases = [c.args[0] for c in ns["mac_veloce"].prova.call_args_list]
        self.assertEqual(phrases, ["File login", "Fai il login"])            # the router looks again at the better text
        self.assertNotEqual(ns["mac_veloce"].prova.call_args_list[1].args[1], "g2")

    def test_same_text_is_not_routed_twice(self):
        ns, _ = ears(cloud.servizio({"trascrizione": "elevenlabs"}), object())
        ns["trascrivi"].return_value = "Che ore sono?"
        with patch.object(cloud, "trascrivi", return_value="Che ore sono"):
            self.assertEqual(ns["frase_finita"]([0.0], "g3")[0], "Che ore sono")
        ns["mac_veloce"].prova.assert_called_once()

    def test_cloud_down_keeps_parakeet_text(self):
        ns, _ = ears(cloud.servizio({"trascrizione": "elevenlabs"}), object())
        ns["trascrivi"].return_value = "Che ore sono"
        with patch.object(cloud, "trascrivi", side_effect=cloud.Errore("URLError")):
            self.assertEqual(ns["frase_finita"]([0.0], "g4")[0], "Che ore sono")

    def test_cloud_failure_falls_back(self):
        s = cloud.servizio({"trascrizione": "elevenlabs"})
        ns, log = ears(s, object())
        with patch.object(cloud, "trascrivi", side_effect=cloud.Errore("HTTP 500")):
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "parakeet riletto")
        ns, _ = ears(s, None)                                                 # cloud only: nothing to fall back on
        with patch.object(cloud, "trascrivi", side_effect=cloud.Errore("URLError")):
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "")
            self.assertEqual(ns["trascrivi_frase"]([0.0], False), "")

    def test_ready(self):
        s = cloud.servizio({"trascrizione": "elevenlabs"})
        ns, _ = ears(s, None)
        with patch.object(cloud.config, "chiave", return_value="k"):
            self.assertTrue(ns["pronto"]())
        with patch.object(cloud.config, "chiave", return_value=None):
            self.assertFalse(ns["pronto"]())
        self.assertFalse(ears(None, None)[0]["pronto"]())

    def test_fillers_from_the_cloud(self):
        ns, _ = ears(cloud.servizio({"trascrizione": "elevenlabs"}), None)
        with patch.object(cloud, "trascrivi", return_value="Mm mm."):
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "")


if __name__ == "__main__":
    unittest.main()
