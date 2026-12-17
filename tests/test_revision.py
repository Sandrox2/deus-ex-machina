from pathlib import Path
import tempfile
import unittest

from src.revision import revision, SOURCES


class Revision(unittest.TestCase):
    def test_stale_service(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        for path in ["config.py", "revision.py", *SOURCES["voice"], *SOURCES["ears"]]:
            (root / path).parent.mkdir(exist_ok=True)
            (root / path).write_text("v1")
        ears = revision("ears", root)
        voice = revision("voice", root)
        (root / "router/mac_veloce.py").write_text("v2")
        self.assertNotEqual(revision("ears", root), ears)
        self.assertEqual(revision("voice", root), voice)
        (root / "config.py").write_text("v2")
        self.assertNotEqual(revision("voice", root), voice)
