// A phone made of code: the page's own audio worklets, someone who speaks, and a loudspeaker the microphone can hear.
// tests/phone-call.sh runs it.   node tests/phone-virtual.js <scenario> <speech.wav>
//   echo-40   the microphone hears every reply 40 dB quieter than it was sent: what a phone's echo canceller leaves
//   leak-12   the same, but the first second of a reply comes back at -12 dB, fading: a canceller that has to settle
//   bang      something loud that is not a voice falls on the first reply
//   street    a low rumble, 20 dB under the person, that swells and fades
//   talk      a loud place: muted, only what is said with the button held must be heard
//   drop      the line falls in the middle of a reply and comes back two seconds later
//   swap      the same, but the phone is back at once, before the Mac has noticed that the old line is dead
//   grip      the line falls while the button is held: what was half said is dropped, the next phrase gets its answer
//   away      the Mac hangs up while the line is down: coming back must be refused, not taken for a new call
//   bye       a tap while the Mac holds a dropped call goes on with it under a new number; the page that had the old one
//             cannot end it any more, and a page without a line can end its own
const fs = require("node:fs");
globalThis.sampleRate = 48000;
globalThis.registerProcessor = () => {};
globalThis.AudioWorkletProcessor = class { constructor() { this.port = { postMessage: d => this.port.fuori?.(d) }; } };
const { Orecchio, Bocca } = require("../macos/Voce/Phone/phone-audio.js");
const [scenario, wav] = process.argv.slice(2);
const porta = +(process.env.VOCE_PORTS || 18790) + 1, pagina = "http://127.0.0.1:" + porta;
const decibel = +(scenario.match(/-\d+/)?.[0] ?? -45), perde = scenario.startsWith("leak");
const da = Date.now(), dico = t => console.log(((Date.now() - da) / 1000).toFixed(2).padStart(6) + "  " + t);

// The three phrases of the recording, without the silence between them, as loud as a phone held at arm's length.
const dati = fs.readFileSync(wav), campioni = new Int16Array(dati.buffer.slice(dati.byteOffset + dati.indexOf("data") + 8, dati.byteOffset + dati.length - (dati.length - dati.indexOf("data") - 8) % 2));
const frasi = [];
for (let i = 0, zeri = 1e9, ora = null; i < campioni.length; i++) {
  if (campioni[i]) { if (zeri > 43000) frasi.push(ora = []); zeri = 0; } else zeri++;
  if (ora && zeri < 43000) ora.push(campioni[i] / 32768 * 0.3);
}

const orecchio = new Orecchio(), bocca = new Bocca();
let linea = null, suona = false, inizio = 0, persona = null, n = 0, stop = 0, finite = 0, risposte = 0, riprese = 0;
let chiamata = "", vista = 0;
let ultime = 0, rombo = 0, onda = 0, muto = false, premuto = false, detta = 0;
const eco = new Float32Array(48000);                       // what left the loudspeaker in the last second
orecchio.port.fuori = pacco => {
  const testa = new DataView(pacco);
  testa.setUint8(0, 1); testa.setUint8(1, suona ? 1 : 0);
  if (linea?.readyState === 1) linea.send(muto && !premuto ? pacco.slice(0, 4) : pacco);
};
bocca.port.fuori = d => {
  if (d.suona && d.id === detta) return void (suona = true);         // it had run dry for a moment
  if (d.suona) { detta = d.id; suona = true; inizio = n; risposte++; dico("reply starts"); dopo(d.id); }
  if (d.finito) { suona = false; finite++; dico("reply ends"); if (linea?.readyState === 1) linea.send(JSON.stringify({ t: "finito", id: d.id })); dopo(0); }
};
function chiama() {
  const nuova = linea = new WebSocket(pagina.replace("http", "ws") + "/voce" + (chiamata && "/" + chiamata), { headers: { Origin: pagina } });
  linea.binaryType = "arraybuffer";
  linea.onopen = () => dico(chiamata ? "line open again" : "line open");
  linea.onmessage = ({ data }) => {
    if (nuova !== linea) return;
    if (typeof data !== "string") return bocca.port.onmessage({ data: { id: new DataView(data).getUint32(4, true), pcm: data.slice(8) } });
    const o = JSON.parse(data);
    if (o.t === "fine") bocca.port.onmessage({ data: { id: o.id, fine: true } });
    if (o.t === "basta") { stop++; dico("told to stop talking"); bocca.port.onmessage({ data: { basta: true } }); suona = false; }
    if (o.t === "eco") { riprese++; dico("reply taken up again"); orecchio.port.onmessage({ data: { eco: true } }); }
    if (o.t === "chiamata") { if (chiamata && chiamata !== o.id) dico("ANOTHER CALL"); chiamata = o.id; }
    if (o.t === "riga" && o.n > vista) { vista = o.n; dico(o.chi + ": " + o.testo.slice(0, 90)); }
  };
  linea.onclose = async e => {
    dico("line closed " + e.code);
    if (scenario !== "away" || nuova !== linea || e.code === 1000 && cadute++ === 0) return;
    dico("REFUSED " + await (await fetch(pagina + "/stato")).text());
    fine();
  };
}
let cadute = 0;
function cade(tra) {
  dico("LINE DROPPED");
  bocca.port.onmessage({ data: { basta: true } }); suona = false;
  if (scenario === "swap") linea = null; else linea.close();
  setTimeout(chiama, tra);
}
const parla = (i, tra) => setTimeout(() => { dico("person: phrase " + (i + 1)); persona = { x: frasi[i], i: 0 }; }, tra);
function dopo(id) {                                       // what happens next, at each start (id) and end (0) of a reply
  if (scenario === "drop" || scenario === "swap") {
    if (id && risposte === 1) setTimeout(cade, 2500, scenario === "swap" ? 50 : 2000);
    if (!id && finite === 1) parla(1, 1000);
    if (id && risposte === 3) setTimeout(fine, 1500);
  } else if (scenario === "grip") {
    if (id) setTimeout(fine, 1500);
  } else if (scenario === "talk") {
    if (!id && finite === 1) { parla(1, 500); setTimeout(() => tieni(2), 5000); }
    if (id && risposte === 2) setTimeout(fine, 1500);
  } else {
    if (id && risposte === 1 && scenario === "bang") setTimeout(() => {
      dico("BANG");
      persona = { x: Float32Array.from({ length: 24000 }, (_, i) => (Math.random() - 0.5) * 0.5 * Math.sin(Math.PI * i / 24000)), i: 0 };
    }, 5000);
    if (!id && finite === 1) parla(1, 1200);
    if (id && finite === 1) parla(2, 3000);
    if (id && finite === 1 && ++ultime === 2) setTimeout(fine, 1500);
  }
}
function tieni(i) {
  dico("button down"); premuto = true; linea.send('{"t":"premi"}');
  parla(i, 200);
  setTimeout(() => { dico("button up"); linea.send('{"t":"lascia"}'); setTimeout(() => { premuto = false; }, 300); }, 200 + frasi[i].length / 48 + 100);
}
function fine() { dico(`END replies=${risposte} finished=${finite} interruptions=${stop} again=${riprese}`); process.exit(0); }
setTimeout(() => { dico(`GAVE UP replies=${risposte} finished=${finite} interruptions=${stop} again=${riprese}`); process.exit(1); }, 45000);

// The audio clock: blocks of 128 samples, as a browser gives them.
setInterval(() => {
  for (const fino = (Date.now() - da) * 48; n < fino; n += 128) {
    const fuori = new Float32Array(128), dentro = new Float32Array(128);
    bocca.process([], [[fuori]]);
    for (let i = 0; i < 128; i++) {
      const t = n + i;
      eco[t % 48000] = fuori[i];
      const eta = (t - inizio) / 48000, db = perde && eta < 1.2 ? decibel + (-45 - decibel) * Math.max(0, eta - 0.2) : perde ? -45 : decibel;
      const soffio = Math.random() - 0.5;
      rombo += (soffio - rombo) * 0.03;
      if (t % 24000 === 0) onda = 0.5 + Math.random();
      dentro[i] = (scenario === "street" ? rombo * onda * 0.15 : scenario === "talk" ? rombo * onda * 0.6 : soffio * 0.002) + eco[(t - 5760 + 48000) % 48000] * 10 ** (db / 20) + (persona?.x[persona.i++] ?? 0);
    }
    orecchio.process([[dentro], [fuori]]);
  }
}, 10);
const saluta = async id => (await fetch(pagina + "/riaggancia", { method: "POST", body: id, headers: { Origin: pagina } })).status;
async function saluti() {
  await new Promise(f => setTimeout(f, 1500));
  const vecchia = chiamata;
  dico("LINE DROPPED"); linea.close(); chiamata = "";
  setTimeout(chiama, 500);
  await new Promise(f => setTimeout(f, 1500));
  dico(`goodbye with the old number ${await saluta(vecchia)}, still on: ${linea.readyState === 1 && !!chiamata && chiamata !== vecchia}`);
  dico("LINE DROPPED"); linea.close();
  await new Promise(f => setTimeout(f, 700));
  dico("goodbye without a line " + await saluta(chiamata));
  setTimeout(fine, 300);
}
chiama();
if (scenario === "away") setTimeout(cade, 3000, 4000);
else if (scenario === "bye") saluti();
else if (scenario === "grip") {
  setTimeout(() => { muto = premuto = true; linea.send('{"t":"muto","si":true}'); linea.send('{"t":"premi"}'); parla(0, 200); }, 1000);
  setTimeout(() => { premuto = false; cade(1500); }, 2300);
  setTimeout(() => { linea.send('{"t":"muto","si":true}'); tieni(1); }, 5500);
} else if (scenario === "talk") setTimeout(() => { muto = true; linea.send('{"t":"muto","si":true}'); tieni(0); }, 1000);
else parla(0, 1000);
