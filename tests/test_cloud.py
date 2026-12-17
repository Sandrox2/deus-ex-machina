"""Cloud transcription is an option: the default stays local, a failing service falls back to Parakeet, keys stay out."""
import ast
import io
import json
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

    def test_language_left_to_the_service(self):
        r = cloud.richiesta(cloud.servizio({"trascrizione": "elevenlabs"}), b"RIFF", [], "k", None)
        self.assertNotIn("language_code", dict(fields(r)))
        r = cloud.richiesta(cloud.servizio({"trascrizione": "groq"}), b"RIFF", [], "k", "en")
        self.assertEqual(dict(fields(r))["language"], "en")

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


def ears(servizio, modello, lingua="auto", locale=True, whisper_file=True, tmp=None):
    """The real engine choice of the ears service, with Parakeet, Whisper and the network replaced."""
    path = SRC / "ears/voce_stt.py"
    names = {"trascrivi_frase", "rifinisci", "pronto", "dal_cloud", "motore", "lingue_disponibili",
             "scegli_lingua", "serve_whisper"}
    body = [n for n in ast.parse(path.read_text()).body if getattr(n, "name", "") in names]
    log = Mock()
    ns = {"SERVIZIO": servizio, "modello": modello, "lingua": lingua, "LOCALE": locale, "LINGUE": ("auto", "it", "en"),
          "SECONDA_LETTURA": False, "WHISPER": SimpleNamespace(is_file=lambda: whisper_file),
          "FILE_LINGUA": Path(tmp or "/nonexistent") / "lingua.json", "PAROLE": ["SPID"], "registra": log,
          "time": __import__("time"), "json": __import__("json"), "threading": Mock(), "avvia_whisper": Mock(),
          "re": re, "cloud": cloud, "_wav": lambda a: b"RIFF", "trascrivi": Mock(return_value="parakeet"),
          "riascolta": Mock(side_effect=lambda a, t: t + " riletto"), "config": cloud.config,
          "lettura": __import__("lettura"), "whisper_servizio": Mock(return_value="whisper")}
    exec(compile(ast.Module(body=body, type_ignores=[]), str(path), "exec"), ns)
    return ns, log


ELEVEN = cloud.servizio({"trascrizione": "elevenlabs"})


class SecondReading(unittest.TestCase):
    def test_only_with_auto_and_only_when_on(self):
        path = SRC / "ears/voce_stt.py"
        body = [n for n in ast.parse(path.read_text()).body if getattr(n, "name", "") in {"riascolta", "rifinisci"}]
        whisper = Mock(return_value="Fai il login")
        ns = {"SECONDA_LETTURA": False, "lingua": "auto", "WHISPER": SimpleNamespace(is_file=lambda: True),
              "registra": Mock(), "re": re, "time": __import__("time"), "lettura": __import__("lettura"),
              "whisper_servizio": whisper, "whisper_comando": whisper, "mac_veloce": SimpleNamespace(fissa=lambda t: False)}
        exec(compile(ast.Module(body=body, type_ignores=[]), str(path), "exec"), ns)
        self.assertEqual(ns["riascolta"]([0.0] * 16000, "File login"), "File login")
        whisper.assert_not_called()
        ns["SECONDA_LETTURA"] = True
        self.assertEqual(ns["riascolta"]([0.0] * 16000, "File login"), "Fai il login")
        ns["lingua"] = "it"
        whisper.reset_mock()
        self.assertEqual(ns["riascolta"]([0.0] * 16000, "File login"), "File login")
        whisper.assert_not_called()


class Ears(unittest.TestCase):
    def test_auto_is_parakeet_alone(self):
        ns, _ = ears(ELEVEN, object(), "auto")
        with patch.object(cloud, "trascrivi") as call:
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "parakeet riletto")
        call.assert_not_called()                                              # one engine, nothing else to wait for
        self.assertEqual(ns["motore"](), "parakeet")

    def test_fixed_language_goes_to_one_engine(self):
        for lang in ("it", "en"):
            ns, _ = ears(ELEVEN, object(), lang)
            with patch.object(cloud, "trascrivi", return_value="Entra con SPID") as call:
                self.assertEqual(ns["trascrivi_frase"]([0.0], True), "Entra con SPID")
                self.assertEqual(ns["trascrivi_frase"]([0.0], False), "parakeet")   # captions: Parakeet, never the cloud
            call.assert_called_once()
            self.assertEqual(call.call_args.kwargs["lingua"], lang)
            ns["trascrivi"].assert_called_once()

    def test_fixed_language_without_cloud_uses_whisper(self):
        ns, log = ears(None, object(), "it")
        self.assertEqual(ns["motore"](), "whisper")
        self.assertEqual(ns["trascrivi_frase"]([0.0], True), "whisper")
        self.assertEqual(ns["whisper_servizio"].call_args.args[1], "it")
        ns["whisper_servizio"].return_value = None                            # Whisper still loading: Parakeet, no rereading
        self.assertEqual(ns["trascrivi_frase"]([0.0], True), "parakeet")

    def test_cloud_failure_falls_back_without_a_second_wait(self):
        ns, _ = ears(ELEVEN, object(), "it")
        with patch.object(cloud, "trascrivi", side_effect=cloud.Errore("HTTP 500")):
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "parakeet")
        ns, _ = ears(ELEVEN, None, "it", locale=False)
        with patch.object(cloud, "trascrivi", side_effect=cloud.Errore("URLError")):
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "")
            self.assertEqual(ns["trascrivi_frase"]([0.0], False), "")

    def test_empty_cloud_answer_falls_back(self):
        ns, log = ears(ELEVEN, object(), "it")
        with patch.object(cloud, "trascrivi", return_value=""):
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "parakeet")
        self.assertIn("stt_cloud_vuota", [c.args[0] for c in log.call_args_list])
        ns, _ = ears(ELEVEN, None, "it", locale=False)
        with patch.object(cloud, "trascrivi", return_value=""):
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "")

    def test_auto_without_parakeet_lets_the_cloud_detect(self):
        ns, _ = ears(ELEVEN, None, "auto", locale=False)
        self.assertEqual(ns["motore"](), "cloud")
        with patch.object(cloud, "trascrivi", return_value="Hello") as call:
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "Hello")
        self.assertIsNone(call.call_args.kwargs["lingua"])

    def test_language_choice(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            ns, _ = ears(ELEVEN, object(), "auto", tmp=tmp)
            self.assertEqual(ns["lingue_disponibili"](), ["auto", "it", "en"])
            self.assertTrue(ns["scegli_lingua"]("en"))
            self.assertEqual(ns["lingua"], "en")
            self.assertEqual(json.loads((Path(tmp) / "lingua.json").read_text()), {"lingua": "en"})
            self.assertFalse(ns["scegli_lingua"]("fr"))
        ns, _ = ears(None, object(), "auto", whisper_file=False)
        self.assertEqual(ns["lingue_disponibili"](), ["auto"])               # nothing can fix the language
        self.assertFalse(ns["scegli_lingua"]("it"))

    def test_ready(self):
        ns, _ = ears(ELEVEN, None, "it")
        with patch.object(cloud.config, "chiave", return_value="k"):
            self.assertTrue(ns["pronto"]())
        with patch.object(cloud.config, "chiave", return_value=None):
            self.assertFalse(ns["pronto"]())
        self.assertFalse(ears(None, None, "auto")[0]["pronto"]())

    def test_fillers_from_the_cloud(self):
        ns, _ = ears(ELEVEN, None, "it")
        with patch.object(cloud, "trascrivi", return_value="Mm mm."):
            self.assertEqual(ns["trascrivi_frase"]([0.0], True), "")


if __name__ == "__main__":
    unittest.main()
