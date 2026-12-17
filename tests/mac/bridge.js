const fs = require("node:fs"), vm = require("node:vm"), assert = require("node:assert/strict");
const bridge = fs.readFileSync(__dirname + "/../../macos/Voce/Bridge.js","utf8");
const html = fs.readFileSync(__dirname + "/../../src/voice/voce_mcp.html","utf8");
const tick = () => new Promise(resolve=>setImmediate(resolve));
async function run(){
  const nodes = {}, events = [], hooks = {}, tracks = [];
  let onReady, report, capture;
  const media = {getUserMedia: async () => {
    const t = {readyState:"live", addEventListener(){}, stop(){this.readyState="ended"}};
    tracks.push(t);
    if(capture) await capture;
    return {getAudioTracks:()=>[t], getTracks:()=>[t]};
  }};
  const scope = {
    location:{origin:"http://127.0.0.1:18770"},
    navigator:{mediaDevices:media}, webkit:{messageHandlers:{voce:{postMessage:m=>events.push(m)}}},
    addEventListener:(name,fn)=>(hooks[name]??=[]).push(fn),
    setInterval:fn=>report=fn,
    document:{getElementById:id=>nodes[id]??={classList:{add(){},remove(){}}},addEventListener:(n,fn)=>onReady=fn},
    AudioContext:class {resume(){return Promise.resolve()}},
    fetch:url=>url.endsWith("/stato") ? Promise.resolve({json:()=>({pronto:true})}) : new Promise(()=>{}),
    vad:{MicVAD:{new:async config=>{await config.getStream();return {start(){},async destroy(){}}}}}
  };
  scope.window=scope;
  vm.createContext(scope);
  vm.runInContext(bridge,scope);
  vm.runInContext(html.split("<script>")[1].split("</script>")[0],scope);
  onReady();
  report();
  assert.equal(tracks.length,0);
  nodes.parla.onclick({isTrusted:false});
  assert.equal(events.some(e=>e.type==="intent"),false);
  nodes.parla.onclick({isTrusted:true});
  assert.equal(events.at(-1).on,true);
  scope.voceDesktop.listen(true);
  await tick();
  report();
  assert.equal(events.at(-1).state,"ready");
  scope.voceDesktop.listen(false);
  assert.equal(tracks[0].readyState,"ended");
  await tick();
  for(let i=0;i<100;i++)report();
  assert.equal(tracks.length,1);
  let release;
  capture=new Promise(resolve=>release=resolve);
  scope.voceDesktop.listen(true);
  await tick();
  scope.voceDesktop.listen(false);
  release();
  await tick();
  assert.equal(tracks[1].readyState,"ended");
  assert.equal(vm.runInContext("attivo",scope),false);
  await assert.rejects(media.getUserMedia({audio:true}));
  scope.voceDesktop.listen(true);
  await tick();
  await assert.rejects(media.getUserMedia({video:true}));
  hooks.pagehide.forEach(fn=>fn());
  assert(tracks.every(t=>t.readyState==="ended"));
  console.log("OK: real page + injected bridge, pause, late consent, video denial, navigation");
}
run().catch(e=>{console.error(e);process.exitCode=1});
