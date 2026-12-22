// Stands in for `tailscale serve` in the tests: adds who is calling, and the cookie of a paired phone, to every request.
// node tests/phone-proxy.js <listen port> <Voce port> <login> [cookie secret]
const net = require("node:net");
const [ascolto, voce, login, segreto] = process.argv.slice(2);
net.createServer(fuori => {
  let testa = Buffer.alloc(0), dentro = null;
  fuori.on("data", dati => {
    if (dentro) return dentro.write(dati);
    testa = Buffer.concat([testa, dati]);
    const fine = testa.indexOf("\r\n\r\n");
    if (fine < 0) return;
    const righe = testa.subarray(0, fine).toString().split("\r\n").filter(r => !/^(tailscale-user-login|cookie|connection: keep-alive)/i.test(r));
    righe.push(`Tailscale-User-Login: ${login}`);
    if (segreto) righe.push(`Cookie: altro=1; __Host-voce=${segreto}`);
    dentro = net.connect(+voce, "127.0.0.1");
    dentro.on("data", d => fuori.write(d));
    dentro.on("close", () => fuori.end());
    dentro.on("error", () => fuori.destroy());
    dentro.write(righe.join("\r\n") + "\r\n\r\n");
    dentro.write(testa.subarray(fine + 4));
  });
  fuori.on("close", () => dentro?.end());
  fuori.on("error", () => dentro?.destroy());
}).listen(+ascolto, "127.0.0.1");
