// The page's audio worklets, without a browser: rates, joins, the end of a reply, interruptions, echo of a reply that cut itself.
const assert = require("node:assert");
globalThis.registerProcessor = () => {};
globalThis.AudioWorkletProcessor = class { constructor() { this.port = { postMessage: d => this.port.fuori?.(d) }; } };
const carica = hz => { globalThis.sampleRate = hz; const f = require.resolve("../macos/Voce/Phone/phone-audio.js"); delete require.cache[f]; return require(f); };
const rms = x => Math.sqrt(x.reduce((a, v) => a + v * v, 0) / x.length);
const seno = (n, f, hz, a = 0.5) => Float32Array.from({ length: n }, (_, i) => a * Math.sin(2 * Math.PI * f * i / hz));

for (const hz of [48000, 44100, 24000, 16000]) {
  const { Ricampionatore, Orecchio, Bocca } = carica(hz);
  // One second of a 440 Hz note, in blocks: same length, same loudness, and no click where the blocks meet.
  const r = new Ricampionatore(hz, 16000), fuori = [];
  for (let i = 0, x = seno(hz, 440, hz); i < hz; i += 128) fuori.push(...r.passa(x.subarray(i, i + 128)));
  assert.ok(Math.abs(fuori.length - 16000) < 40, `${hz}: ${fuori.length} samples`);
  assert.ok(Math.abs(rms(fuori.slice(200, -200)) - 0.3536) < 0.003, `${hz}: loudness`);
  let salto = 0; for (let i = 201; i < fuori.length - 200; i++) salto = Math.max(salto, Math.abs(fuori[i] - fuori[i - 1]));
  assert.ok(salto < 0.5 * 2 * Math.PI * 440 / 16000 * 1.05, `${hz}: a click of ${salto}`);
  // What cannot be heard at the new rate must disappear, not come back as another sound.
  if (hz >= 44100) { const a = new Ricampionatore(hz, 16000).passa(seno(hz, 11000, hz)); assert.ok(rms(a.slice(200, -200)) < 0.002, `${hz}: aliasing`); }

  const o = new Orecchio(), pacchi = [];
  o.port.fuori = p => pacchi.push(p);
  for (let i = 0, x = seno(hz, 440, hz); i < hz; i += 128) o.process([[x.subarray(i, i + 128)], []]);
  assert.ok(pacchi.length === 24 || pacchi.length === 25);
  assert.ok(pacchi.every(p => p.byteLength === 1284));

  // Half a second of reply: starts, plays it all, ends once with its own number. An interruption is silent at once.
  const b = new Bocca(), detti = [], pcm = Int16Array.from(seno(12000, 440, 24000), v => v * 32767), suono = [];
  b.port.fuori = m => detti.push(m);
  const gira = n => { for (let i = 0; i < n; i += 128) { const f = new Float32Array(128); b.process([], [[f]]); suono.push(...f); } };
  b.port.onmessage({ data: { id: 7, pcm: pcm.buffer.slice(0) } });
  b.port.onmessage({ data: { id: 7, fine: true } });
  gira(hz);
  assert.deepEqual(detti, [{ suona: true, id: 7 }, { finito: true, id: 7 }]);
  assert.ok(Math.abs(suono.filter(v => v).length / hz - 0.5) < 0.01, `${hz}: half a second of sound`);
  b.port.onmessage({ data: { id: 8, pcm: pcm.buffer.slice(0) } });
  gira(hz / 5); suono.length = 0;
  b.port.onmessage({ data: { basta: true } });
  gira(hz / 5);
  assert.equal(rms(suono), 0, "an interruption is silent at once");
}

// Echo at a tenth of the reply: untouched until a reply has cut itself, then turned down; someone speaking over it is not.
const { Orecchio } = carica(48000), o = new Orecchio();
let ultimo;
o.port.fuori = p => { ultimo = rms(Array.from(new Int16Array(p, 4), v => v / 32768)); };
const sente = (secondi, eco, persona) => { for (let i = 0; i < secondi * 375; i++) { const voce = seno(128, 750, 48000, 0.3); o.process([[voce.map((v, k) => v * eco + persona * Math.sin(k * 0.3))], [voce]]); } return ultimo; };
assert.ok(sente(1, 0.1, 0) > 0.018, "nothing is touched at first");
o.port.onmessage({ data: { eco: true } });
assert.ok(sente(1, 0.1, 0) < 0.006, "then the echo is turned down");
assert.ok(sente(0.3, 0.1, 0.2) > 0.1, "a person over it is heard");
console.log("OK: phone audio at 48, 44.1, 24 and 16 kHz, joins, end of a reply, interruption, echo");
