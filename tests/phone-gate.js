// Who gets in and who does not, byte by byte, against the real server. node tests/phone-gate.js <phone-test>
const net = require("node:net"), { spawn } = require("node:child_process"), assert = require("node:assert"), crypto = require("node:crypto");
const porta = 18890, casa = "mac.example.ts.net:18772", codice = "0123456789abcdef".repeat(2);
const altra = porta + 1;           // the same server, with a call on
const accendi = (p, ...modo) => spawn(process.argv[2], ["gate", ...modo], { env: { ...process.env, VOCE_PORTS: p }, stdio: ["ignore", "pipe", "inherit"] });
const server = accendi(porta), occupato = accendi(altra, "call");
let secondo;                       // comes to a port that is already taken
process.on("exit", () => { for (const s of [server, occupato, secondo]) s?.kill(); });

const BENE = { Host: casa, "Tailscale-User-Login": "owner@example.com" }, PAGINA = { ...BENE, Origin: "https://" + casa };
const LINEA = { ...PAGINA, Cookie: "a=1; __Host-voce=prova", Connection: "Upgrade", Upgrade: "websocket",
                "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": crypto.randomBytes(16).toString("base64") };
// Sends exactly these bytes; resolves with everything that came back until the server closed or `ms` passed.
const manda = (testo, ms = 400, poi, dove = porta) => new Promise(fatto => {
  let tutto = Buffer.alloc(0), chiusa = false;
  const c = net.connect(dove, "127.0.0.1", () => { c.write(testo); if (poi) setTimeout(() => c.write(poi), 60); });
  const fine = () => { clearTimeout(orologio); c.destroy(); fatto({ stato: +tutto.toString("latin1").slice(9, 12), testo: tutto.toString("latin1"), dati: tutto, chiusa }); };
  const orologio = setTimeout(fine, ms);
  c.on("data", d => { tutto = Buffer.concat([tutto, d]); });
  c.on("close", () => { chiusa = true; fine(); });
  c.on("error", () => {});
});
const chiede = (metodo, percorso, testate, corpo = "", ms, dove) =>
  manda(`${metodo} ${percorso} HTTP/1.1\r\n` + Object.entries(testate).map(([k, v]) => `${k}: ${v}\r\n`).join("") + (corpo ? `Content-Length: ${corpo.length}\r\n` : "") + "\r\n" + corpo, ms, null, dove);
const durante = percorso => chiede("GET", percorso, LINEA, "", 400, altra);
const senza = (o, k) => { const { [k]: _, ...resto } = o; return resto; };
const telaio = (op, corpo, { maschera = true, fine = true, riservati = 0 } = {}) => {
  const b = Buffer.from(corpo), m = crypto.randomBytes(4), testa = [(fine ? 0x80 : 0) | riservati | op];
  if (b.length < 126) testa.push((maschera ? 0x80 : 0) | b.length);
  else if (b.length < 65536) testa.push((maschera ? 0x80 : 0) | 126, b.length >> 8, b.length & 255);
  else testa.push((maschera ? 0x80 : 0) | 127, 0, 0, 0, 0, b.length >>> 24, b.length >> 16 & 255, b.length >> 8 & 255, b.length & 255);
  return Buffer.concat([Buffer.from(testa), maschera ? m : Buffer.alloc(0), maschera ? b.map((v, i) => v ^ m[i & 3]) : b]);
};
const linea = async (...telai) => {
  const testa = "GET /voce HTTP/1.1\r\n" + Object.entries(LINEA).map(([k, v]) => `${k}: ${v}\r\n`).join("") + "\r\n";
  const r = await manda(testa, 500, Buffer.concat(telai));
  assert.equal(r.stato, 101);
  return { ...r, dopo: r.dati.subarray(r.dati.indexOf("\r\n\r\n") + 4) };
};

const pronto = s => new Promise(f => s.stdout.once("data", d => f(String(d))));
Promise.all([pronto(server), pronto(occupato)]).then(async uscite => {
  for (const u of uscite) assert.match(u, /listening/);
  secondo = accendi(porta);
  const esito = pronto(secondo);
  const attesi = [
    ["the page", 200, chiede("GET", "/", BENE)],
    ["another account", 403, chiede("GET", "/", { ...BENE, "Tailscale-User-Login": "guest@example.com" })],
    ["nobody said who it is", 403, chiede("GET", "/", senza(BENE, "Tailscale-User-Login"))],
    ["straight to the local port", 403, chiede("GET", "/", { ...BENE, Host: "127.0.0.1:" + porta })],
    ["a name that points here (DNS rebinding)", 403, chiede("GET", "/", { ...BENE, Host: "evil.example:18772" })],
    ["two accounts in one request", 400, chiede("GET", "/", { ...BENE, "tailscale-user-login": "guest@example.com" })],
    ["a file that does not exist", 404, chiede("GET", "/../../etc/passwd", BENE)],
    ["another method", 400, chiede("DELETE", "/", BENE)],
    ["old HTTP", 400, manda("GET / HTTP/1.0\r\n\r\n")],
    ["a body in pieces", 400, chiede("POST", "/abbina", { ...PAGINA, "Transfer-Encoding": "chunked" })],
    ["a body too long", 400, chiede("POST", "/abbina", PAGINA, "x".repeat(2000))],
    ["pairing from another site", 403, chiede("POST", "/abbina", { ...PAGINA, Origin: "https://evil.example" }, codice)],
    ["pairing from no site", 403, chiede("POST", "/abbina", BENE, codice)],
    ["a wrong code", 403, chiede("POST", "/abbina", PAGINA, "f".repeat(32))],
    ["an empty code", 403, chiede("POST", "/abbina", PAGINA)],
    ["voice without a paired phone", 403, chiede("GET", "/voce", senza(LINEA, "Cookie"))],
    ["voice with a wrong secret", 403, chiede("GET", "/voce", { ...LINEA, Cookie: "__Host-voce=altro" })],
    ["voice opened by another site", 403, chiede("GET", "/voce", { ...LINEA, Origin: "https://evil.example" })],
    ["voice with another account", 403, chiede("GET", "/voce", { ...LINEA, "Tailscale-User-Login": "guest@example.com" })],
    ["voice without a WebSocket", 400, chiede("GET", "/voce", senza(LINEA, "Upgrade"))],
    ["the screen outside a call", 409, chiede("GET", "/schermo/", LINEA)],
    ["a line back to a call that is over", 409, chiede("GET", "/voce/c1", LINEA)],
    ["a line back to no call", 409, chiede("GET", "/voce/", LINEA)],
    ["a call", 101, chiede("GET", "/voce", LINEA)],
    ["a line back to the call that is on", 101, durante("/voce/c1")],
    ["a line back to another call", 409, durante("/voce/c2")],
    ["the screen of the call that is on", 101, durante("/schermo/c1")],
    ["the screen of another call", 409, durante("/schermo/c2")],
    ["the screen during a call, wrong secret", 403, chiede("GET", "/schermo/c1", { ...LINEA, Cookie: "__Host-voce=altro" }, "", 400, altra)],
  ];
  for (const [nome, stato, risposta] of attesi) assert.equal((await risposta).stato, stato, nome);

  const pagina = await chiede("GET", "/", BENE);
  assert.match(pagina.testo, /Content-Security-Policy: default-src 'none'; script-src 'self'; .*frame-ancestors 'none'/);
  assert.match(pagina.testo, /Cache-Control: no-store/);
  const stato = async (testate, dove) => JSON.parse((await chiede("GET", "/stato", testate, "", 400, dove)).testo.split("\r\n\r\n")[1]);
  assert.deepEqual(await stato({ ...BENE, Cookie: "__Host-voce=prova" }), { abbinato: true, chiamata: "" });
  assert.deepEqual(await stato({ ...BENE, Cookie: "__Host-voce=prova" }, altra), { abbinato: true, chiamata: "c1" });
  assert.deepEqual(await stato(BENE, altra), { abbinato: false, chiamata: "" });

  // Hanging up without a line: the paired phone, from its own page, and only the call it was on.
  const saluto = async (testate, id) => (await chiede("POST", "/riaggancia", { ...PAGINA, Cookie: "__Host-voce=prova", ...testate }, id, 400, altra)).stato;
  assert.deepEqual([await saluto({ Cookie: "a=1" }, "c1"), await saluto({ Origin: "https://evil.example" }, "c1"), await saluto({}, "c2"), await saluto({}, ""),
                    await saluto({}, "c1"), await saluto({}, "c1")], [403, 403, 409, 409, 200, 409]);

  // The code works once, and what it gives opens the line.
  const [prima, seconda] = [await chiede("POST", "/abbina", PAGINA, codice), await chiede("POST", "/abbina", PAGINA, codice)];
  assert.deepEqual([prima.stato, seconda.stato], [200, 403], "a code is good once");
  const biscotto = prima.testo.match(/Set-Cookie: (__Host-voce=[0-9a-f]{64}); Path=\/; Secure; HttpOnly; SameSite=Strict/)[1];
  assert.equal((await chiede("GET", "/voce", { ...LINEA, Cookie: biscotto })).stato, 101);

  // Frames: whole, in pieces with a ping in the middle, and everything a browser never sends.
  assert.equal((await linea(telaio(1, "ciao"))).dopo.subarray(2).toString(), "echo ciao");
  const pezzi = (await linea(telaio(1, "ci", { fine: false }), telaio(9, "?"), telaio(0, "ao"))).dopo;
  assert.deepEqual([pezzi[0], pezzi.subarray(5).toString()], [0x8a, "echo ciao"]);
  assert.equal((await linea(telaio(2, Buffer.alloc(1284, 7)))).dopo.length, 1284 + 4);
  for (const [nome, ...storti] of [
    ["not masked", telaio(1, "ciao", { maschera: false })], ["too long", telaio(2, Buffer.alloc(70000))],
    ["reserved bits", telaio(1, "ciao", { riservati: 0x40 })], ["a ping in pieces", telaio(9, "?", { fine: false })],
    ["a second start", telaio(1, "a", { fine: false }), telaio(1, "b")], ["an end without a start", telaio(0, "b")],
    ["an unknown kind", telaio(3, "b")], ["not text", telaio(1, Buffer.from([0xff, 0xfe]))]]) {
    const r = await linea(...storti);
    assert.ok(r.chiusa && r.dopo[0] === 0x88, nome + " closes the line");
  }

  // Someone who opens and says nothing, or never finishes, is shown the door; so is a head without an end.
  const lenti = await Promise.all([manda("", 1800), manda("GET / HTTP/1.1\r\nHost: ", 1800), manda("GET / HTTP/1.1\r\nA: " + "b".repeat(40000), 1800)]);
  assert.ok(lenti.every(r => r.chiusa && !r.dati.length), "slow callers are dropped");
  assert.match(await esito, /failed/, "a port that is taken is not shared");
  console.log(`OK: phone server, ${attesi.length} callers let in or kept out, a goodbye without a line, one-time code, frames, slow callers, port taken`);
  process.exit(0);
}).catch(e => { console.error(e); process.exit(1); });
