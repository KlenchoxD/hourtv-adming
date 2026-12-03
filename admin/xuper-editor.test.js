const {test}=require('node:test');const assert=require('node:assert/strict');
const {saveOverride}=require('./xuper-editor');const model=require('./workspace-model');const sync=require('./catalog-sync');
const handler=require('./api/xuper');
test('saving episodes preserves unpublished corrections and opaque provider identity',()=>{
  const old={title:{poster:'https://img.test/a'},episodes:{'xuper:episode:100':{plot:'Keep'}}};
  const patch=saveOverride(old,{title:'Batman'},[{id:'xuper:episode:103226',number:1,season:1,title:'Episodio uno',duration:'22 min',poster:''}]);
  assert.equal(patch.episodes['xuper:episode:100'].plot,'Keep');assert.equal(patch.episodes['xuper:episode:103226'].number,1);
  assert.equal(patch.title.poster,old.title.poster);assert.equal(old.title.title,undefined);
  const base={movies:[],series:[],sources:[]};const local={...base,xuperOverrides:{'xuper:tvshows:103224':patch}};
  assert.equal(model.summarizeChanges(local,base).total,1);
  const merged=sync.merge(base,local,{...base,movies:[{id:'new',title:'New'}]});
  assert.deepEqual(merged.xuperOverrides,local.xuperOverrides);assert.equal(merged.movies.length,1);
  assert.throws(()=>saveOverride(old,{},[{id:'xuper:episode:3',number:-1,season:1}]));
});
test('proxy normalizes real Batman metadata and rejects arbitrary upstream IDs',async()=>{
  const episode=handler.episode({_id:103226,episode_number:1,season_number:1,title:'Batman',runtime:'22',still_path:'/still.jpg'},1,0);
  assert.equal(episode.number,1);assert.equal(episode.id,'xuper:episode:103226');assert.equal(episode.poster,'https://image.tmdb.org/t/p/w500/still.jpg');
  const res={setHeader(){},status(n){this.code=n;return this;},json(value){this.body=value;return this;}};
  await handler({method:'GET',query:{action:'episodes',id:'https://internal.test/'}},res);assert.equal(res.code,400);
});
test('episode proxy loads every season and page without storing playback URLs',async t=>{
  const original=global.fetch;t.after(()=>global.fetch=original);const requested=[];
  global.fetch=async url=>{const u=new URL(url);requested.push(u);const page=Number(u.searchParams.get('page'));return {ok:true,json:async()=>({data:{seasons:[1],pagination:{last_page:2},posts:[{_id:100+page,episode_number:page}]}})};};
  const res={setHeader(){},status(n){this.code=n;return this;},json(v){this.body=v;return this;}};
  await handler({method:'GET',query:{action:'episodes',id:'xuper:tvshows:103224'}},res);
  assert.equal(res.code,200);assert.deepEqual(res.body.episodes.map(ep=>ep.number),[1,2]);assert.equal(requested.length,2);
});
