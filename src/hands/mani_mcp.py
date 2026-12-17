#!/usr/bin/env python3
"""Mani MCP bridge between Claude Code and the Cua Driver proxy. Standard library only.

Two jobs:
1. The emergency stop in the Voce menu. It is separate from the voice switch: Mani works in any Claude
   session, with or without voice. While ~/.cua-driver/mani.off exists every tool call is refused here, at
   once and without stopping the daemon, so no session loses its connection and releasing it is instant.
2. Survive the daemon. Stopping or expiring the daemon (24 hours at most) kills the driver's own proxy and
   used to disconnect Mani in every session. The bridge starts the daemon and the proxy again on the next
   request and replays the MCP handshake.

Launched by `cua-mani mcp`. Messages are one JSON object per line, passed through untouched.
"""
import json
import os
import subprocess
import sys
import threading
from pathlib import Path

HERE = Path(__file__).resolve().parent
OFF = Path(os.environ.get("MANI_OFF") or Path.home() / ".cua-driver/mani.off")
SPENTE = ("Mani bloccate dall'utente (menu di Voce, voce «Mani: controllo del Mac»). "
          "Le sblocca lui da quel menu o con `cua-mani on`.")
CADUTE = "Il driver delle mani si è fermato durante la richiesta. Riprova."


def proxy_command():
    if os.environ.get("MANI_CHILD"):  # tests
        return json.loads(os.environ["MANI_CHILD"])
    return ["/Applications/CuaDriver.app/Contents/MacOS/cua-driver", "mcp",
            "--socket", str(Path.home() / ".cua-driver/mani.sock")]


def ensure_daemon():
    if not os.environ.get("MANI_CHILD"):
        subprocess.run(["/bin/sh", str(HERE / "cua-mani"), "demone"], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=20)


class Bridge:
    def __init__(self, out):
        self.out = out
        self.lock = threading.Lock()   # output and bookkeeping
        self.child = None
        self.initialize = None         # the client's handshake, replayed to a new proxy
        self.initialized = None
        self.pending = set()           # request ids the current proxy still owes
        self.replays = 0

    def send(self, message):
        self.out.write(json.dumps(message, ensure_ascii=False) + "\n")
        self.out.flush()

    def read(self, child):
        for line in child.stdout:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            with self.lock:
                ident = message.get("id")
                if isinstance(ident, str) and ident.startswith("voce-replay-"):
                    continue           # answer to our own replayed handshake
                if "method" not in message:
                    self.pending.discard(ident)
                self.send(message)
        with self.lock:
            if self.child is child:
                self.child = None
                for ident in sorted(self.pending, key=str):
                    self.send({"jsonrpc": "2.0", "id": ident, "result": {
                        "isError": True, "content": [{"type": "text", "text": CADUTE}]}})
                self.pending.clear()

    def start(self, replay):
        ensure_daemon()
        child = subprocess.Popen(proxy_command(), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, text=True, bufsize=1)
        with self.lock:
            self.child = child
        threading.Thread(target=self.read, args=(child,), daemon=True).start()
        if replay and self.initialize:
            self.replays += 1
            self.write(child, {**self.initialize, "id": f"voce-replay-{self.replays}"})
            if self.initialized:
                self.write(child, self.initialized)
        return child

    @staticmethod
    def write(child, message):
        child.stdin.write(json.dumps(message, ensure_ascii=False) + "\n")
        child.stdin.flush()

    def handle(self, message):
        method, ident = message.get("method"), message.get("id")
        if method == "initialize":
            self.initialize = message
        elif method == "notifications/initialized":
            self.initialized = message
        if method == "tools/call" and OFF.exists():
            with self.lock:
                self.send({"jsonrpc": "2.0", "id": ident, "result": {
                    "isError": True, "content": [{"type": "text", "text": SPENTE}]}})
            return
        for attempt in (0, 1):
            with self.lock:
                child = self.child
            if child is None or child.poll() is not None:
                child = self.start(replay=method != "initialize")
            if ident is not None and method:
                with self.lock:
                    self.pending.add(ident)
            try:
                self.write(child, message)
                return
            except (BrokenPipeError, OSError):
                with self.lock:
                    self.pending.discard(ident)
                    if self.child is child:
                        self.child = None
        if ident is not None and method:
            with self.lock:
                self.send({"jsonrpc": "2.0", "id": ident, "error": {"code": -32000, "message": CADUTE}})


def main():
    bridge = Bridge(sys.stdout)
    for line in sys.stdin:
        try:
            message = json.loads(line)
        except ValueError:
            continue
        if isinstance(message, dict):
            bridge.handle(message)
    with bridge.lock:
        child = bridge.child
    if child and child.poll() is None:
        child.terminate()


if __name__ == "__main__":
    main()
