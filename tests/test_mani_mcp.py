"""The Mani bridge answers the eyes itself, refuses tool calls while switched off, survives a restart of the driver proxy and stops before
a step that cannot be undone."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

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


class BridgeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.off = Path(self.tmp.name) / "mani.off"
        fake = Path(self.tmp.name) / "fake.py"
        fake.write_text(FAKE)
        env = {**os.environ, "MANI_OFF": str(self.off), "MANI_CHILD": json.dumps([sys.executable, str(fake)]),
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


if __name__ == "__main__":
    unittest.main()
