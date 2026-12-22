// Run the actual page callbacks in a synthetic browser. No microphone or external requests.
const fs = require("node:fs"), vm = require("node:vm"), assert = require("node:assert/strict");
const html = fs.readFileSync(__dirname + "/../src/voice/voce_mcp.html", "utf8");
const requests = [];
const element = () => ({prepend(){}, remove(){}});
const context = {window:{addEventListener(){}}, document:{getElementById:element,createElement:element},
  crypto: require("node:crypto"), fetch: async (url,opt) => {
    requests.push({url, size:opt.body.length});
    return {ok:true,json:async()=>({testo:"Fammi vedere Safari",gestita:false})};
  }};
vm.createContext(context);
vm.runInContext(html.split("<script>")[1].split("</script>")[0],context);
const cb = vm.runInContext("attivo=true; ascoltoLive(sessioneVoce,true)", context);
async function frames(n, p){
  for(let i=0;i<n;i++) {
    cb.onFrameProcessed({isSpeech:p},new Float32Array(512));
    await new Promise(resolve=>setImmediate(resolve));
  }
}
(async()=>{
  await frames(8,0);
  cb.onSpeechStart();
  await frames(20,.95);
  assert.equal(requests.length,1);
  assert.equal(requests[0].size,12288);
  await frames(14,.05);
  assert.equal(requests.length,2);
  assert.equal(requests[1].size,15360);
  assert(requests[0].url.endsWith("/parziale"));
  assert(requests[1].url.endsWith("/pausa"));   // the one sent as a pause begins may run a whole short command
  await frames(20,.9);
  assert(requests.length>2);
  cb.onVADMisfire();
  assert.equal(vm.runInContext("dettatura",context),null);
  assert.equal(context.eco("No, aspetta", "No, aspetta"), false);
  assert.equal(context.eco("Sì.", "Vuoi che apra la pagina?"), false);
  assert.equal(context.eco("Sì.", "Sì, la apro."), true);
  console.log("OK: partial cadence, pause, resumption, misfire and interruption");
})().catch(err=>{console.error(err); process.exitCode=1;});
