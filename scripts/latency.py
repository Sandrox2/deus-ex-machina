"""Aggregate only. Never print transcripts or run commands from a log."""
from collections import Counter, defaultdict
from datetime import datetime
import argparse
import json
from pathlib import Path
import statistics
import sys
import os

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src/router"))
import mac_veloce as router


def report(rows):
    counts, times = Counter(), defaultdict(list)
    pending = []
    for row in rows:
        event, text = row["evento"], row["testo"]
        if event == "frase_arrivata":
            pending.append(row["t"])
        elif event == "ascolto_preso" and pending:
            if len(pending) == 1:
                times["queue (single)"].append((row["t"] - pending[0]) * 1000)
            pending.clear()
        elif event == "veloce":
            phrase, _, record = text.rpartition(" → ")
            try:
                sec, data = record.split("s ", 1)
                data = json.loads(data)
                ms = float(sec) * 1000
            except (ValueError, TypeError):
                counts["incomplete"] += 1
                continue
            if "anticipo" in data:
                counts["route " + data["via"]] += 1
                counts["partial " + data["anticipo"]] += 1
                times["decision " + data["anticipo"]].append(data["decisione_ms"])
                if data["gesto_ms"]:
                    times["action"].append(data["gesto_ms"])
            elif phrase:
                counts["old router"] += 1
                noop = (data.get("passi") or [{}])[0].get("azione") == "nessuna"
                if noop:
                    counts["old no action"] += 1
                    times["old matched" if data.get("anticipata") else "old unmatched"].append(ms)
                if router.percorso(phrase) == "claude":
                    counts["would bypass router"] += 1
                    if noop:
                        times["old delay on bypassed no-ops"].append(ms)
                    else:
                        counts["review changed decisions"] += 1
    for key, n in sorted(counts.items()):
        print(f"{key}: {n}")
    for key, samples in sorted(times.items()):
        print(f"{key}: n={len(samples)}, median={statistics.median(samples):.0f} ms, "
              f"p90={sorted(samples)[int(.9 * len(samples))]:.0f} ms")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", nargs="?", type=Path, default=Path(os.environ.get("VOCE_DATA") or ROOT / "data") / "voce_registro.jsonl")
    parser.add_argument("--start", type=datetime.fromisoformat, default=datetime.min)
    parser.add_argument("--end", type=datetime.fromisoformat, default=datetime.max)
    args = parser.parse_args()
    with args.log.open() as stream:
        report(row for row in map(json.loads, stream) if args.start <= datetime.fromtimestamp(row["t"]) < args.end)
