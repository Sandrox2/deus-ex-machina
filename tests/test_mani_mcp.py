"""The Mani bridge answers the eyes itself, refuses tool calls while switched off, survives a restart of the driver proxy and stops before
a step that cannot be undone."""
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest.mock import patch

BRIDGE = Path(__file__).resolve().parents[1] / "src/hands/mani_mcp.py"
# A stand-in for `cua-driver mcp`: answers every request, and exits without answering the tool "die".
FAKE = r'''
import json, sys
TREE = {"app_name": "Safari", "pid": 4242, "window_id": 7, "snapshot_id": "s0000000a", "tree_markdown":
        '- [0] AXWindow "Domanda"\n  - [5] AXButton "Invia domanda" [actions=[press]]\n'
        '  - [6] AXButton "Salva bozza" [actions=[press]]\n  - [7] AXTextField "Invia a" = "" [actions=[press]]\n'}
for line in sys.stdin:
    m = json.loads(line)
    params = m.get("params", {})
    if params.get("name") == "run_steps" and "scrivi" in params.get("arguments", {}).get("session", ""):
        result = {"ok": True, "steps": [{"ok": True, "message": "Inserted", "target": {"window": {"pid": 4242, "window_id": 7}}}]}
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"content": [{"type": "text", "text": json.dumps(result)}],
                          "structuredContent": result}}), flush=True)
        continue
    if params.get("name") == "die":
        sys.exit(0)
    if "id" not in m:
        continue
    if m["method"] == "tools/list":
        result = {"tools": [{"name": "click", "inputSchema": {"type": "object", "properties": {}}},
                            {"name": "list_windows", "inputSchema": {"type": "object", "properties": {}}}]}
    elif params.get("name") == "get_window_state":
        result = {"content": [{"type": "text", "text": json.dumps(TREE)}]}
    else:
        result = {"echo": m["method"]}
        if "arguments" in params:
            result["args"] = params["arguments"]
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": result}), flush=True)
'''

# A stand-in for `cua-driver call run_steps`: the field of the window holds "ciao mondo"; "illeggibile" stands for no field to read.
CALL = r'''
import json, sys
m = json.load(sys.stdin)
cerca = m["steps"][0]["expect"]["value_contains"]
assert m["session"] == "rilettura" and m["pid"] == 4242
ok = "ciao mondo".endswith(cerca)
code = "not_found" if cerca == "illeggibile" else "unexpected_state"
print(json.dumps({"ok": ok, "steps": [{"ok": ok} if ok else {"ok": ok, "code": code}]}))
'''


class BridgeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.off = Path(self.tmp.name) / "mani.off"
        fake = Path(self.tmp.name) / "fake.py"
        fake.write_text(FAKE)
        call = Path(self.tmp.name) / "call.py"
        call.write_text(CALL)
        self.queue = {}                    # what the voice server of these tests says; the real one is never asked
        test = self

        class Voice(BaseHTTPRequestHandler):
            def do_GET(self):
                body = json.dumps(test.queue).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_):
                pass
        self.voice = HTTPServer(("127.0.0.1", 0), Voice)
        threading.Thread(target=self.voice.serve_forever, daemon=True).start()
        self.addCleanup(self.voice.server_close)
        self.addCleanup(self.voice.shutdown)
        env = {**os.environ, "VOCE_PORTA": str(self.voice.server_port), "MANI_CALL": json.dumps([sys.executable, str(call)]), "MANI_OFF": str(self.off), "MANI_CHILD": json.dumps([sys.executable, str(fake)]),
               "MANI_DAVANTI": json.dumps({"pid": 4242, "window_id": 7, "app_name": "Safari"})}
        self.bridge = subprocess.Popen([sys.executable, str(BRIDGE)], stdin=subprocess.PIPE,
                                       stdout=subprocess.PIPE, text=True, env=env)
        self.ident = 0

    def tearDown(self):
        self.bridge.stdin.close()
        self.bridge.wait(timeout=5)
        self.bridge.stdout.close()
        self.tmp.cleanup()

    def ask(self, method, **params):
        self.ident += 1
        self.bridge.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.ident, "method": method, "params": params}) + "\n")
        self.bridge.stdin.flush()
        answer = json.loads(self.bridge.stdout.readline())
        self.assertEqual(answer["id"], self.ident)
        return answer

    def test_switch_and_restart(self):
        self.assertEqual(self.ask("initialize")["result"]["echo"], "initialize")
        self.assertEqual(self.ask("tools/call", name="click")["result"], {"echo": "tools/call"})

        self.off.write_text("")
        refused = self.ask("tools/call", name="click")["result"]
        self.assertTrue(refused["isError"])
        self.assertIn("bloccate", refused["content"][0]["text"])
        self.assertIn("tools", self.ask("tools/list")["result"])  # still connected while off

        self.off.unlink()
        self.assertEqual(self.ask("tools/call", name="click")["result"], {"echo": "tools/call"})

        dropped = self.ask("tools/call", name="die")["result"]  # the proxy dies with a request pending
        self.assertTrue(dropped["isError"])
        # A new proxy is started, the handshake replayed without a second answer to the client.
        self.assertEqual(self.ask("tools/call", name="click")["result"], {"echo": "tools/call"})


    def refused(self, name, **arguments):
        result = self.ask("tools/call", name=name, arguments=arguments)["result"]
        return result.get("isError") and "non si annulla" in result["content"][0]["text"]

    def test_eyes_answered_here(self):
        tools = self.ask("tools/list")["result"]["tools"]
        self.assertIn("guarda", [t["name"] for t in tools])
        self.off.write_text("")  # read only: the emergency stop does not apply to the eyes
        seen = self.ask("tools/call", name="guarda", arguments={})["result"]
        self.assertNotIn("echo", seen)  # never forwarded to the driver
        self.assertTrue(seen["content"][0]["text"].startswith("Scena adesso: "))

    def test_rules_reach_every_session(self):
        self.assertIn("ogni sessione", self.ask("initialize")["result"]["instructions"])

    def test_foreground_only_on_the_front_window(self):
        def sent(name, **arguments):
            result = self.ask("tools/call", name=name, arguments=arguments)["result"]
            return result["args"], "background" in json.dumps(result.get("content", []))
        # In front (window 7 of pid 4242): the gesture stays as asked.
        args, noted = sent("click", pid=4242, window_id=7, x=1, y=2, delivery_mode="foreground")
        self.assertEqual((args["delivery_mode"], noted), ("foreground", False))
        # Another window, even of the same app: background, and the answer says so.
        args, noted = sent("click", pid=4242, window_id=8, x=1, y=2, delivery_mode="foreground")
        self.assertEqual((args["delivery_mode"], noted), ("background", True))
        # Nothing asked: nothing touched.
        args, noted = sent("click", pid=9, window_id=9, x=1, y=2)
        self.assertEqual(("delivery_mode" in args, noted), (False, False))
        # The general mode of a batch is overridden step by step, in both forms of a step.
        args, noted = sent("run_steps", pid=9, window_id=9, delivery_mode="foreground", steps=[
            {"click": {"x": 1, "y": 2}}, {"tool": "scroll", "args": {"direction": "down"}},
            {"hotkey": {"keys": ["cmd", "a"], "pid": 4242, "window_id": 7}}])
        self.assertTrue(noted)
        self.assertEqual(args["steps"][0]["click"]["delivery_mode"], "background")
        self.assertEqual(args["steps"][1]["args"]["delivery_mode"], "background")
        self.assertNotIn("delivery_mode", args["steps"][2]["hotkey"])
        # A window brought forward on purpose in the same batch is then in front.
        args, noted = sent("run_steps", pid=9, window_id=9, delivery_mode="foreground", steps=[
            {"tool": "bring_to_front", "args": {"pid": 9, "window_id": 9}}, {"click": {"x": 1, "y": 2}}])
        self.assertEqual(("delivery_mode" in args["steps"][1]["click"], noted), (False, False))

    def test_a_phrase_not_read_yet_stops_the_next_gesture(self):
        def stopped(name, **arguments):
            result = self.ask("tools/call", name=name, arguments=arguments)["result"]
            return bool(result.get("isError")) and "voce_ascolta(attesa_secondi=0)" in result["content"][0]["text"]
        gestures = ("click", "type_text", "run_steps", "run_script", "launch_app", "bring_to_front", "browser_click", "kill_app")
        mine = {"claude": os.getpid(), "in_attesa": 1}                       # the bridge is a child of this process
        self.queue = {**mine, "frasi_in_attesa": 1}
        self.assertEqual([g for g in gestures if not stopped(g)], [])
        for reading in ("get_window_state", "list_windows", "verify_state", "zoom", "guarda", "end_session"):
            self.assertFalse(stopped(reading), reading)
        self.queue = mine                                                   # a voice server from before this field
        self.assertTrue(stopped("click"))
        self.queue = {**mine, "frasi_in_attesa": 0}                         # only the report of another job: no correction
        self.assertFalse(stopped("click"))
        self.queue = {**mine, "frasi_in_attesa": 1, "claude": 1}            # the voice is in another session
        self.assertFalse(stopped("click"))
        self.queue = {}
        self.assertFalse(stopped("click"))
        self.voice.shutdown()
        self.voice.server_close()                                           # no voice at all
        self.assertFalse(stopped("click"))

    def test_whose_session_it_is(self):
        sys.path.insert(0, str(BRIDGE.parent))
        import voce_focus
        above = {50: "40 /bin/sh", 40: "30 /Users/x/.local/bin/claude", 30: "20 -zsh", 20: "1 /opt/bin/claude"}
        with patch.object(voce_focus.os, "getppid", return_value=50), \
                patch.object(voce_focus.subprocess, "check_output", side_effect=lambda cmd, **_: above[int(cmd[2])] + "\n") as ps:
            self.addCleanup(voce_focus.stessa_sessione.cache_clear)
            voce_focus.stessa_sessione.cache_clear()
            self.assertTrue(voce_focus.stessa_sessione(40))
            self.assertFalse(voce_focus.stessa_sessione(20))       # a Claude started by another one has not its voice
            self.assertFalse(voce_focus.stessa_sessione(99))
            asked = ps.call_count
            self.assertFalse(voce_focus.stessa_sessione(99))       # asked before every gesture: looked up once
            self.assertEqual(ps.call_count, asked)

    def test_app_notes_arrive_once(self):
        def note(name, **arguments):
            result = self.ask("tools/call", name=name, arguments=arguments)["result"]
            return [c["text"] for c in result.get("content", []) if c["text"].startswith("Note per usare")]
        self.assertEqual(note("click", app="Un'app senza note"), [])
        first = note("list_windows", app="Notion")
        self.assertEqual(len(first), 1)
        self.assertIn("(notion.id)", first[0])
        self.assertEqual(note("launch_app", bundle_id="notion.id"), [])              # already given, by any of its names
        self.assertIn("com.apple.Notes", note("run_steps", steps=[{"click": {"app": "Note", "role": "button"}}])[0])
        self.assertIn("com.apple.Safari", note("get_window_state", app="safari")[0])
        self.ask("tools/call", name="die")                                           # answers lost: given again
        self.assertEqual(len(note("list_windows", app="Notion")), 1)

    def test_batch_that_ends_by_typing_is_read_back(self):
        def riletto(*steps, **arguments):
            result = self.ask("tools/call", name="run_steps", arguments={"session": "scrivi", "steps": list(steps), **arguments})["result"]
            self.assertEqual(result["content"][-1]["text"] if "rilettura" in result["structuredContent"] else None,
                             result["structuredContent"].get("rilettura"))
            return result["structuredContent"].get("rilettura", "")
        self.assertIn("contiene il testo", riletto({"type_text": {"text": "ciao mondo"}}))
        self.assertIn("contiene il testo", riletto({"click": {"x": 1, "y": 1}}, {"tool": "type_text", "args": {"text": "o mondo\n"}}))
        self.assertIn("non risulta", riletto({"type_text": {"text": "un altro"}}))
        self.assertIn("non rileggibile", riletto({"type_text": {"text": "illeggibile"}}))
        self.assertIn("non rileggibile", riletto({"type_text": {"text": "mondo"}}))        # too short to prove anything
        self.assertIn("non rileggibile", riletto({"type_text": {"text": "un altro\n"}}))   # the new line may have sent it
        # Something already looks at the result, or a key after the text may have emptied the field.
        self.assertEqual(riletto({"type_text": {"text": "altro"}}, observe={}), "")
        self.assertEqual(riletto({"type_text": {"text": "altro"}, "expect": {"text": "x"}}), "")
        self.assertEqual(riletto({"type_text": {"text": "altro"}}, {"press_key": {"key": "tab"}}), "")
        self.assertEqual(riletto({"click": {"x": 1, "y": 1}}), "")

    def test_irreversible_steps(self):
        self.ask("initialize")
        tools = {t["name"]: t for t in self.ask("tools/list")["result"]["tools"]}
        self.assertIn("conferma_utente", tools["click"]["inputSchema"]["properties"])
        self.assertNotIn("conferma_utente", tools["list_windows"]["inputSchema"]["properties"])

        self.ask("tools/call", name="get_window_state", arguments={"pid": 4242, "window_id": 7})
        self.assertTrue(self.refused("click", element_token="s0000000a:5"))
        self.assertFalse(self.refused("click", element_token="s0000000a:6"))
        self.assertFalse(self.refused("click", element_token="s0000000a:7"))   # a text field, whatever its name
        self.assertFalse(self.refused("click", element_token="s0000ffff:5"))   # a read the bridge never saw
        confirmed = self.ask("tools/call", name="click",
                             arguments={"element_token": "s0000000a:5", "conferma_utente": True})["result"]
        self.assertEqual(confirmed["args"], {"element_token": "s0000000a:5"})  # the flag is not passed on

        self.assertTrue(self.refused("run_steps", steps=[
            {"set_value": {"app": "Safari", "role": "textfield", "name": "Oggetto", "value": "x"}},
            {"click": {"role": "button", "name": "Conferma e invia"}}]))
        self.assertTrue(self.refused("run_steps", steps=[{"tool": "click", "args": {"element_token": "s0000000a:5"}}]))
        self.assertFalse(self.refused("run_steps", steps=[{"click": {"role": "button", "name": "Cancella filtri"}}]))
        self.assertTrue(self.refused("invoke_menu", pid=1, path=["File", "Sposta nel cestino"]))
        self.assertFalse(self.refused("invoke_menu", pid=1, path=["File", "Salva"]))
        self.assertTrue(self.refused("run_steps", app="Spark", steps=[{"hotkey": {"keys": ["cmd", "return"]}}]))
        self.assertTrue(self.refused("type_text", app="Messaggi", text="a domani\n"))
        self.assertFalse(self.refused("type_text", app="Messaggi", text="a domani"))
        self.assertTrue(self.refused("press_key", app="Messages", key="return"))
        self.assertFalse(self.refused("press_key", app="Note", key="return"))


class NotesTest(unittest.TestCase):
    def test_shipped_notes(self):
        files = sorted((BRIDGE.parents[2] / "skills/mani/app").glob("*.md"))
        self.assertTrue(files)
        for f in files:
            text = f.read_text()
            self.assertTrue(text.startswith("# "), f.name)
            self.assertLess(len(text), 2000, f"{f.name}: a note travels with an answer, keep it short")

    def test_bundle_id_from_the_executable(self):
        sys.path.insert(0, str(BRIDGE.parent))
        import mani_mcp
        with tempfile.TemporaryDirectory() as tmp:
            contents = Path(tmp) / "Una App.app/Contents"
            contents.mkdir(parents=True)
            (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "it.prova.app"}))
            self.assertEqual(mani_mcp.pacchetto(str(contents / "MacOS/Una App")), "it.prova.app")
            self.assertEqual(mani_mcp.pacchetto(str(contents / "Frameworks/X.app/Contents/MacOS/X")), "it.prova.app")
        self.assertEqual(mani_mcp.pacchetto("/usr/bin/python3"), "")


if __name__ == "__main__":
    unittest.main()
