// The two audio sides of the call. They run on the audio thread: no waiting, no network.

// Any rate to any rate, with a windowed-sinc filter so that speech does not turn metallic. A phone's microphone runs at
// 48, 44.1, 24 or 16 kHz depending on the headset; the Mac listens at 16 and speaks at 24.
class Ricampionatore {
  constructor(da, a) {
    this.passo = da / a;
    const taglio = Math.min(1, a / da) * 0.94, zeri = 10;
    this.mezzi = Math.ceil(zeri / taglio);
    this.fasi = 256;
    const n = this.mezzi * 2;
    this.tavola = new Float32Array((this.fasi + 1) * n);
    for (let f = 0; f <= this.fasi; f++) {
      let somma = 0;
      for (let i = 0; i < n; i++) {
        const x = i - this.mezzi + 1 - f / this.fasi, y = x * taglio * Math.PI;
        const finestra = Math.abs(x) >= this.mezzi ? 0 : 0.42 + 0.5 * Math.cos(Math.PI * x / this.mezzi) + 0.08 * Math.cos(2 * Math.PI * x / this.mezzi);
        somma += this.tavola[f * n + i] = (y === 0 ? 1 : Math.sin(y) / y) * finestra;
      }
      for (let i = 0; i < n; i++) this.tavola[f * n + i] /= somma;
    }
    this.azzera();
  }
  azzera() { this.coda = new Float32Array(this.mezzi - 1); this.pos = this.mezzi - 1; }
  // Feed samples in, get the ones that are ready. State carries over between calls: no click at the joins.
  passa(nuovi) {
    const n = this.mezzi * 2, tutto = new Float32Array(this.coda.length + nuovi.length);
    tutto.set(this.coda);
    tutto.set(nuovi, this.coda.length);
    const quanti = Math.max(0, Math.ceil((tutto.length - this.mezzi - this.pos) / this.passo));
    const fuori = new Float32Array(quanti);
    for (let k = 0; k < quanti; k++) {
      const intero = Math.floor(this.pos), fase = Math.round((this.pos - intero) * this.fasi) * n;
      let somma = 0;
      for (let i = 0, j = intero - this.mezzi + 1; i < n; i++, j++) somma += tutto[j] * this.tavola[fase + i];
      fuori[k] = somma;
      this.pos += this.passo;
    }
    const via = Math.max(0, Math.min(tutto.length, Math.floor(this.pos) - this.mezzi + 1));
    this.coda = tutto.slice(via);
    this.pos -= via;
    return fuori;
  }
}

// Microphone: 40 ms packets of 16 kHz, 16-bit mono, with four bytes free in front for the header. The second input is
// what the loudspeaker is saying. The phone cancels its echo and Voce relies on that. Only if a reply has interrupted
// itself, what comes back no louder than it was measured to come back is turned down: a person is louder.
class Orecchio extends AudioWorkletProcessor {
  constructor() {
    super();
    this.a16 = new Ricampionatore(sampleRate, 16000);
    this.scorsa = new Float32Array(24);          // how loud the loudspeaker was in the last half second
    this.tornati = new Float32Array(250);        // how much of it came back, in the last five seconds of speech
    this.energia = 0; this.contati = 0; this.giro = 0; this.visti = 0; this.eco = 0;
    this.port.onmessage = () => {
      const noti = this.tornati.slice(0, Math.min(this.visti, 250)).sort();
      this.eco = Math.max(this.eco * 1.5, noti[Math.floor(noti.length * 0.9)] || 0);
    };
    this.nuovo();
  }
  nuovo() { this.pacco = new ArrayBuffer(4 + 1280); this.dati = new Int16Array(this.pacco, 4); this.n = 0; }
  filtra(da) {
    this.scorsa[this.giro++ % 24] = Math.sqrt(this.energia / Math.max(1, this.contati));
    this.energia = 0; this.contati = 0;
    const detto = Math.max(...this.scorsa);
    if (detto < 0.003) return;
    let somma = 0;
    for (let i = da; i < da + 320; i++) somma += this.dati[i] * this.dati[i];
    const torna = Math.sqrt(somma / 320) / 32768 / detto;
    if (detto > 0.05) this.tornati[this.visti++ % 250] = torna;
    if (torna < this.eco * 2) for (let i = da; i < da + 320; i++) this.dati[i] *= 0.15;
    this.eco *= 0.9995;                          // the canceller may have settled since
  }
  process(ingressi) {
    const x = ingressi[0] && ingressi[0][0], voce = ingressi[1] && ingressi[1][0];
    if (voce) { for (const v of voce) this.energia += v * v; this.contati += voce.length; }
    if (!x || !x.length) return true;
    for (const v of this.a16.passa(x)) {
      this.dati[this.n++] = Math.max(-32768, Math.min(32767, Math.round(v * 32767)));
      if (this.n % 320 === 0) this.filtra(this.n - 320);
      if (this.n === this.dati.length) { this.port.postMessage(this.pacco, [this.pacco]); this.nuovo(); }
    }
    return true;
  }
}

// Claude's voice: 24 kHz pieces in, the phone's rate out. It starts with a little in hand, so that an uneven line does
// not chop words, and says when it has really finished, because until then the Mac must expect an echo.
class Bocca extends AudioWorkletProcessor {
  constructor() {
    super();
    this.da24 = new Ricampionatore(24000, sampleRate);
    this.id = 0;
    this.svuota();
    this.port.onmessage = ({ data }) => {
      if (data.basta) return this.svuota();
      if (data.id !== this.id) { this.svuota(); this.id = data.id; }
      if (data.fine) { this.fine = true; return; }
      const interi = new Int16Array(data.pcm), x = new Float32Array(interi.length);
      for (let i = 0; i < x.length; i++) x[i] = interi[i] / 32768;
      const y = this.da24.passa(x);
      if (y.length) { this.fila.push(y); this.pronti += y.length; }
    };
  }
  svuota() {
    this.fila = []; this.pronti = 0; this.testa = 0; this.suona = false; this.fine = false; this.scia = -1;
    this.da24.azzera();
    this.attesa = 0.12;
  }
  process(_, uscite) {
    const fuori = uscite[0][0], n = fuori.length;
    if (!this.suona && this.pronti > 0 && (this.fine || this.pronti >= this.attesa * sampleRate)) {
      this.suona = true;
      this.port.postMessage({ suona: true, id: this.id });
    }
    let i = 0;
    while (this.suona && i < n && this.fila.length) {
      const pezzo = this.fila[0], quanti = Math.min(n - i, pezzo.length - this.testa);
      fuori.set(pezzo.subarray(this.testa, this.testa + quanti), i);
      i += quanti; this.testa += quanti; this.pronti -= quanti;
      if (this.testa === pezzo.length) { this.fila.shift(); this.testa = 0; }
    }
    if (this.suona && !this.fila.length && !this.fine) { this.suona = false; this.attesa = 0.25; }   // the line fell behind
    if (this.fine && !this.fila.length) {
      // What was just written still has to leave the speaker.
      if (this.scia < 0) this.scia = Math.round(sampleRate * 0.18);
      this.scia -= n;
      if (this.scia <= 0) { this.port.postMessage({ finito: true, id: this.id }); this.svuota(); }
    }
    return true;
  }
}

registerProcessor("orecchio", Orecchio);
registerProcessor("bocca", Bocca);
if (typeof module !== "undefined") module.exports = { Ricampionatore, Orecchio, Bocca };
