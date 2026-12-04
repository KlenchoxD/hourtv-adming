import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const script = readFileSync(new URL('../assets/openplayer_capture.js', import.meta.url), 'utf8');
function page({host = 'openplayer.sbs', videos = [], tracks = []} = {}) {
  const results = [];
  let tick;
  class Xhr {
    addEventListener(_, fn) { this.loaded = fn; }
    open() {}
  }
  const window = {fetch:async()=>{}, flutter_inappwebview:{callHandler:async(_,data)=>results.push(data)}};
  const context = {window,location:{hostname:host,origin:`https://${host}`},XMLHttpRequest:Xhr,
    ArrayBuffer,TextDecoder,Promise,setTimeout:fn=>fn(),setInterval:fn=>(tick=fn),clearInterval:()=>{},
    document:{querySelectorAll:selector=>selector === 'video' ? videos : selector === 'video track' ? tracks : []}};
  vm.runInNewContext(script,context);
  return {results, tick:()=>tick?.(), xhr(body) {
    const xhr = new Xhr(); xhr.open(); xhr.status = 200;
    xhr.responseType='arraybuffer'; xhr.response=new TextEncoder().encode(body).buffer;
    xhr.responseURL='https://cdn.test/master.m3u8?token=private'; xhr.loaded();
  }};
}
test('ignores codec probes and captures binary HLS playlists from the player', async()=>{
  const p = page({videos:[{currentSrc:'https://openplayer.sbs/blank.mp4',readyState:0,
    play:async()=>{},getClientRects:()=>[{}]}]});
  p.tick(); await Promise.resolve();
  assert.equal(p.results.length,0);
  p.xhr('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=10\nvideo.m3u8\n');
  await new Promise(setImmediate);
  assert.equal(p.results.length,1);
  assert.equal(p.results[0].format,'hls');
});
test('retains real caption labels and ignores other origins and DRM',async()=>{
  const p=page({tracks:[{kind:'subtitles',src:'https://cdn.test/es.vtt',label:'Español',srclang:'es',default:true}]});
  p.xhr('#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="key"\n');
  await Promise.resolve(); assert.equal(p.results.length,0);
  p.xhr('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=10\nvideo.m3u8\n');
  await new Promise(setImmediate);
  assert.equal(p.results[0].subtitles[0].languageCode,'es');
  const foreign=page({host:'ads.test'}); foreign.tick();
  assert.equal(foreign.results.length,0);
});
