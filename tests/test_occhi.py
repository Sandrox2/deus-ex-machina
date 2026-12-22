"""The scene travels with each phrase: compact, trimmed of secrets, and never blocking the phrase."""
import asyncio
import collections
import ast
import json
import queue
import sys
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

SRC = Path(__file__).resolve().parents[1] / "src"
sys.path.insert(0, str(SRC / "eyes"))
import occhi


def functions(file, names, **ns):
    path = SRC / file
    body = [node for node in ast.parse(path.read_text()).body if getattr(node, "name", "") in names]
    exec(compile(ast.Module(body=body, type_ignores=[]), str(path), "exec"), ns)
    return ns


VIDEO = {"etichetta": "GPT-Live 1.2 is here", "ruolo": "link", "token": "s00000001:5", "pid": 412, "window_id": 7}


class Eyes(unittest.TestCase):
    def run_scene(self, fields, windows):
        def fake(cmd, **_):
            if cmd[0] == "/usr/bin/osascript":
                return SimpleNamespace(returncode=0, stdout=occhi.SEP.join(fields) + "\n")
            return SimpleNamespace(returncode=0, stdout=json.dumps({"windows": windows}))
        with patch.object(occhi.subprocess, "run", side_effect=fake):
            return occhi.scena()

    def test_scene(self):
        windows = [{"app_name": "Note", "layer": 0, "is_on_screen": True, "z_index": 2},
                   {"app_name": "Safari", "layer": 0, "is_on_screen": True, "z_index": 5},
                   {"app_name": "Dock", "layer": 20, "is_on_screen": True, "z_index": 9}]
        s = self.run_scene(["Safari", "com.apple.Safari", "YouTube", "campo di testo", "Cerca", "x" * 500,
                            "https://www.youtube.com/results?search_query=segreto#t=3"], windows)
        line = occhi.descrivi(s)
        self.assertIn("davanti Safari, finestra «YouTube»", line)
        self.assertIn("scheda www.youtube.com/results", line)
        self.assertNotIn("segreto", line)                     # query strings can carry tokens
        self.assertIn("a fuoco campo di testo «Cerca»", line)
        self.assertIn("(500 caratteri in tutto)", line)
        self.assertLess(len(line), 700)
        self.assertTrue(line.endswith("altre finestre visibili Note"))  # front first, system layers left out

    def test_partial_and_empty(self):
        self.assertEqual(occhi.descrivi({}), "")
        self.assertEqual(occhi._indirizzo("http://127.0.0.1:18770/"), "")   # the microphone page is not a place
        self.assertEqual(occhi._indirizzo("file:///Users/x/secret.txt"), "")
        with patch.object(occhi.subprocess, "run", side_effect=OSError("no permission")):
            self.assertEqual(occhi.scena(), {})
        s = self.run_scene(["Terminal", "com.apple.Terminal", "", "", "", "", ""], [])
        self.assertEqual(occhi.descrivi(s), "davanti Terminal")

    def test_phrase_carries_scene(self):
        log = Mock()
        ns = functions("voice/voce_mcp.py", {"prendi_frasi", "ricevi", "svuota", "scena_della_frase", "guarda_per_la_frase",
                                             "fatte_sul_mac", "detta"},
                       asyncio=asyncio, queue=queue, time=time, threading=threading, registra=log,
                       richieste=queue.Queue(), ultima_scena=None, fatte=collections.deque(maxlen=5), suonato=False,
                       seguito=SimpleNamespace(acceso=False),
                       occhi=SimpleNamespace(scena=lambda: {"app": "Note"}, descrivi=lambda s: "davanti Note",
                                             chiesto=occhi.chiesto, elenca=occhi.elenca, foto=lambda: b"jpeg",
                                             vuole_vedere=occhi.vuole_vedere, vuole_guida=occhi.vuole_guida,
                                             a_schermo=lambda nome: [dict(VIDEO, punti=90, visibile=True)]))
        ns["guarda_per_la_frase"]()
        ns["richieste"].put("chiudi questa")
        def take():
            return asyncio.run(ns["prendi_frasi"](0))
        self.assertEqual(take(), ["chiudi questa\n[Scena mentre parlava: davanti Note]"])
        self.assertIsNone(take())
        logged = " ".join(str(c) for c in log.call_args_list)
        self.assertNotIn("davanti Note", logged)              # the scene stays out of the log on disk

        ns["occhi"].scena = lambda: time.sleep(5)             # eyes that hang must not hold the phrase
        ns["guarda_per_la_frase"]()
        ns["richieste"].put("apri Safari")
        start = time.monotonic()
        self.assertEqual(take(), ["apri Safari"])
        self.assertLess(time.monotonic() - start, 1.5)

        ns["occhi"].scena = lambda: {}                        # what the router did alone reaches Claude once
        ns["fatte"].append((time.monotonic(), "Apri Safari", "safari"))
        ns["fatte"].append((time.monotonic() - 300, "Scorri", "scroll"))
        ns["richieste"].put("fai il login")
        self.assertEqual(take(), ["fai il login\n[Eseguite sul Mac senza passare da te, "
                                  "prima di questa frase: «Apri Safari» (safari)]"])
        ns["richieste"].put("grazie")
        self.assertEqual(take(), ["grazie"])

        ns["occhi"].scena = lambda: {"app": "Safari"}         # a named thing already on screen comes with the phrase
        ns["occhi"].descrivi = lambda s: "davanti Safari"
        ns["guarda_per_la_frase"]("Apri GPT Live 1.2")
        ns["richieste"].put("Apri GPT Live 1.2")
        self.assertEqual(take(), ["Apri GPT Live 1.2\n[Scena mentre parlava: davanti Safari; "
                                  "a schermo per «GPT Live 1.2»: 1) link «GPT-Live 1.2 is here»]"])
        self.assertNotIn("is here", " ".join(str(c) for c in log.call_args_list))   # what is on screen stays off disk

        ns["guarda_per_la_frase"]("Guarda lo schermo")        # asked to look: the picture comes with the phrase
        ns["richieste"].put("Guarda lo schermo")
        text, picture = take()
        self.assertEqual(picture, b"jpeg")
        self.assertIn("[Qui sotto lo schermo com'era mentre parlava.]", text)
        ns["occhi"].foto = lambda: None
        ns["guarda_per_la_frase"]("Guarda lo schermo")
        ns["richieste"].put("Guarda lo schermo")
        self.assertIn("Immagine dello schermo non riuscita", take()[0])

    def test_asked_to_look_or_to_follow(self):
        def check(asked, yes, no):
            for phrase in yes:
                self.assertTrue(asked(phrase), phrase)
            for phrase in no:
                self.assertFalse(asked(phrase), phrase)
        check(occhi.vuole_vedere,
              ("guarda il mac", "Guarda lo schermo.", "guarda", "Guarda un attimo", "ok guarda qui", "cosa vedi?", "lo vedi?",
               "Dai un'occhiata a questa pagina", "Che cosa c'è sullo schermo?", "leggi questa mail", "guarda cosa c'è scritto",
               "vedi se questo è giusto", "riesci a vedere lo schermo?", "guarda cosa sto facendo", "cosa c'è in questa pagina?",
               "Look at my screen", "what do you see", "Seguimi, ti faccio vedere", "guarda cosa faccio"),
              ("Guarda, secondo me dobbiamo cambiare strada", "guarda la posta", "apri Safari", "vedi tu", "ci vediamo domani",
               "guarda il calendario di domani", "chiudi la finestra", "aggiorna la pagina", "guarda cosa ho domani",
               "cosa c'è nel calendario?", "guarda cosa c'è in agenda", "devo vedere Marco questa sera", "se lo vedi domani diglielo",
               "vedi di mandare questa mail domani", "cerca di vedere se c'è posto questa sera", "vedi che poi se ne accorgono"))
        check(occhi.vuole_guida,
              ("seguimi", "Seguimi nel fare questa cosa", "seguimi su questa pagina", "segui passo passo quello che sto facendo",
               "mi segui mentre compilo?", "segui quello che faccio", "follow me", "guarda come faccio"),
              ("seguimi su LinkedIn", "guarda qui", "di seguito", "chi segue il progetto?", "hai capito, mi segui?",
               "segui quello che c'è scritto nel file", "segui cosa dice la mail", "mi segui nel ragionamento?", "follow me on X"))
        check(occhi.basta_guida,
              ("basta così, quanti passi hai visto?", "ok basta", "Basta, grazie.", "ho finito", "Ho finito, grazie",
               "smetti di seguirmi", "puoi smettere di guardare", "fermati", "stop, torna indietro", "non seguirmi più",
               "grazie, basta così", "perfetto, per me basta così", "direi che basta così.", "abbiamo finito per oggi", "smetti pure"),
              ("ci basta questo file", "quando ha finito di caricare dimmelo", "e poi apro la mail", "basta cliccare su salva?",
               "no, basta premere invio", "basta così?", "ho finito di compilare il primo campo, e adesso?", "quando ho finito ti chiamo",
               "ecco, basta andare nelle impostazioni, poi?", "smetti di parlare", "abbiamo finito il budget?",
               "non basta così, manca un campo", "non ho finito", "grazie, e adesso?"))

    def test_asked_name(self):
        for phrase, name in (("Apri GPT Live 1.2", "GPT Live 1.2"), ("Ok, apri il video di GPT Live 1.2, per favore", "GPT Live 1.2"),
                             ("Clicca su Iscrizioni", "Iscrizioni"), ("Vai all'inizio", "inizio"), ("Aprimi Home", "Home")):
            self.assertEqual(occhi.chiesto(phrase), name)
        for phrase in ("Come va?", "apri", "Apri il 2", "Scorri giù",
                       "Apri il report di ieri sera che mi ha mandato Marco e dimmi cosa dice"):
            self.assertIsNone(occhi.chiesto(phrase), phrase)
        self.assertEqual(occhi.somiglia("GPT Live 1.2", "GPT-Live 1.2 is here 1 minuto e 43 secondi"), 90)
        self.assertEqual(occhi.somiglia("GPT Live 1.2", "GPT-6.3 Astra for Developers"), 0)
        self.assertEqual(occhi.somiglia("GPT Life 1.2", "GPT-Live 1.2 is here"), 60)   # one word misheard: a candidate, not a click
        self.assertEqual(occhi.somiglia("play", "Multiplayer"), 0)
        self.assertEqual(occhi.somiglia("perché", "Perche"), 100)
        self.assertEqual(occhi.chiesto("Ok, vai sul mio profilo e aggiorna la pagina"), "mio profilo")
        self.assertEqual(occhi.somiglia("mio profilo", "Il tuo profilo"), 80)

    def on_screen(self, name, elements, windows=None, front="412" + occhi.SEP + "YouTube"):
        windows = windows if windows is not None else [
            {"pid": 412, "window_id": 7, "layer": 0, "title": "YouTube", "bounds": {"x": 0, "y": 0, "width": 1400, "height": 800}}]
        calls = []

        def fake(cmd, **_):
            calls.append(cmd)
            if cmd[0] == "/usr/bin/osascript":
                return SimpleNamespace(returncode=0, stdout=front + "\n")
            return SimpleNamespace(returncode=0, stdout=json.dumps(
                {"windows": windows} if "list_windows" in cmd else {"elements": elements}))
        with patch.object(occhi.subprocess, "run", side_effect=fake):
            return occhi.a_schermo(name, sessione="prova"), calls

    def test_on_screen(self):
        link = {"role": "AXLink", "label": "GPT-Live 1.2 is here 1 minuto e 43 secondi", "actions": ["AXPress"],
                "url": "https://example.com/watch?v=1", "frame": {"x": 900, "y": 300, "w": 190, "h": 26}, "element_token": "s00000001:5"}
        twin = dict(link, frame={"x": 900, "y": 120, "w": 190, "h": 170}, element_token="s00000001:4")   # the thumbnail
        heading = dict(link, role="AXHeading", actions=["AXShowMenu"])
        other = {"role": "AXLink", "label": "GPT-6.3 Astra for Developers", "actions": ["AXPress"],
                 "url": "https://example.com/watch?v=2", "frame": {"x": 100, "y": 300, "w": 190, "h": 26}, "element_token": "s00000001:9"}
        found, calls = self.on_screen("GPT Live 1.2", [heading, twin, link, other])
        self.assertEqual([(c["ruolo"], c["punti"], c["visibile"]) for c in found], [("link", 90, True)])
        self.assertEqual((found[0]["pid"], found[0]["window_id"]), (412, 7))
        self.assertIn('"session": "prova"', calls[-1][-1])     # the element reference lives in the caller's session
        self.assertEqual(occhi.unico(found), found[0])
        self.assertIn("1) link «GPT-Live 1.2 is here", occhi.elenca("GPT Live 1.2", found))
        self.assertEqual(occhi.elenca("Pippo", []), "a schermo niente che si chiami «Pippo»")

        same = dict(other, label="GPT Live 1.2 reaction", url="https://example.com/watch?v=3", element_token="s00000001:11")
        found, _ = self.on_screen("GPT Live 1.2", [link, same])
        self.assertEqual(len(found), 2)
        self.assertIsNone(occhi.unico(found))                  # two things with that name: never a guess
        below = dict(same, frame={"x": 100, "y": 2300, "w": 190, "h": 26})
        found, _ = self.on_screen("GPT Live 1.2", [below, link])
        self.assertEqual(occhi.unico(found)["token"], "s00000001:5")   # the one in view wins over one far down the page
        self.assertIn("(fuori vista, nella pagina)", occhi.elenca("GPT Live 1.2", found))
        found, _ = self.on_screen("GPT Life 1.2", [link])
        self.assertEqual(found[0]["punti"], 60)
        self.assertIsNone(occhi.unico(found))

        with patch.object(occhi.subprocess, "run", side_effect=lambda cmd, **_: SimpleNamespace(
                returncode=0, stdout="412" + occhi.SEP + "YouTube\n" if cmd[0] == "/usr/bin/osascript" else json.dumps(
                    {"windows": [{"pid": 412, "window_id": 7, "layer": 0, "title": "YouTube"}]} if "list_windows" in cmd
                    else {"code": "window_id_not_found"}))):
            self.assertRaises(ValueError, occhi.a_schermo, "GPT Live 1.2")   # unread is not "nothing on screen"

        mic = [{"pid": 412, "window_id": 7, "layer": 0, "title": "Voce · Claude", "bounds": {}}]
        self.assertEqual(self.on_screen("Chiudi", [dict(link, label="Chiudi")], mic, "412" + occhi.SEP + "Voce · Claude")[0], [])
        two = [{"pid": 412, "window_id": 7, "layer": 0, "title": "A"}, {"pid": 412, "window_id": 8, "layer": 0, "title": "B"}]
        self.assertEqual(self.on_screen("GPT Live 1.2", [link], two, "412" + occhi.SEP)[0], [])   # which window? none


if __name__ == "__main__":
    unittest.main()
