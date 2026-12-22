"""«Follow me»: one step for each thing the user does, never what they type, and nothing left running."""
import sys
import unittest
import unittest.mock
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src/eyes"))
import segui


class Hands:
    """The user's input counters and the screen, as the watcher reads them."""
    def __init__(self):
        self.done = {"clic": 0, "tasti": 0, "scorri": 0}
        self.quiet = {"clic": 99.0, "tasti": 99.0, "scorri": 99.0}
        self.pixels, self.shots = 0, 0

    def gesti(self):
        return dict(self.done)

    def quiete(self, nome):
        return self.quiet[nome]

    def schermo(self):
        self.shots += 1
        return b"jpeg %d" % self.shots, bytes([self.pixels]) * 300

    def scena(self):
        return f"davanti Prova {self.pixels}"


class Follow(unittest.TestCase):
    def setUp(self):
        self.now, self.hands = 100.0, Hands()
        self.follow = segui.Seguito(self.hands, lambda: self.now)
        self.enterContext(unittest.mock.patch.object(segui.threading, "Thread"))   # rounds are driven by hand
        self.follow.avvia()
        self.now += 5

    def rounds(self, seconds):
        for _ in range(round(seconds * 10)):
            self.follow.giro()
            self.now += 0.1

    def act(self, kind, pixels=None):
        self.hands.done[kind] += 1
        self.hands.pixels = self.hands.pixels + 60 if pixels is None else pixels

    def test_a_step_needs_an_action_and_a_new_screen(self):
        self.rounds(5)
        self.assertEqual((self.hands.shots, self.follow.pronto()), (0, False))   # nothing done: not even one picture
        self.act("clic")
        self.rounds(2)
        text, pictures = self.follow.prendi()
        self.assertIn("ha cliccato: davanti Prova 60", text)
        self.assertEqual(len(pictures), 1)
        self.assertFalse(self.follow.pronto())
        self.now += 5
        self.act("clic", pixels=60)                                              # a click that changes nothing
        self.rounds(4)
        self.assertFalse(self.follow.pronto())

    def test_waits_for_the_end_of_the_typing(self):
        self.act("tasti")
        self.hands.quiet["tasti"] = 0.3
        self.rounds(4)
        self.assertEqual((self.hands.shots, self.follow.pronto()), (0, False))
        self.hands.quiet["tasti"] = 2.5
        self.rounds(2)
        self.assertIn("ha scritto", self.follow.prendi()[0])                     # that something was typed, not what

    def test_keeps_little(self):
        for i in range(15):
            self.act("scorri", pixels=(i * 50) % 250)
            self.rounds(4)
        text, pictures = self.follow.prendi()
        self.assertEqual((len(text.splitlines()), len(pictures)), (12, segui.FOTO))

    def test_a_screen_that_never_settles_is_looked_at_anyway(self):
        self.act("clic")
        for _ in range(45):
            self.hands.pixels = (self.hands.pixels + 60) % 250                   # a video
            self.follow.giro()
            self.now += 0.1
        self.assertTrue(self.follow.pronto())

    def test_ends_by_itself(self):
        with unittest.mock.patch.object(segui.time, "sleep", side_effect=lambda s: setattr(self, "now", self.now + 30)):
            self.follow._veglia(self.follow.turno)
        self.assertFalse(self.follow.acceso)
        old = self.follow.turno
        self.follow.avvia()
        self.follow._veglia(old)                                                     # the first watch ends, the second goes on
        self.assertTrue(self.follow.acceso)
        self.follow.ferma()
        self.assertFalse(self.follow.acceso or self.follow.pronto())

    def test_difference(self):
        self.assertEqual(segui.diverso(b"", b""), 1.0)
        self.assertEqual(segui.diverso(b"\x00" * 100, b"\x05" * 100), 0.0)       # noise of the compression
        self.assertEqual(segui.diverso(b"\x00" * 100, b"\x00" * 90 + b"\xff" * 10), 0.1)
