// Stands in for `tailscale serve` in the tests: adds who is calling, and the cookie of a paired phone, to every request.
// node tests/phone-proxy.js <listen port> <Voce port> <login> [cookie secret]
// GET /taglia/tutto/<ms> cuts every line and lets nobody in for a while; /taglia/meta/<ms> cuts them on the phone's side
// only, and Voce does not know; after /taglia/linea/<ms> a line that tries to come back gets no answer, all the rest does.
const net = require("node:net");
const [ascolto, voce, login, segreto] = process.argv.slice(2);
const linee = new Set();
let chiuso = 0, sospeso = 0;
net.createServer(fuori => {
  if (Date.now() < chiuso) return fuori.destroy();
  let testa = Buffer.alloc(0), dentro = null;
  fuori.on("data", dati => {
    if (dentro) return dentro.write(dati);
    testa = Buffer.concat([testa, dati]);
    const fine = testa.indexOf("\r\n\r\n");
    if (fine < 0) return;
    const taglio = testa.toString("latin1").match(/^GET \/taglia\/(tutto|meta|linea)\/(\d+) /);
    if (taglio) {
      if (taglio[1] === "linea") sospeso = Date.now() + +taglio[2]; else chiuso = Date.now() + +taglio[2];
      for (const l of linee) { l.meta = taglio[1] === "meta"; l.fuori.destroy(); }
      return fuori.end("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    }
    if (Date.now() < sospeso && /\r\nupgrade:/i.test(testa.toString("latin1"))) return;
    const righe = testa.subarray(0, fine).toString().split("\r\n").filter(r => !/^(tailscale-user-login|connection: keep-alive)/i.test(r) && !(segreto && /^cookie/i.test(r)));
    righe.push(`Tailscale-User-Login: ${login}`);
    if (segreto) righe.push(`Cookie: altro=1; __Host-voce=${segreto}`);
    dentro = net.connect(+voce, "127.0.0.1");
    const linea = { fuori };
    linee.add(linea);
    fuori.on("close", () => { linee.delete(linea); if (!linea.meta) dentro.end(); });
    dentro.on("data", d => fuori.write(d));
    dentro.on("close", () => fuori.end());
    dentro.on("error", () => fuori.destroy());
    dentro.write(righe.join("\r\n") + "\r\n\r\n");
    dentro.write(testa.subarray(fine + 4));
  });
  fuori.on("error", () => dentro?.destroy());
}).listen(+ascolto, "127.0.0.1");
