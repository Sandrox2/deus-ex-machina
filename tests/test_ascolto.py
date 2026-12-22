"""Waiting in the background: the session is free, one wait at a time, and a notification never carries the user's words."""
import ast
import asyncio
import json
import os
import queue
import re
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

SRC = Path(__file__).resolve().parents[1] / "src"
sys.path[:0] = [str(SRC / "voice"), str(SRC / "eyes")]
import ascolto
import occhi

META = {ascolto.CAPACITA: {"extensions": {ascolto.ESTENSIONE: {}}}}
CONSTANTS = {"CEDUTA", "CEDUTA_RAGGIUNGIBILE", "IN_ASCOLTO", "CAMPANELLO", "CAMPANELLO_PASSI", "SOSTITUITO", "NESSUNA",
             "SENZA_CORREZIONI", "LUNGA", "PASSI"}
TOOLS = {"voce_ascolta", "voce_rispondi", "voce_chiudi"}


def server(**extra):
    """The listening part of voce_mcp.py with real functions and no microphone, page or protocol library."""
    tree = ast.parse((SRC / "voice/voce_mcp.py").read_text())
    names = {"prendi_frasi", "pausa", "ricevi", "svuota", "suona", "scena_della_frase", "fatte_sul_mac", "a_voce", "altrove", "cedi"}
    body = []
    for node in tree.body:
        if getattr(node, "name", "") in names | TOOLS:
            node.decorator_list = []
            body.append(node)
        elif isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") in CONSTANTS:
            body.append(node)
    ns = {"asyncio": asyncio, "queue": queue, "time": time, "threading": threading, "re": re, "ascolto": ascolto,
          "occhi": occhi, "Turno": ascolto.Turno, "registra": Mock(), "richieste": queue.Queue(), "risposte": queue.Queue(),
          "ultima_scena": None, "fatte": [], "suonato": False, "ultimo_preso": 0.0, "ultima_frase": "", "NOME": "Test",
          "avviato": threading.Event(), "ceduta": threading.Event(), "server": None, "avvia_pagina": Mock(),
          "Image": lambda data, format: ("image", data), "presenze": Mock(chiamata=Mock(return_value=False)),
          "seguito": SimpleNamespace(acceso=False, avvia=Mock(), ferma=Mock(), pronto=lambda: False, prendi=None)}
    ns["compiti"] = ascolto.Compiti(TOOLS, consegna=lambda r: {"content": r})
    exec(compile(ast.Module(body=body, type_ignores=[]), "voce_mcp.py", "exec"), ns)
    ns["avviato"].set()
    ns.update(extra)
    return ns            # the functions' own globals: replacing a name here changes what they call


async def call(ns, tool, *args, meta=META, **kw):
    return await ns["compiti"].chiama(tool, meta, lambda: ns[tool](*args, **kw))


async def finished(ns, task):
    for _ in range(100):
        state = ns["compiti"].chiesto(task["taskId"])
        if state["status"] != "working":
            return state
        await asyncio.sleep(0.01)
    raise AssertionError("still working")


class Listening(unittest.TestCase):
    def setUp(self):
        ascolto.Turno.adesso = None
        self.enterContext(patch.object(ascolto, "GRAZIA", 0.15))

    def test_quick_phrase_is_an_ordinary_result(self):
        async def go():
            ns = server()
            asyncio.get_running_loop().call_later(0.05, ns["richieste"].put, "ciao")
            self.assertEqual(await call(ns, "voce_ascolta"), "Test (a voce): ciao")
        asyncio.run(go())

    def test_the_notification_is_a_bell_without_words(self):
        async def go():
            ns = server()
            task = await call(ns, "voce_ascolta")
            self.assertEqual((task["resultType"], task["status"], task["ttlMs"]), ("task", "working", None))
            self.assertEqual(ns["compiti"].chiesto(task["taskId"])["status"], "working")
            ns["richieste"].put("sì, cancellala")
            done = await finished(ns, task)
            self.assertEqual(done["result"], {"content": ns["CAMPANELLO"]})
            self.assertNotIn("cancellala", json.dumps(done))                # consent never travels in a notification
            self.assertNotIn("Test", json.dumps(done))
            read = await call(ns, "voce_ascolta")                           # the words are read by an ordinary call
            self.assertTrue(read.startswith("Test (a voce): sì, cancellala"))
            self.assertIn("Adesso nessuno ascolta", read)
        asyncio.run(go())

    def test_phrase_at_the_edge_is_not_lost_in_a_notification(self):
        """The phrase is being read (the scene takes a moment) when the time in the foreground ends."""
        async def go():
            ns = server()

            async def slow():
                await asyncio.sleep(0.3)
                return ""
            ns["scena_della_frase"] = slow
            asyncio.get_running_loop().call_later(0.1, ns["richieste"].put, "sul filo")
            self.assertEqual(await call(ns, "voce_ascolta"), "Test (a voce): sul filo")
        asyncio.run(go())

    def test_one_wait_is_enough(self):
        async def go():
            ns = server()
            task = await call(ns, "voce_ascolta")
            self.assertEqual(await call(ns, "voce_ascolta"), ns["IN_ASCOLTO"])
            self.assertEqual(await call(ns, "voce_rispondi", "ecco"), "Detto. " + ns["IN_ASCOLTO"])
            self.assertEqual(ns["risposte"].get_nowait()[0], "ecco")
            ns["richieste"].put("a metà lavoro")
            self.assertEqual(await call(ns, "voce_ascolta", 0), "Test (a voce): a metà lavoro")
            await asyncio.sleep(0.1)
            self.assertEqual(ns["compiti"].chiesto(task["taskId"])["status"], "working")   # and it goes on listening
            await ns["voce_chiudi"]()
            self.assertEqual(ns["compiti"].chiesto(task["taskId"])["status"], "cancelled")
        asyncio.run(go())

    def test_a_pause_inside_a_job_waits_and_takes_nothing_away(self):
        async def go():
            ns = server()
            task = await call(ns, "voce_ascolta")
            before = time.monotonic()
            self.assertEqual(await call(ns, "voce_ascolta", 0.3), ns["SENZA_CORREZIONI"])   # not «close the turn»
            self.assertGreaterEqual(time.monotonic() - before, 0.3)
            self.assertEqual(ns["compiti"].chiesto(task["taskId"])["status"], "working")
            asyncio.get_running_loop().call_later(0.05, ns["richieste"].put, "no, l'altro")
            self.assertTrue((await call(ns, "voce_ascolta", 5)).startswith("Test (a voce): no, l'altro"))
            await ns["voce_chiudi"]()
        asyncio.run(go())

    def test_follow_me_survives_the_bell(self):
        async def go():
            seguito = SimpleNamespace(acceso=False, avvia=Mock(side_effect=lambda: setattr(seguito, "acceso", True)),
                                      ferma=Mock(side_effect=lambda: setattr(seguito, "acceso", False)),
                                      pronto=lambda: False, prendi=lambda: ("1) 2 s fa ha cliccato", [b"jpeg"]))
            ns = server(seguito=seguito)
            task = await call(ns, "voce_ascolta")
            seguito.acceso = True                                           # «seguimi» starts the watch as it arrives
            ns["richieste"].put("seguimi")
            await finished(ns, task)
            text, picture = await call(ns, "voce_ascolta")                  # what the bell tells Claude to call
            self.assertIn("1) 2 s fa ha cliccato", text)
            self.assertIn("continua con segui=true", text)
            self.assertEqual(picture, ("image", b"jpeg"))
            self.assertTrue(seguito.acceso)
            waiting = asyncio.ensure_future(call(ns, "voce_ascolta"))       # nothing waiting to be read: following ends
            await asyncio.sleep(0.05)
            self.assertFalse(seguito.acceso)
            parked = await waiting
            following = asyncio.ensure_future(call(ns, "voce_ascolta", segui=True))   # asked from the keyboard
            await asyncio.sleep(0.05)
            self.assertTrue(seguito.acceso)
            self.assertEqual((await finished(ns, parked))["result"], {"content": ns["SOSTITUITO"]})
            following.cancel()
            await asyncio.gather(following, return_exceptions=True)
        asyncio.run(go())

    def test_a_wait_nobody_reads_gives_way(self):
        async def go():
            ns = server()
            with patch.object(ascolto, "MUTO", 0.05):
                task = await call(ns, "voce_ascolta")
                await asyncio.sleep(0.1)                                    # the client no longer asks: closed, or gone
                ns["richieste"].put("ci sei?")
                self.assertEqual(await call(ns, "voce_ascolta"), "Test (a voce): ci sei?")
                self.assertEqual((await finished(ns, task))["result"], {"content": ns["SOSTITUITO"]})
        asyncio.run(go())

    def test_escape_leaves_no_wait_behind(self):
        async def go():
            ns = server()
            waiting = asyncio.ensure_future(call(ns, "voce_ascolta"))
            await asyncio.sleep(0.05)
            waiting.cancel()
            await asyncio.gather(waiting, return_exceptions=True)
            await asyncio.sleep(0.02)
            self.assertIsNone(ascolto.Turno.adesso)
            ns["richieste"].put("dopo Escape")
            self.assertEqual(ns["richieste"].qsize(), 1)
            self.assertEqual(await call(ns, "voce_ascolta"), "Test (a voce): dopo Escape")
        asyncio.run(go())

    def test_client_without_tasks(self):
        async def go():
            ns = server()
            self.assertEqual(await call(ns, "voce_ascolta", 1, meta={}), ns["NESSUNA"])
            ns["richieste"].put("prima del passaggio")
            ns["cedi"]()
            said = await call(ns, "voce_ascolta", meta={})
            self.assertIn("prima del passaggio", said)
            self.assertTrue(said.endswith(ns["CEDUTA"]))
        asyncio.run(go())

    def test_voice_goes_and_comes_back(self):
        async def go():
            ns = server()
            ns["avvia_pagina"].side_effect = lambda: (ns["ceduta"].clear(), ns["avviato"].set())
            task = await call(ns, "voce_ascolta")
            ns["cedi"]()
            await asyncio.sleep(0.1)
            state = ns["compiti"].chiesto(task["taskId"])
            self.assertEqual((state["status"], state["statusMessage"]), ("working", "La voce è in un'altra sessione"))
            ns["presenze"].qui.assert_called()                              # the menu can still find it
            ns["presenze"].chiamata.return_value = True
            await asyncio.sleep(0.2)
            ns["avvia_pagina"].assert_called()
            ns["richieste"].put("sono tornato")
            self.assertEqual((await finished(ns, task))["result"], {"content": ns["CAMPANELLO"]})
        asyncio.run(go())

    def test_state_told_to_the_app(self):
        async def go():
            ns = server()
            self.assertEqual(ascolto.stato(True, 60), "muta")
            self.assertEqual(ascolto.stato(True, 1), "lavora")              # the bell has just rung
            self.assertEqual(ascolto.stato(False, 60), "lavora")
            wait = asyncio.ensure_future(call(ns, "voce_ascolta"))
            await asyncio.sleep(0.03)
            self.assertEqual(ascolto.stato(False, 0), "ascolta")            # in the foreground the session looks busy
            task = await wait
            self.assertEqual(ascolto.stato(False, 9), "ascolta")            # still writing «In ascolto.»
            self.assertEqual(ascolto.stato(True, 9), "ascolta")
            self.assertEqual(ascolto.stato(False, 9), "lavora")             # woken by something typed in the terminal
            ns["compiti"].annulla(task["taskId"])
        asyncio.run(go())

    def test_who_can_wait(self):
        self.assertTrue(ascolto.sa_aspettare(META))
        for meta in (None, {}, {ascolto.CAPACITA: None}, {ascolto.CAPACITA: {}}, {ascolto.CAPACITA: {"extensions": {}}}):
            self.assertFalse(ascolto.sa_aspettare(meta))


class Sessions(unittest.TestCase):
    def test_only_waiting_sessions_can_be_chosen(self):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory())) / "sessioni"
        here, there = ascolto.Presenze(folder, 11), ascolto.Presenze(folder, 22)
        self.assertEqual(here.elenco(), [])
        there.qui()
        (folder / "33").touch()
        os.utime(folder / "33", (1, 1))                                     # a session that ended without saying so
        self.assertEqual(here.elenco(), [22])
        self.assertFalse((folder / "33").exists())
        self.assertFalse(here.passa(33) or here.passa(11))
        self.assertFalse(there.chiamata())
        self.assertTrue(here.passa(22))
        self.assertFalse(here.chiamata())
        self.assertTrue(there.chiamata())
        self.assertFalse(there.chiamata())                                  # said once
        there.via()
        self.assertEqual(here.elenco(), [])

    def test_name_and_state_of_a_session(self):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(ascolto, "SESSIONI", folder))
        (folder / "7.json").write_text(json.dumps({"name": "Un lavoro", "status": "idle"}))
        (folder / "8.json").write_text(json.dumps({"cwd": "/tmp/progetto", "status": "busy"}))
        (folder / "9.json").write_text("{")
        self.assertEqual(ascolto.sessione(7), {"nome": "Un lavoro", "ferma": True, "da": None})
        self.assertEqual(ascolto.sessione(8), {"nome": "progetto", "ferma": False, "da": None})
        for pid in (9, 10, None, "../7"):
            self.assertEqual(ascolto.sessione(pid), {"nome": "", "ferma": False, "da": None})
        (folder / "7.json").write_text(json.dumps({"name": "Un lavoro", "statusUpdatedAt": (time.time() - 40) * 1000}))
        self.assertAlmostEqual(ascolto.sessione(7)["da"], 40, delta=1)

    def test_what_it_is_working_on(self):
        ascolto.Turno.adesso = None

        def told(ferma, da, da_frase):
            return ascolto.racconta({"nome": "", "ferma": ferma, "da": da}, "apri la mail", da_frase)
        self.assertEqual(told(False, 11.0, 10.2), {"stato": "lavora", "frase": "apri la mail", "da": 10})
        self.assertEqual(told(False, 11.0, 12.0)["frase"], "apri la mail")   # the bell rang, then the session woke up
        self.assertEqual(told(False, 5.0, 900.0), {"stato": "lavora", "frase": "", "da": 5})    # typed in the terminal
        self.assertEqual(told(False, None, 30.0)["da"], 30)                  # a Claude Code that does not say since when
        self.assertEqual(told(True, 5.0, 900.0), {"stato": "muta", "frase": "", "da": 5})

    def test_status_and_choice_over_http(self):
        tree = ast.parse((SRC / "voice/voce_mcp.py").read_text())
        handler = [n for n in tree.body if getattr(n, "name", "") == "Gestore"]
        presenze = Mock(elenco=lambda: list(range(100, 130)), passa=Mock(return_value=True))
        ns = {"BaseHTTPRequestHandler": BaseHTTPRequestHandler, "json": json, "time": time, "ascolto": ascolto,
              "PID_CLAUDE": 1, "SOURCE_REVISION": "r", "presa_alle": 0.0, "ultima_pagina": 0.0, "ultimo_comando": 0.0,
              "ultimo_preso": time.monotonic(), "ultima_frase": "à" * 400, "richieste": queue.Queue(),
              "seguito": SimpleNamespace(acceso=False), "presenze": presenze, "cedi": Mock(), "registra": Mock()}
        http = ThreadingHTTPServer(("127.0.0.1", 0), BaseHTTPRequestHandler)
        ns["PORTA"] = http.server_port
        exec(compile(ast.Module(body=handler, type_ignores=[]), "voce_mcp.py", "exec"), ns)
        http.RequestHandlerClass = ns["Gestore"]
        threading.Thread(target=http.serve_forever, daemon=True).start()
        self.addCleanup(http.server_close)
        self.addCleanup(http.shutdown)

        def ask(path, data=None, **headers):
            request = urllib.request.Request(f"http://127.0.0.1:{http.server_port}{path}", data=data, headers=headers)
            try:
                return urllib.request.urlopen(request, timeout=2).read()
            except urllib.error.HTTPError as ex:
                ex.close()
                return ex.code
        with patch.object(ascolto, "sessione", return_value={"nome": "è" * 60, "ferma": False, "da": None}):
            body = ask("/coda")
            self.assertLess(len(body), 8192)                                # more than this and Voce.app ignores it
            state = json.loads(body)
            self.assertEqual((state["stato"], len(state["frase"]), len(state["sessioni"])), ("lavora", 90, 8))
            self.assertEqual(ask("/coda", Host="evil.example:80"), 403)     # a page whose name points to this Mac
        self.assertEqual(json.loads(ask("/passa/123", b"")), {"ok": True})
        self.assertEqual(json.loads(ask("/passa/../1", b"")), {"ok": False})
        self.assertEqual(ask("/passa/123", b"", Origin=f"http://127.0.0.1:{http.server_port}"), 403)
        self.assertEqual(ask("/passa/123", b"", Host="evil.example"), 403)
        presenze.passa.assert_called_once_with(123)
        # A phrase becomes visible only with its own scene, and arrives even when the eyes fail.
        ns["guarda_per_la_frase"] = Mock(side_effect=lambda phrase: self.assertTrue(ns["richieste"].empty()))
        self.assertEqual(json.loads(ask("/richiesta", b'{"testo": "seguimi"}')), {"ok": True})
        self.assertEqual(ns["richieste"].get_nowait(), "seguimi")
        ns["guarda_per_la_frase"] = Mock(side_effect=OSError)
        self.assertEqual(json.loads(ask("/richiesta", b'{"testo": "ciao"}')), {"ok": True})
        self.assertEqual(ns["richieste"].get_nowait(), "ciao")
