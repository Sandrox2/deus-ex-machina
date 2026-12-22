"""Dictation while it is being spoken: which words can be written already, and which must wait.

Parakeet reads the whole open part again at every pass and corrects itself as more words arrive. Writing every guess
would make the text flicker where the user is reading it, so:
1. a new word is written when two passes in a row agree on it and its sound is really over;
2. a word already written changes only when three passes in a row say the same other word;
3. its punctuation and capitals follow the same rule, and only near the end: further back they wait;
4. the reading at the release of the key settles everything, on the whole of the last half minute: the text left in
   the field is the one a single reading of the finished dictation gives.
In a long dictation a finished sentence is closed, so a pass always reads a few seconds and stays quick.
Only the standard library; the transcriber is passed in. Neither audio nor text is written to disk.
"""
import re
from array import array
from math import sqrt

HZ = 16000
MARGINE = 0.2      # seconds between the end of a word and the end of the audio: before that it may still be growing
NUOVE = 2          # passes that must agree on a new word
CAMBI = 3          # passes that must agree before a written word changes
VICINE = 6         # words from the end whose punctuation is still corrected while speaking
LUNGO = 8.0        # seconds of open audio after which a finished sentence is closed
RESTO = 3.0        # seconds that stay open after a cut: with less context Parakeet mistakes the language
MASSIMO = 30.0     # the longest single reading; nobody ends a sentence for that long: cut between two words
SILENZIO = 0.003   # level under which nothing new has been said
CODA = ".,;:!?…"


def norma(parola: str) -> str:
    return re.sub(r"[^\w]", "", parola.casefold()) or parola


def parole_di(risultato) -> list:
    """(word, start, end) from a Parakeet result. A token that begins with a space begins a word."""
    parole = []
    for frase in risultato.sentences:
        for pezzo in frase.tokens:
            if pezzo.text.startswith(" ") or not parole:
                parole.append([pezzo.text.strip(), float(pezzo.start), float(pezzo.end)])
            else:
                parole[-1][0] += pezzo.text
                parole[-1][2] = float(pezzo.end)
    return [tuple(p) for p in parole if p[0]]


def livello(audio) -> float:
    return sqrt(sum(x * x for x in audio) / len(audio)) if len(audio) else 0.0


class Dettato:
    """One dictation, from the press of the key to its release. `trascrivi(audio)` returns [(word, start, end)], or
    None when it failed."""

    def __init__(self, trascrivi):
        self.trascrivi = trascrivi
        self.audio = array("f")                          # all of it, 16 kHz mono, until the end
        self.aperto = 0                                  # sample where the open part begins
        self.letti = 0                                   # samples some pass has already read
        self.chiuse = []                                 # (first sample, text) of the sentences closed so far
        self.scritte = []                                # words of the open part already shown
        self.storia = []                                 # words of the last passes on the open part
        self.passi = 0

    def aggiungi(self, campioni: bytes):
        self.audio.frombytes(campioni)

    def passo(self) -> str:
        """Reads the open part once more. Returns the whole text that can be shown now."""
        if self._fermo():
            return self.testo()
        aperta = self.audio[self.aperto:]
        parole = self.trascrivi(aperta)
        if parole is None:
            return self.testo()
        self.passi += 1
        self.letti = len(self.audio)
        self._stabilizza(parole, len(aperta) / HZ)
        self._chiudi(parole, aperta)
        return self.testo()

    def testo(self) -> str:
        return " ".join([*(t for _, t in self.chiuse), *self.scritte]).rstrip(CODA)

    def fine(self) -> "str | None":
        """The key is up: one reading of the last half minute settles the text. None when it failed: whoever still
        has the whole audio can have it read again."""
        da, ferme, rilette = self.aperto, list(self.chiuse), []
        while ferme and len(self.audio) - ferme[-1][0] <= MASSIMO * HZ:
            da, testo = ferme.pop()
            rilette.insert(0, testo)
        lette = self.trascrivi(self.audio[da:])
        if lette is None:
            return None
        self.passi += 1
        finali, mostrate = [p[0] for p in lette], " ".join(rilette).split()
        if [norma(p) for p in mostrate] == [norma(p) for p in finali[:len(mostrate)]]:
            finali[:len(mostrate)] = mostrate            # a comma sentences back is not worth rewriting them all
        return " ".join([*(t for _, t in ferme), *finali])

    def _fermo(self) -> bool:
        """Silence since the last pass and nothing pending: another pass would say the same thing."""
        ultime = self.storia[-CAMBI:]
        return (len(ultime) == CAMBI and all(s == self.scritte for s in ultime)
                and livello(self.audio[self.letti:]) < SILENZIO and len(self.audio) - self.aperto < MASSIMO * HZ)

    def _concordi(self, i, parola, quante, forma=norma) -> bool:
        ultime = self.storia[-quante:]
        return len(ultime) == quante and all(len(s) > i and forma(s[i]) == forma(parola) for s in ultime)

    def _stabilizza(self, parole, durata):
        self.storia = (self.storia + [[p[0] for p in parole]])[-CAMBI:]
        finite = [p[0] for p in parole if p[2] <= durata - MARGINE]
        uguali = 0
        while uguali < min(len(self.scritte), len(finite)) and norma(self.scritte[uguali]) == norma(finite[uguali]):
            uguali += 1
        if uguali < len(self.scritte):
            if uguali >= len(finite) or not self._concordi(uguali, finite[uguali], CAMBI):
                return
            self.scritte = self.scritte[:uguali]
        for i in range(max(0, uguali - VICINE), uguali):
            if self._concordi(i, finite[i], CAMBI, forma=str):
                self.scritte[i] = finite[i]
        if uguali:
            self.scritte[-1] = finite[uguali - 1]        # the mark after the last word shows once another follows
        for i in range(uguali, len(finite)):
            if not self._concordi(i, finite[i], NUOVE):
                break
            self.scritte.append(finite[i])

    def _chiudi(self, parole, aperta):
        durata = len(aperta) / HZ
        if durata < LUNGO:
            return
        if not parole:
            if durata > MASSIMO:                         # half a minute of silence with the key down
                self.aperto = len(self.audio) - int(RESTO * HZ)
            return
        stabili = 0
        while stabili < min(len(self.scritte), len(parole)) and norma(self.scritte[stabili]) == norma(parole[stabili][0]):
            stabili += 1
        troppo = durata > MASSIMO - RESTO                # past this a pass is no longer quick: a cut has to be found
        dopo = [p[1] for p in parole[1:]] + [durata]
        tagli = [i for i in range(len(parole) if troppo else stabili) if durata - parole[i][2] >= RESTO]
        frasi = [i for i in tagli if parole[i][0][-1] in ".?!…"]
        if frasi:
            i = frasi[-1]
        elif troppo and tagli:
            i = max(tagli[len(tagli) // 3:], key=lambda k: dopo[k] - parole[k][2])
        else:
            return
        da, a = int(parole[i][2] * HZ), int(min(dopo[i], durata - RESTO) * HZ)
        taglio = da + self._quieto(aperta[da:max(a, da)])
        self.chiuse.append((self.aperto, " ".join(p[0] for p in parole[:i + 1])))
        self.scritte = [p[0] for p in parole[i + 1:stabili]] + self.scritte[max(stabili, i + 1):]
        self.storia = [s[i + 1:] for s in self.storia]
        self.aperto += taglio

    @staticmethod
    def _quieto(tratto, finestra=800) -> int:
        """The quietest point of a stretch of audio: a cut there does not touch the words on either side."""
        if len(tratto) <= finestra:
            return len(tratto) // 2
        punti = range(0, len(tratto) - finestra, finestra // 2)
        return min(punti, key=lambda i: sum(map(abs, tratto[i:i + finestra]))) + finestra // 2
