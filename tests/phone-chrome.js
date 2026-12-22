// The phone, played by a browser with a recording as its microphone. node tests/phone-chrome.js <browser> <wav> [seconds] [picture.png]
// After the call: the page without the Mac, a second call hung up while its line is down, a third before it is connected.
const { spawn } = require("node:child_process"), fs = require("node:fs"), os = require("node:os"), path = require("node:path");
const [browser, wav, secondi = "26", foto] = process.argv.slice(2);
const casa = fs.mkdtempSync(path.join(os.tmpdir(), "voce-phone-"));
const attendi = ms => new Promise(f => setTimeout(f, ms));
const chrome = spawn(browser, ["--headless=new", "--remote-debugging-port=0", "--user-data-dir=" + casa, "--no-first-run", "--mute-audio", "--use-mock-keychain", "--password-store=basic",
  "--disable-background-networking", "--disable-component-update", "--disable-sync", "--no-default-browser-check",
  "--use-fake-ui-for-media-stream", "--disable-features=AudioServiceSandbox,AudioServiceOutOfProcess", "--use-fake-device-for-media-stream", "--use-file-for-fake-audio-capture=" + wav + "%noloop",
  "--window-size=402,874", "about:blank"], { stdio: "ignore" });
process.on("exit", () => { chrome.kill(); fs.rmSync(casa, { recursive: true, force: true, maxRetries: 3 }); });
(async () => {
  const file = path.join(casa, "DevToolsActivePort");
  for (let i = 0; i < 100 && !fs.existsSync(file); i++) await attendi(100);
  const porta = fs.readFileSync(file, "utf8").split("\n")[0];
  const pagina = (await (await fetch(`http://127.0.0.1:${porta}/json`)).json()).find(p => p.type === "page");
  const linea = new WebSocket(pagina.webSocketDebuggerUrl), attese = new Map();
  await new Promise(f => linea.onopen = f);
  let n = 0;
  linea.onmessage = ({ data }) => {
    const m = JSON.parse(data);
    if (m.id) return attese.get(m.id)(m.result);
    if (m.method === "Runtime.exceptionThrown") console.log("PAGE EXCEPTION", m.params.exceptionDetails.exception?.description);
    if (m.method === "Runtime.consoleAPICalled" || m.method === "Log.entryAdded") console.log("PAGE LOG", m.params.entry?.text ?? m.params.args.map(a => a.value).join(" "));
  };
  const chiedi = (method, params = {}) => new Promise(f => { attese.set(++n, f); linea.send(JSON.stringify({ id: n, method, params })); });
  const js = async (expression, userGesture = false) => (await chiedi("Runtime.evaluate", { expression, userGesture, awaitPromise: true, returnByValue: true })).result.value;
  await chiedi("Runtime.enable"); await chiedi("Log.enable"); await chiedi("Page.enable");
  await chiedi("Emulation.setDeviceMetricsOverride", { width: 402, height: 778, deviceScaleFactor: 3, mobile: true });
  await chiedi("Page.navigate", { url: `http://127.0.0.1:${+(process.env.VOCE_PORTS || 18790) + 1}/` });
  await attendi(900);
  console.log("PAGE before:", await js("$('messaggio').textContent + ' | button hidden: ' + $('chiama').hidden"));
  await js("$('chiama').click()", true);
  await attendi(+secondi * 1000);
  console.log("PAGE", await js(`JSON.stringify({ stato: document.body.dataset.stato, messaggio: $('messaggio').textContent, etichetta: $('etichetta').textContent,
    hz: chiamata?.suono.contesto.sampleRate, diretta: !!chiamata?.suono.diretta, quadri: schermo.quadri, indietro: schermo.inAttesa, w: schermo.quadro.width, h: schermo.quadro.height,
    righe: [...$('righe').children].map(p => p.className + ': ' + p.textContent) }, null, 1)`));
  const scatta = async nome => fs.writeFileSync(foto.replace(".png", nome + ".png"), Buffer.from((await chiedi("Page.captureScreenshot", { format: "png" })).data, "base64"));
  if (foto) {
    await scatta("");
    await js("$('muto').click(); $('nuova').hidden = false");
    await scatta("-buttons");
    await js("$('nuova').hidden = true");
    await chiedi("Emulation.setDeviceMetricsOverride", { width: 874, height: 402, deviceScaleFactor: 3, mobile: true });
    await attendi(700);
    await scatta("-sideways");
  }
  await js("$('chiudi').click()", true);
  await attendi(700);
  const dice = () => js("document.body.dataset.stato + ' | ' + $('messaggio').textContent.split('\\n')[0] + ' | button ' + ($('chiama').hidden ? 'hidden' : 'shown')");
  const torna = async () => { await js("document.dispatchEvent(new Event('visibilitychange'))"); await attendi(400); return dice(); };
  console.log("PAGE after:", await dice());
  await js("$('chiama').hidden = true");
  console.log("PAGE back in front, it could not call before:", await torna());
  await chiedi("Network.enable");
  const rete = offline => chiedi("Network.emulateNetworkConditions", { offline, latency: 0, downloadThroughput: -1, uploadThroughput: -1 });
  await rete(true);
  await js("$('chiama').click()", true);
  await attendi(1200);
  console.log("PAGE without the Mac:", await dice());
  console.log("PAGE back in front, the reason stays:", await torna());
  await rete(false);
  await js("$('chiama').click()", true);
  await attendi(1500);
  console.log("PAGE second call:", await js("document.body.dataset.stato + ' | ' + $('etichetta').textContent"));
  await js("chiamata.linea.close(); new Promise(f => setTimeout(f, 30)).then(() => { console.log('line ' + chiamata.linea?.readyState); $('chiudi').click(); })", true);
  await attendi(600);
  console.log("PAGE hung up without a line:", await dice());
  await js("{ const vera = Chiamata.prototype.collega; Chiamata.prototype.collega = function () { Chiamata.prototype.collega = vera; vera.call(this); console.log('line ' + this.linea.readyState); $('chiudi').click(); }; } $('chiama').click()", true);
  await attendi(900);
  console.log("PAGE hung up while connecting:", await dice());
  process.exit(0);
})().catch(e => { console.log("BROWSER ERROR", e); process.exit(1); });
