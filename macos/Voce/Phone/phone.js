"use strict";
// The phone's side of a call to Voce: microphone and loudspeaker on one line, the Mac's picture on another. Everything
// that understands speech stays on the Mac.

const $ = id => document.getElementById(id);
const corpo = document.body;
const indirizzo = percorso => location.origin.replace(/^http/, "ws") + percorso;
const attendi = ms => new Promise(fatto => setTimeout(fatto, ms));

// ---------------------------------------------------------------- sound

class Suono {
  constructor(alPacco) { this.alPacco = alPacco; this.suona = false; this.azzeraMisure(); }

  async apri() {
    // Without this Safari may treat the call as music and keep the volume at the earpiece's level.
    if (navigator.audioSession) navigator.audioSession.type = "play-and-record";
    await this.microfono();
    if (this.chiuso) return;
    this.contesto = new AudioContext({ latencyHint: "interactive" });
    this.contesto.onstatechange = () => { this.cambia?.(); if (this.contesto.state !== "running") this.riapri(); };
    await this.contesto.audioWorklet.addModule("/phone-audio.js");
    if (this.chiuso) return;
    this.orecchio = new AudioWorkletNode(this.contesto, "orecchio", { numberOfInputs: 2 });
    this.bocca = new AudioWorkletNode(this.contesto, "bocca", { numberOfInputs: 0, outputChannelCount: [1] });
    this.orecchio.port.onmessage = ({ data }) => this.pacco(data);
    this.bocca.port.onmessage = ({ data }) => {
      if (data.suona) this.suona = true;
      if (data.finito) { this.suona = false; this.allaFine?.(data.id); }
    };
    this.collega();
    // The voice goes out as a call does, through the stream the echo canceller listens to. Straight to the speakers
    // it could be taken for background music: quieter, and heard again by the microphone.
    this.uscita = this.contesto.createMediaStreamDestination();
    this.bocca.connect(this.uscita);
    this.bocca.connect(this.orecchio, 0, 1);
    this.cassa = new Audio();
    this.cassa.autoplay = true;
    this.cassa.setAttribute("playsinline", "");
    this.cassa.srcObject = this.uscita.stream;
    this.cassa.onpause = () => this.riapri();
    try { await this.cassa.play(); }
    catch { this.cassa.srcObject = null; this.bocca.connect(this.contesto.destination); this.diretta = true; }
    await this.contesto.resume();
  }
  async microfono() {
    const flusso = await navigator.mediaDevices.getUserMedia({ audio: {
      echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 } });
    if (this.chiuso) return this.spegni(flusso);        // it hung up while Safari was asking
    this.spegni(this.flusso);
    this.flusso = flusso;
    const traccia = flusso.getAudioTracks()[0];
    traccia.onended = traccia.onunmute = () => this.riapri();
    traccia.onmute = () => this.cambia?.();
    if (this.orecchio) this.collega();
  }
  spegni(flusso) { flusso?.getTracks().forEach(t => { t.onended = t.onmute = t.onunmute = null; t.stop(); }); }
  get fermo() { return !this.chiuso && !!this.contesto && this.contesto.state !== "running"; }
  get occupato() { return !!this.flusso?.getAudioTracks()[0].muted; }
  collega() {
    this.dentro?.disconnect();
    this.dentro = this.contesto.createMediaStreamSource(this.flusso);
    this.dentro.connect(this.orecchio);
    // Never heard: a node connected to nothing may not be run at all.
    this.orecchio.connect(this.contesto.destination);
  }
  // A phone call, Siri or another app stops all this, and Safari does not always start it again by itself. Called when
  // something changes, at a touch, and every five seconds.
  async riapri() {
    if (this.riapro || this.chiuso || !this.cassa) return;
    this.riapro = true;
    const entro = promessa => Promise.race([promessa, attendi(2000)]);      // no answer while the phone is ringing
    try {
      if (this.fermo) await entro(this.contesto.resume());
      if (!this.chiuso && this.flusso.getAudioTracks()[0].readyState !== "live") await entro(this.microfono());
      if (!this.chiuso && this.cassa.srcObject && this.cassa.paused) await entro(this.cassa.play());
    } catch (errore) { console.warn("audio", errore.name); }
    this.riapro = false;
    this.cambia?.();
  }
  pacco(dati) {
    const x = new Int16Array(dati, 4);
    let somma = 0;
    for (let i = 0; i < x.length; i++) somma += x[i] * x[i];
    const livello = Math.sqrt(somma / x.length) / 32768, m = this.suona ? this.eco : this.fondo;
    m.n++; m.somma += livello; m.massimo = Math.max(m.massimo, livello);
    const testa = new DataView(dati);
    testa.setUint8(0, 1);
    testa.setUint8(1, this.suona ? 1 : 0);
    this.pacchi++;
    this.alPacco(this.muto && !this.premuto ? dati.slice(0, 4) : dati);
  }
  parla(id, pcm) { this.bocca.port.postMessage({ id, pcm }, [pcm]); }
  fine(id) { this.bocca.port.postMessage({ id, fine: true }); }
  attento() { this.orecchio.port.postMessage({ eco: true }); }
  basta() { this.bocca.port.postMessage({ basta: true }); this.suona = false; }
  azzeraMisure() { this.eco = { n: 0, somma: 0, massimo: 0 }; this.fondo = { n: 0, somma: 0, massimo: 0 }; this.pacchi = 0; this.da = performance.now(); }
  // How loud the microphone was while Claude spoke and while it did not, and how many milliseconds of it are missing:
  // numbers only, to judge a call afterwards.
  misure() {
    const db = v => v > 0 ? Math.round(20 * Math.log10(v)) : -99;
    const di = m => m.n ? [db(m.somma / m.n), db(m.massimo)] : null;
    const esito = { eco: di(this.eco), fondo: di(this.fondo), persi: Math.max(0, Math.round(performance.now() - this.da - this.pacchi * 40)), hz: this.contesto.sampleRate, stato: this.contesto.state, diretta: !!this.diretta };
    this.azzeraMisure();
    return esito;
  }
  chiudi() {
    this.chiuso = true;
    this.spegni(this.flusso);
    if (this.cassa) { this.cassa.pause(); this.cassa.srcObject = null; }
    if (this.contesto?.state !== "closed") this.contesto?.close();
    if (navigator.audioSession) navigator.audioSession.type = "auto";
  }
}

// ---------------------------------------------------------------- picture

class Schermo {
  constructor() {
    this.quadro = $("quadro");
    this.tela = this.quadro.getContext("2d", { alpha: false, desynchronized: true });
    this.forma = { w: 1512, h: 982 };
    this.sguardo = { s: 1, x: 0, y: 0 };
    this.dita = new Map();
    this.quadri = 0; this.byte = 0;
    const mac = $("mac");
    mac.addEventListener("pointerdown", e => this.tocca(e));
    mac.addEventListener("pointermove", e => this.muovi(e));
    for (const fine of ["pointerup", "pointercancel"]) mac.addEventListener(fine, e => this.lascia(e));
    mac.addEventListener("gesturestart", e => e.preventDefault());
    addEventListener("resize", () => this.assesta());
  }
  velo(testo) { $("velo").textContent = testo; }
  apri() {
    if (this.linea || !this.acceso || document.hidden) return;
    if (!("VideoDecoder" in window)) return this.velo("Questa versione di Safari non mostra lo schermo. La voce funziona.");
    const linea = this.linea = new WebSocket(indirizzo("/schermo/" + this.chiamata));
    linea.binaryType = "arraybuffer";
    linea.onopen = () => { this.tentativi = 0; this.chiesti = 0; this.chiedi(); };
    linea.onmessage = ({ data }) => { if (this.linea === linea) typeof data === "string" ? this.ordine(JSON.parse(data)) : this.arriva(data); };
    linea.onclose = () => {
      if (this.linea !== linea) return;
      this.chiudi();
      if (!this.acceso) return;
      this.velo("Schermo in arrivo…");
      this.tentativi = (this.tentativi || 0) + 1;
      setTimeout(() => this.apri(), Math.min(5000, 400 * this.tentativi));
    };
  }
  chiudi() {
    const linea = this.linea;
    this.linea = null;
    linea?.close();
    if (this.decoder && this.decoder.state !== "closed") this.decoder.close();
    this.decoder = null;
  }
  accendi(si) {
    this.acceso = si;
    if (!si) return this.chiudi();
    if (!this.linea) this.velo("Schermo in arrivo…");
    this.apri();
  }

  ordine(o) {
    if (o.t === "avviso") return this.velo(o.testo);
    if (o.t !== "formato") return;
    if (this.decoder && this.decoder.state !== "closed") this.decoder.close();
    this.inAttesa = 0;
    const decoder = this.decoder = new VideoDecoder({
      output: f => this.disegna(f, decoder),
      error: () => { if (this.decoder === decoder) { this.decoder = null; this.dillo({ t: "intero" }); } } });
    this.formato = { codec: o.codec, codedWidth: o.w, codedHeight: o.h, optimizeForLatency: true };
    decoder.configure(this.formato);
    if (Math.abs(this.forma.w / this.forma.h - o.w / o.h) > 0.002) this.sguardo = { s: 1, x: 0, y: 0 };
    this.forma = { w: o.w, h: o.h };
    corpo.style.setProperty("--forma", o.w / o.h);
  }
  arriva(dati) {
    const testa = new DataView(dati), numero = testa.getUint32(4, true);
    this.byte += dati.byteLength;
    // Confirmed on arrival: this is how the Mac knows what the line can carry.
    const visto = new DataView(new ArrayBuffer(4));
    visto.setUint32(0, numero, true);
    if (this.linea.readyState === 1) this.linea.send(visto.buffer);
    const intero = testa.getUint8(1) === 1;
    if (!this.decoder) {
      if (!intero || !this.formato) return;
      this.ordine({ t: "formato", codec: this.formato.codec, w: this.forma.w, h: this.forma.h });
    }
    try {
      this.decoder.decode(new EncodedVideoChunk({ type: intero ? "key" : "delta", timestamp: numero * 1000, data: new Uint8Array(dati, 12) }));
      this.inAttesa++;
    } catch { this.decoder = null; this.dillo({ t: "intero" }); }
  }
  disegna(f, decoder) {
    if (decoder === this.decoder) {
      this.inAttesa--;
      if (this.quadro.width !== f.displayWidth || this.quadro.height !== f.displayHeight) {
        this.quadro.width = f.displayWidth; this.quadro.height = f.displayHeight;
        this.assesta();
      }
      this.tela.drawImage(f, 0, 0);
      this.quadri++;
      if ($("velo").textContent) this.velo("");
    }
    f.close();
  }
  dillo(o) { if (this.linea?.readyState === 1) this.linea.send(JSON.stringify(o)); }

  // The picture as large as it fits, then the zoom on top of it. It never leaves a gap at the edges.
  assesta() {
    const mac = $("mac"), W = mac.clientWidth, H = mac.clientHeight, a = this.forma.w / this.forma.h, v = this.sguardo;
    if (!W || !H) return;
    const w = Math.min(W, H * a), h = w / a, ox = (W - w) / 2, oy = (H - h) / 2;
    v.s = Math.max(1, Math.min(6, v.s));
    const lato = (t, o, l, L) => v.s * l <= L ? (L - v.s * l) / 2 - v.s * o : Math.min(-v.s * o, Math.max(L - v.s * (o + l), t));
    v.x = lato(v.x, ox, w, W);
    v.y = lato(v.y, oy, h, H);
    this.quadro.style.transform = `translate(${v.x}px, ${v.y}px) scale(${v.s})`;
    this.largo = w * v.s * devicePixelRatio;
    clearTimeout(this.poi);
    this.poi = setTimeout(() => this.chiedi(), 350);
  }
  // Zoomed in, the Mac sends more pixels; zoomed out, fewer.
  chiedi() {
    const px = Math.round(Math.min(8192, Math.max(640, this.largo || innerWidth * devicePixelRatio)));
    if (px !== this.chiesti && this.linea?.readyState === 1) { this.chiesti = px; this.dillo({ t: "vista", px }); }
  }
  ingrandisci(fattore, x, y) {
    const v = this.sguardo, s = Math.max(1, Math.min(6, v.s * fattore)), k = s / v.s;
    v.x = x - (x - v.x) * k; v.y = y - (y - v.y) * k; v.s = s;
  }
  tocca(e) {
    $("mac").setPointerCapture(e.pointerId);
    this.dita.set(e.pointerId, { x: e.offsetX, y: e.offsetY, ...this.punto(e) });
    this.mosso = this.dita.size > 1;
    this.giu = e.timeStamp;
  }
  punto(e) { const r = $("mac").getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; }
  muovi(e) {
    const prima = this.dita.get(e.pointerId);
    if (!prima) return;
    const ora = this.punto(e), v = this.sguardo;
    if (this.dita.size === 2) {
      const altro = [...this.dita].find(([id]) => id !== e.pointerId)[1];
      const d0 = Math.hypot(prima.x - altro.x, prima.y - altro.y), d1 = Math.hypot(ora.x - altro.x, ora.y - altro.y);
      if (d0 > 0) this.ingrandisci(d1 / d0, (ora.x + altro.x) / 2, (ora.y + altro.y) / 2);
      v.x += (ora.x - prima.x) / 2; v.y += (ora.y - prima.y) / 2;
    } else if (this.mosso || Math.hypot(ora.x - prima.x, ora.y - prima.y) > 6) {
      this.mosso = true;
      v.x += ora.x - prima.x; v.y += ora.y - prima.y;
    } else return;
    this.dita.set(e.pointerId, ora);
    this.assesta();
  }
  lascia(e) {
    const p = this.dita.get(e.pointerId);
    this.dita.delete(e.pointerId);
    if (!p || this.mosso || e.type !== "pointerup" || e.timeStamp - this.giu > 350) return;
    if (e.timeStamp - (this.tocco || 0) < 320) {
      this.tocco = 0;
      clearTimeout(this.singolo);
      if (this.sguardo.s > 1.05) this.sguardo = { s: 1, x: 0, y: 0 }; else this.ingrandisci(2.5, p.x, p.y);
      this.assesta();
    } else {
      this.tocco = e.timeStamp;
      this.singolo = setTimeout(() => this.alTocco?.(), 330);
    }
  }
}

// ---------------------------------------------------------------- the call

const schermo = new Schermo();
let chiamata = null;

class Chiamata {
  constructor() {
    this.suono = new Suono(p => { if (this.linea?.readyState === 1 && this.linea.bufferedAmount < 160000) this.linea.send(p); });
    this.suono.allaFine = id => this.dillo({ t: "finito", id });
    this.suono.cambia = () => etichetta(...ultima);
  }
  inizia() {
    this.viva = true;
    this.vista = 0;                                    // the last line shown
    this.collega();
    this.sveglia();
    this.conto = setInterval(() => this.misura(), 5000);
  }
  // The first time this is a call; afterwards it can only go back to the same one.
  collega() {
    if (!this.viva) return;
    const linea = this.linea = new WebSocket(indirizzo("/voce" + (this.id ? "/" + this.id : "")));
    const lenta = setTimeout(() => this.cade(linea), 8000);
    linea.binaryType = "arraybuffer";
    linea.onopen = () => {
      clearTimeout(lenta);
      if (!this.viva) { linea.send(JSON.stringify({ t: "riaggancia" })); return linea.close(); }
      this.cadutaDa = 0;
      this.sentito = Date.now();
      this.dillo({ t: "muto", si: !!this.suono.muto });
    };
    linea.onmessage = ({ data }) => {
      if (this.linea !== linea) return;
      this.sentito = Date.now();
      typeof data === "string" ? this.ordine(JSON.parse(data)) : this.voce(data);
    };
    linea.onclose = () => { clearTimeout(lenta); this.cade(linea); };
  }
  // The line is gone, or as good as gone. The Mac keeps the call for a minute.
  async cade(linea) {
    if (!this.viva || this.linea !== linea) return;
    this.linea = null;
    linea.close();
    schermo.chiudi();
    this.suono.basta();
    lasciato();
    this.cadutaDa ||= Date.now();
    etichetta(this.id ? "Riconnessione…" : "Collegamento…", "switch");
    const mac = await domanda();
    if (mac !== null && rifiuto(mac)) return this.chiudi(rifiuto(mac));
    if (mac && this.id && mac.chiamata !== this.id) return this.chiudi("La chiamata è finita.");
    await attendi(mac ? 400 : 1500);
    if (Date.now() - this.cadutaDa > (this.id ? 60000 : 12000)) return this.chiudi(this.id ? "La linea con il Mac è caduta.\nControlla Tailscale e che il Mac sia acceso." : ASSENTE);
    this.collega();
  }
  dillo(o) { if (this.linea?.readyState === 1) this.linea.send(JSON.stringify(o)); }
  voce(dati) {
    const testa = new DataView(dati);
    if (testa.getUint8(0) === 2) this.suono.parla(testa.getUint32(4, true), dati.slice(8));
  }
  ordine(o) {
    switch (o.t) {
      case "chiamata":
        this.id = schermo.chiamata = o.id;
        return document.hidden || schermo.accendi(!corpo.classList.contains("senza-schermo"));
      case "stato": $("nuova").hidden = !o.nuova; return etichetta(o.testo, o.v, o.livello);
      case "riga":
        if (o.n <= this.vista) return;
        this.vista = o.n;
        return riga(o.chi, o.testo);
      case "parziale": return parziale(o.testo);
      case "fine": return this.suono.fine(o.id);
      case "basta": return this.suono.basta();
      case "eco": return this.suono.attento();
      case "chiusa": return this.chiudi(o.testo || "Chiamata chiusa dal Mac.");
    }
  }
  // Every five seconds: is everything still going? The figures are for afterwards: often at the start, then less.
  misura() {
    this.suono.riapri();
    const muta = this.linea?.readyState === 1 && Date.now() - this.sentito > 15000;
    if (muta && this.sospetta) this.cade(this.linea);  // twice in a row: a page that wakes up has messages waiting
    this.sospetta = muta;
    this.giro = (this.giro || 0) + 1;
    if (this.giro > 24 && this.giro % 6) return;
    const m = { t: "misure", ...this.suono.misure(), quadri: schermo.quadri, kb: Math.round(schermo.byte / 1024), indietro: schermo.inAttesa || 0, visibile: !document.hidden };
    schermo.quadri = 0; schermo.byte = 0;
    this.dillo(m);
  }
  async sveglia() { try { this.lucchetto = await navigator.wakeLock?.request("screen"); } catch { /* low power mode refuses it */ } }
  chiudi(testo) {
    if (!this.viva) return;
    this.viva = false;
    if (this.linea?.readyState !== 1 && this.id) saluta(this.id);
    this.dillo({ t: "riaggancia" });
    const linea = this.linea;
    this.linea = null;
    // Hung up while still connecting: the Mac may have taken the call already, so the line opens to say goodbye.
    setTimeout(() => linea?.close(), linea?.readyState === 0 ? 10000 : 150);
    clearInterval(this.conto);
    this.suono.chiudi();
    this.lucchetto?.release();
    schermo.accendi(false);
    chiamata = null;
    ferma(testo || "");
  }
}

// Hung up while the line was down. The Mac would wait a minute for this phone: told as soon as it can be reached, it goes
// back to its own microphone sooner. The number is that of the old call: a new one is safe.
async function saluta(id) {
  for (const limite = Date.now() + 60000; Date.now() < limite; await attendi(2000)) {
    try { return await fetch("/riaggancia", { method: "POST", body: id, signal: AbortSignal.timeout(5000) }); } catch { /* not yet */ }
  }
}

// ---------------------------------------------------------------- the page

const ASSENTE = "Il Mac non risponde.\nControlla che sia acceso e che Tailscale sia attivo sul telefono.";
const NON_ABBINATO = "Questo telefono non è abbinato.\nSul Mac: menu di Voce › Chiama dal telefono… e inquadra il codice.";
const ALTRO_ACCOUNT = "Questa pagina risponde solo all'account Tailscale del Mac.\nControlla con quale account è entrato il telefono.";

let ultima = ["", "switch", 0];
function etichetta(testo, stato, livello = 0) {
  ultima = [testo, stato, livello];
  const suono = chiamata?.suono;
  if (suono?.fermo) { testo = "Audio in pausa: tocca lo schermo"; stato = "switch"; }
  else if (suono?.occupato) { testo = "Il microfono del telefono è occupato"; stato = "switch"; }
  else if (suono?.muto && testo === "In ascolto") testo = "Muto";
  $("etichetta").textContent = testo;
  corpo.dataset.voce = stato;
  corpo.style.setProperty("--livello", livello);
}
function riga(chi, testo) {
  $("righe").querySelector(".parziale")?.remove();
  const p = document.createElement("p");
  p.className = chi === "Tu" ? "tu" : chi.startsWith("Claude") ? "claude" : "voce";
  p.textContent = testo;
  $("righe").append(p);
  while ($("righe").childElementCount > 40) $("righe").firstElementChild.remove();
  $("righe").scrollTop = $("righe").scrollHeight;
  mostraComandi();
}
function parziale(testo) {
  let p = $("righe").querySelector(".parziale");
  if (!testo) return p?.remove();
  if (!p) { p = document.createElement("p"); p.className = "tu parziale"; $("righe").append(p); }
  p.textContent = testo;
  $("righe").scrollTop = $("righe").scrollHeight;
}
function ferma(testo, pronto = true) {
  corpo.dataset.stato = "attesa";
  $("messaggio").textContent = testo;
  $("chiama").hidden = !pronto;
  $("chiama").disabled = false;
}
function mostraComandi() {
  corpo.classList.remove("quieta");
  clearTimeout(mostraComandi.poi);
  mostraComandi.poi = setTimeout(() => corpo.classList.add("quieta"), 5000);
}
// { abbinato, chiamata }; false for an account that may not ask; null when the Mac does not answer.
async function domanda() {
  try {
    const r = await fetch("/stato", { cache: "no-store", signal: AbortSignal.timeout(5000) });
    return r.ok ? await r.json() : r.status === 403 ? false : null;
  } catch { return null; }
}

// Why the Mac would not take a call, from what it said to `domanda`. Empty if it would.
const rifiuto = mac => mac === null ? ASSENTE : mac === false ? ALTRO_ACCOUNT : mac.abbinato ? "" : NON_ABBINATO;

async function chiama() {
  $("chiama").disabled = true;
  $("messaggio").textContent = "Chiamo…";
  // Both at once: the microphone wants the tap, and with the Mac away its sound code would keep us waiting for a minute.
  const nuova = new Chiamata(), mac = domanda();
  try { await Promise.all([nuova.suono.apri(), mac.then(m => { if (rifiuto(m)) throw new Error("mac"); })]); }
  catch (errore) {
    nuova.suono.chiudi();
    return ferma(errore.name === "NotAllowedError"
      ? "Safari non può usare il microfono.\nTocca il pulsante a sinistra dell'indirizzo › Impostazioni sito web › Microfono › Consenti."
      : rifiuto(await mac) || "Non riesco ad aprire l'audio (" + errore.name + "). Riprova.");
  }
  chiamata = nuova;
  $("righe").replaceChildren();
  $("parla").hidden = $("nuova").hidden = true;
  premuto($("muto"), false);
  corpo.dataset.stato = "chiamata";
  etichetta("Collegamento…", "switch");
  schermo.assesta();
  mostraComandi();
  nuova.inizia();
}

function premuto(bottone, si) { bottone.setAttribute("aria-pressed", String(si)); }
$("chiama").addEventListener("click", chiama);
$("chiudi").addEventListener("click", () => chiamata?.chiudi());
$("nuova").addEventListener("click", () => { chiamata?.dillo({ t: "nuova" }); $("nuova").hidden = true; });
// Muted, nothing is sent. For a noisy place there is the big button: only what is said while it is held counts.
function muto(si) {
  chiamata.suono.muto = si;
  premuto($("muto"), si);
  $("parla").hidden = !si;
  chiamata.dillo({ t: "muto", si });
  etichetta(si ? "Muto" : "In ascolto", "ready");
}
$("muto").addEventListener("click", () => { if (chiamata) muto(!chiamata.suono.muto); });
$("parla").addEventListener("pointerdown", e => {
  if (!chiamata) return;
  e.target.setPointerCapture(e.pointerId);
  e.target.classList.add("premuto");
  clearTimeout(chiamata.suono.rilascio);
  chiamata.suono.premuto = true;
  chiamata.dillo({ t: "premi" });
});
function lasciato() { $("parla").classList.remove("premuto"); if (chiamata) chiamata.suono.premuto = false; }
for (const fine of ["pointerup", "pointercancel"]) $("parla").addEventListener(fine, () => {
  if (!chiamata?.suono.premuto) return;
  $("parla").classList.remove("premuto");
  chiamata.dillo({ t: "lascia" });
  // The last syllable is still on its way.
  chiamata.suono.rilascio = setTimeout(lasciato, 300);
});
$("parla").addEventListener("contextmenu", e => e.preventDefault());
$("vista").addEventListener("click", () => {
  const spento = corpo.classList.toggle("senza-schermo");
  premuto($("vista"), spento);
  schermo.accendi(!spento && !!chiamata);
});
document.addEventListener("pointerup", () => { if (chiamata?.suono.fermo) chiamata.suono.riapri(); });     // a finger counts when it leaves
schermo.alTocco = () => corpo.classList.contains("quieta") ? mostraComandi() : corpo.classList.add("quieta");
document.addEventListener("visibilitychange", () => {
  if (!chiamata) return document.hidden || !$("chiama").hidden || inizio();       // whatever kept it from calling may be solved
  // Out of sight the picture costs data for nothing. The voice goes on.
  if (document.hidden) return schermo.chiudi();
  chiamata.suono.riapri();
  chiamata.sveglia();
  if (chiamata.linea?.readyState === 1 && chiamata.id) schermo.accendi(!corpo.classList.contains("senza-schermo"));
});

// The page is closed for good: no reason to keep the Mac waiting.
addEventListener("pagehide", e => { if (!e.persisted) chiamata?.chiudi(); });

async function inizio() {
  const codice = location.hash.match(/^#abbina=([0-9a-f]{32})$/);
  if (location.hash) history.replaceState(null, "", "/");
  if (codice) {
    try { await fetch("/abbina", { method: "POST", body: codice[1] }); } catch { /* the question below says how it went */ }
  }
  const mac = await domanda(), no = rifiuto(mac);
  if (chiamata) return;
  if (!no) return ferma(codice ? "Telefono abbinato.\nAggiungi la pagina ai Preferiti: la prossima volta basta toccare qui." : "");
  ferma(codice && mac ? "Codice scaduto o già usato.\nSul Mac riapri «Chiama dal telefono…» e inquadra quello nuovo." : no, false);
}
inizio();
