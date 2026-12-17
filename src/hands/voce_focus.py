"""Finestra visibile e coda vocale. Usa esclusivamente il demone limitato di Mani."""
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time


def mani(nome, **args):
    cmd = ["/Applications/CuaDriver.app/Contents/MacOS/cua-driver", "call",
           "--socket", str(Path.home() / ".cua-driver/mani.sock"), nome, json.dumps(args)]
    return json.loads(subprocess.check_output(cmd, timeout=2, stderr=subprocess.DEVNULL))


def davanti(pid, wid):
    esito = mani("bring_to_front", pid=pid, window_id=wid, session="voce-focus")
    verifica = esito.get("exact_window_effect", {})
    return all(verifica.get(k) for k in ("verified", "frontmost_ordinary", "target_visible_ordinary"))


def mostra(app=None, pid=None, wid=None):
    """Non indovinare una finestra alternativa se quella richiesta è sparita."""
    if pid and wid:
        return davanti(pid, wid)
    filtro = {"pid": pid} if pid else {"app": app}
    for tentativo in range(4):
        if tentativo:
            time.sleep(0.09)
        elenco = mani("list_windows", session="voce-focus", on_screen_only=True, **filtro)
        for w in elenco.get("windows", []):
            if w.get("layer", 0) != 0 or w.get("on_current_space") is False:
                continue
            if wid and w["window_id"] != wid:
                continue
            return davanti(w["pid"], w["window_id"])
    return False


def coda():
    conn = http.client.HTTPConnection("127.0.0.1", 18770, timeout=0.25)
    try:
        conn.request("GET", "/coda")
        r = conn.getresponse()
        return json.loads(r.read(1024)) if r.status == 200 else {}
    finally:
        conn.close()


def stessa_sessione(claude):
    pid = os.getppid()
    for _ in range(5):
        if pid == claude:
            return True
        if pid <= 1:
            break
        pid = int(subprocess.check_output(["ps", "-p", str(pid), "-o", "ppid="], timeout=0.4))
    return False


def ferma(motivo):
    # Non autorizza alcuna operazione. Claude deve rivalutare il gesto.
    print(json.dumps({"hookSpecificOutput": {"hookEventName":"PreToolUse",
                      "permissionDecision":"deny", "permissionDecisionReason":motivo}}))


def mac_libero():
    """Solo tempo di inattività, nessun accesso al contenuto dei tasti."""
    try:
        dati = subprocess.check_output(
            ["/usr/sbin/ioreg", "-r", "-c", "IOHIDSystem", "-d", "1"],
            timeout=0.3, stderr=subprocess.DEVNULL)
        valori = re.findall(rb'"HIDIdleTime"\s*=\s*(\d+)', dati)
        return bool(valori) and min(map(int, valori)) >= 2_000_000_000
    except (OSError, subprocess.SubprocessError):
        return False


def primo_piano(arg):
    """Il driver usa background di default. Rispetta gli override dei singoli passi."""
    modo = arg.get("delivery_mode", "background")
    if "steps" not in arg:
        return modo == "foreground"
    for passo in arg["steps"]:
        if not isinstance(passo, dict):
            continue
        op = passo.get("args", passo)
        if "tool" not in passo:
            op = next((v for k, v in passo.items()
                       if k not in ("wait_for", "expect") and isinstance(v, dict)), None)
        if isinstance(op, dict) and op.get("delivery_mode", modo) == "foreground":
            return True
    return False


def gestisci(dati):
    nome = dati["tool_name"]
    arg = dati["tool_input"]
    dopo = dati["hook_event_name"] == "PostToolUse"
    if nome == "Bash" and not re.fullmatch(r"\s*(?:/bin/)?sleep\s+\d+(?:\.\d+)?\s*", arg.get("command", "")):
        return
    stato = coda()
    if not stato.get("attiva") or not stessa_sessione(stato.get("claude")):
        return
    if stato.get("in_attesa"):
        if not dopo:
            ferma("C'è una frase nuova. Prima del prossimo gesto leggi voce_ascolta(attesa_secondi=0).")
        return
    if nome == "Bash":
        ferma("Per attendere restando in ascolto usa voce_ascolta(attesa_secondi=2), poi verifica il risultato.")
        return
    if dopo:
        if not mac_libero():
            return
        risposta = dati.get("tool_response") or {}
        if isinstance(risposta, dict):
            pid = (risposta.get("structuredContent") or risposta).get("pid")
            if pid:
                if not mostra(pid=pid):
                    print("Controlla la finestra con list_windows e bring_to_front prima di proseguire.")
        return
    if nome.endswith(("__bring_to_front", "__launch_app")):
        return
    if not primo_piano(arg):
        return
    if not mac_libero():
        ferma("Input recente sul Mac o inattività non verificata. Usa background sulla finestra identificata, senza rubare il focus. Se il gesto richiede il primo piano, aspetta.")
        return
    pid, wid = arg.get("pid"), arg.get("window_id")
    if not (pid and wid):
        return
    try:
        visibile = mostra(pid=pid, wid=wid)
    except (OSError, ValueError, subprocess.SubprocessError):
        visibile = False
    if not visibile:
        ferma("Il gesto non è partito. Verifica app e finestra con list_windows: il primo piano non è confermato.")
    elif coda().get("in_attesa"):
        ferma("L'utente ha parlato mentre cambiava la finestra. Leggi voce_ascolta(attesa_secondi=0) prima di agire.")


if __name__ == "__main__":
    try:
        gestisci(json.load(sys.stdin))
    except (OSError, http.client.HTTPException, ValueError, KeyError, subprocess.SubprocessError):
        # Senza la sessione vocale locale resta il comportamento ordinario di Claude.
        pass
