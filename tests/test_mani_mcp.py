"""The Mani bridge refuses tool calls while switched off and survives a restart of the driver proxy."""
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
for line in sys.stdin:
    m = json.loads(line)
    if m.get("params", {}).get("name") == "die":
        sys.exit(0)
    if "id" in m:
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"echo": m["method"]}}), flush=True)
'''


class BridgeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.off = Path(self.tmp.name) / "mani.off"
        fake = Path(self.tmp.name) / "fake.py"
        fake.write_text(FAKE)
        env = {**os.environ, "MANI_OFF": str(self.off), "MANI_CHILD": json.dumps([sys.executable, str(fake)])}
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
        self.assertEqual(self.ask("initialize")["result"], {"echo": "initialize"})
        self.assertEqual(self.ask("tools/call", name="click")["result"], {"echo": "tools/call"})

        self.off.write_text("")
        refused = self.ask("tools/call", name="click")["result"]
        self.assertTrue(refused["isError"])
        self.assertIn("bloccate", refused["content"][0]["text"])
        self.assertEqual(self.ask("tools/list")["result"], {"echo": "tools/list"})  # still connected while off

        self.off.unlink()
        self.assertEqual(self.ask("tools/call", name="click")["result"], {"echo": "tools/call"})

        dropped = self.ask("tools/call", name="die")["result"]  # the proxy dies with a request pending
        self.assertTrue(dropped["isError"])
        # A new proxy is started, the handshake replayed without a second answer to the client.
        self.assertEqual(self.ask("tools/call", name="click")["result"], {"echo": "tools/call"})


if __name__ == "__main__":
    unittest.main()
