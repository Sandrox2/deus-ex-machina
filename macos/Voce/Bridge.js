// Injected in the main frame of the local Voce page. Never forward speech or audio to Swift.
(() => {
  if (location.origin !== "http://127.0.0.1:18770" || window.voceDesktop) return;
  const post = message => window.webkit.messageHandlers.voce.postMessage(message);
  const tracks = new Set();
  let intended = false, busy = false, desiredRevision = 0;
  let meter = null;
  function stopTracks() {
    for (const track of tracks) track.stop();
    tracks.clear();
    meter = null;
  }

  const media = navigator.mediaDevices;
  if (media?.getUserMedia) {
    const capture = media.getUserMedia.bind(media);
    media.getUserMedia = async options => {
      if (!intended || options.video) throw new Error("Microfono disattivato");
      const revision = desiredRevision;
      const stream = await capture(options);
      if (!intended || revision !== desiredRevision) {
        stream.getTracks().forEach(t => t.stop());
        throw new Error("Ascolto annullato");
      }
      for (const track of stream.getAudioTracks()) {
        tracks.add(track);
        track.addEventListener("ended", () => {
          if (tracks.delete(track) && intended) post({type:"intent", on:false});
        });
      }
      // Reuse the page's audio context, without connecting the microphone to the speakers.
      try {
        meter = ctxAudio.createAnalyser();
        meter.fftSize = 512;
        ctxAudio.createMediaStreamSource(stream).connect(meter);
      } catch { meter = null; }
      return stream;
    };
  }

  const samples = new Float32Array(512);
  let previous = "";
  function report() {
    if (typeof attivo === "undefined") return;
    const cls = document.getElementById("spia")?.className;
    const on = intended && attivo && [...tracks].some(t => t.readyState === "live");
    const state = !on ? "off" : cls === "parli" ? "input" : parlo ? "output" : "ready";
    let level = 0;
    if (meter && state === "input") {
      meter.getFloatTimeDomainData(samples);
      level = Math.min(1, Math.sqrt(samples.reduce((sum,v) => sum + v*v,0)/samples.length)*8);
    }
    if (state !== previous || state === "input") {
      previous = state;
      post({type:"state", state, level});
    }
  }

  async function reconcile() {
    if (busy) return;
    busy = true;
    const button = document.getElementById("parla");
    button.disabled = true;
    try {
      do {
        const revision = desiredRevision;
        if (intended && !attivo) {
          try { await avvia(); }
          catch (e) {
            await chiudi().catch(()=>{});
            stato("Microfono non disponibile. Controlla i permessi e riprova.");
          }
          if (revision === desiredRevision && !attivo) {
            intended = false;
            stopTracks();
            post({type:"failed"});
          }
        }
        if (!intended || revision !== desiredRevision) {
          stopTracks();
          await chiudi().catch(()=>{});
        }
        if (revision === desiredRevision) break;
      } while (true);
    } finally { busy = false; button.disabled = false; report(); }
  }

  window.voceDesktop = {
    listen(on) {
      if (!on) stopTracks();
      if (on === intended && (busy || on === attivo)) return;
      intended = on;
      desiredRevision++;
      reconcile();
    }
  };
  window.addEventListener("pagehide", stopTracks);
  document.addEventListener("DOMContentLoaded", () => {
    const button = document.getElementById("parla");
    if (!button || typeof avvia !== "function" || typeof chiudi !== "function") return;
    button.onclick = event => {
      if (event.isTrusted) post({type:"intent", on:!intended});
    };
    setInterval(report, 90);
    post({type:"ready"});
  }, {once:true});
})();
