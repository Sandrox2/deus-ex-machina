"""Fingerprint only the Python sources a running service keeps in memory."""
import hashlib
from pathlib import Path

SRC = Path(__file__).resolve().parent
SOURCES = {
    "voice": ("voice/voce_mcp.py", "voice/ascolto.py", "eyes/occhi.py", "eyes/segui.py"),
    "ears": ("ears/voce_stt.py", "ears/dettato.py", "ears/lettura.py", "ears/cloud.py", "hands/note_live.py", "router/mac_veloce.py"),
}


def revision(service, root=SRC):
    digest = hashlib.sha256()
    for path in ("config.py", "revision.py", *SOURCES[service]):
        digest.update(hashlib.sha256((root / path).read_bytes()).digest())
    return digest.hexdigest()
