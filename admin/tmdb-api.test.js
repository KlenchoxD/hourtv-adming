'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const handler = require('./api/tmdb');
function response() {
  return {code: 200, setHeader(){}, status(code){this.code = code; return this;}, json(body){this.body = body; return this;}};
}
test('season API supplies episode-specific stills and explicit null without using series cover', async t => {
  const old = process.env.TMDB_KEY;
  process.env.TMDB_KEY = 'test-key';
  t.after(() => {if(old === undefined)delete process.env.TMDB_KEY; else process.env.TMDB_KEY = old;});
  t.mock.method(globalThis, 'fetch', async url => {
    assert.match(url, /\/tv\/123\/season\/2\?/);
    return {ok: true, json: async () => ({season_number: 2, poster_path: '/cover.jpg', episodes: [
      {episode_number: 1, still_path: '/one.jpg'}, {episode_number: 2, still_path: null}]})};
  });
  const res = response();
  await handler({query: {action: 'season', id: '123', season: '2'}}, res);
  assert.equal(res.code, 200);
  assert.deepEqual(res.body, {seasonNumber: 2, episodes: [
    {number: 1, poster: 'https://image.tmdb.org/t/p/w300/one.jpg'}, {number: 2, poster: null}]});
});
test('season API validates integer path parameters, supports specials and reports upstream failures', async t => {
  const old = process.env.TMDB_KEY; process.env.TMDB_KEY = 'test-key';
  t.after(() => {if(old === undefined)delete process.env.TMDB_KEY; else process.env.TMDB_KEY = old;});
  let calls = 0;
  t.mock.method(globalThis, 'fetch', async () => {calls++; return {ok: false, status: 404};});
  for (const [id, season] of [['../1', '1'], ['1', '-1'], ['1', 'x'], ['0', '1'], ['1', '1.5']]) {
    const res = response(); await handler({query: {action: 'season', id, season}}, res);
    assert.equal(res.code, 400);
  }
  assert.equal(calls, 0);
  const res = response(); await handler({query: {action: 'season', id: '1', season: '0'}}, res);
  assert.equal(res.code, 502);
  assert.equal(calls, 1);
});

test('season API can include episode title, synopsis, and runtime with English fallback', async t => {
  const old=process.env.TMDB_KEY; process.env.TMDB_KEY='test-key';
  t.after(()=>{if(old===undefined)delete process.env.TMDB_KEY;else process.env.TMDB_KEY=old;});
  const languages=[];
  t.mock.method(globalThis,'fetch',async url=>{
    const language=new URL(url).searchParams.get('language'); languages.push(language);
    return {ok:true,json:async()=>({season_number:1,episodes:[language==='en-US'
      ?{episode_number:4,name:'Episode four',overview:'Episode synopsis',runtime:42,still_path:'/still.jpg'}
      :{episode_number:4,name:'',overview:'',runtime:null,still_path:'/still.jpg'}]})};
  });
  const res=response();
  await handler({query:{action:'season',id:'123',season:'1',include_details:'true'}},res);
  assert.equal(res.code,200);
  assert.deepEqual(languages,['es-ES','es-MX','en-US']);
  assert.deepEqual(res.body.episodes,[{number:4,poster:'https://image.tmdb.org/t/p/w300/still.jpg',
    title:'Episode four',plot:'Episode synopsis',duration:'42 min'}]);
});

test('detail API uses Latin Spanish and then English synopsis when Spanish is missing', async t => {
  const old=process.env.TMDB_KEY; process.env.TMDB_KEY='test-key';
  t.after(()=>{if(old===undefined)delete process.env.TMDB_KEY;else process.env.TMDB_KEY=old;});
  const languages=[];
  t.mock.method(globalThis,'fetch',async url=>{
    const language=new URL(url).searchParams.get('language'); languages.push(language);
    return {ok:true,json:async()=>({id:6,title:'Example',overview:language==='en-US'?'English synopsis':'',
      genres:[],credits:{cast:[],crew:[]}})};
  });
  const res=response();
  await handler({query:{action:'detail',type:'movie',id:'6'}},res);
  assert.equal(res.code,200);
  assert.deepEqual(languages,['es-ES','es-MX','en-US']);
  assert.equal(res.body.plot,'English synopsis');
});

test('summary API returns compact catalog metadata without fetching credits', async t => {
  const old=process.env.TMDB_KEY; process.env.TMDB_KEY='test-key';
  t.after(()=>{if(old===undefined)delete process.env.TMDB_KEY;else process.env.TMDB_KEY=old;});
  t.mock.method(globalThis,'fetch',async url=>{
    const parsed=new URL(url);
    assert.equal(parsed.pathname,'/3/movie/603');
    assert.equal(parsed.searchParams.has('append_to_response'),false);
    return {ok:true,json:async()=>({id:603,title:'The Matrix',release_date:'1999-03-30',
      overview:'Synopsis',runtime:136,poster_path:'/poster.jpg',backdrop_path:'/backdrop.jpg',
      genres:[{id:28,name:'Action'}],production_countries:[{iso_3166_1:'US'}],original_language:'en'})};
  });
  const res=response();
  await handler({query:{action:'summary',type:'movie',id:'603'}},res);
  assert.equal(res.code,200);
  assert.equal(res.body.tmdbId,603);
  assert.equal(res.body.tmdbType,'movie');
  assert.deepEqual(res.body.genres,['Action']);
  assert.equal(res.body.duration,'136 min');
  assert.equal(res.body.plot,'Synopsis');
  assert.equal(res.body.cast,undefined);
});

test('summary API rejects invalid ids before calling TMDB', async t => {
  const old=process.env.TMDB_KEY; process.env.TMDB_KEY='test-key';
  t.after(()=>{if(old===undefined)delete process.env.TMDB_KEY;else process.env.TMDB_KEY=old;});
  let calls=0;t.mock.method(globalThis,'fetch',async()=>{calls++;throw new Error('should not request');});
  for(const id of ['../1','0','1.5','9007199254740992']){
    const res=response();await handler({query:{action:'summary',type:'movie',id}},res);
    assert.equal(res.code,400);
  }
  assert.equal(calls,0);
});

test('detail API recognizes story credits and uses TV creators when writer credits are absent', async t => {
  const old=process.env.TMDB_KEY; process.env.TMDB_KEY='test-key';
  t.after(()=>{if(old===undefined)delete process.env.TMDB_KEY;else process.env.TMDB_KEY=old;});
  t.mock.method(globalThis,'fetch',async url=>{
    const isTv=new URL(url).pathname.includes('/tv/');
    return {ok:true,json:async()=>({id:isTv?18165:13413,title:'Example',overview:'Synopsis',
      credits:{cast:[],crew:isTv?[{job:'Director',name:'Director'}]:[{job:'Story',name:'Story Author'}]},
      ...(isTv?{created_by:[{name:'Creator One'},{name:'Creator Two'}]}:{})})};
  });
  const movie=response();await handler({query:{action:'detail',type:'movie',id:'13413'}},movie);
  assert.equal(movie.body.writer,'Story Author');
  const series=response();await handler({query:{action:'detail',type:'tv',id:'18165'}},series);
  assert.equal(series.body.writer,'Creator One, Creator Two');
});
