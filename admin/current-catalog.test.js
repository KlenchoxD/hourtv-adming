const test=require('node:test');
const assert=require('node:assert/strict');
const {loadPublished,loadProviders,loadAnime,loadLive}=require('./current-catalog');

test('loads the same GitHub catalog used in the app and supports configured repositories',async()=>{
  const remote={movies:[{id:'m'}],series:[{id:'s'}]};
  const read=async url=>{
    assert.equal(url,'https://raw.githubusercontent.com/KlenchoxD/hourtv-adming/master/catalog.json');
    return Response.json(remote);
  };
  assert.deepEqual(await loadPublished({},read),remote);
  await assert.rejects(loadPublished({},async()=>Response.json({message:'missing catalog'})),/formato inválido/);
  await assert.rejects(loadProviders(async()=>Response.json({items:[{id:'same'},{id:'same'}]})),/formato inválido/);
});

test('mirrors the two initial Anime1v pages, deduplicating records without exposing playback',async()=>{
  const requested=[];
  const items=await loadAnime(async url=>{
    requested.push(url);
    return Response.json({success:true,data:{results:[{url:'https://anime.example/show',title:'Anime',year:2025,embed:'https://example.org/hidden'}]}});
  });
  assert.equal(requested.length,2);
  assert.equal(items.length,1);
  assert.equal(items[0].animeInfoUrl,'https://anime.example/show');
  assert.equal(items[0].embed,undefined);
});

test('mirrors public TV metadata, handles quoted commas, and reports partial outages',async()=>{
  const playlist='#EXTM3U\n#EXTINF:-1 tvg-logo="https://example.org/a.png" group-title="Uno, dos",Canal Uno\nhttps://example.org/stream\n';
  const result=await loadLive(async url=>url==='failed'?new Response('',{status:502}):new Response(playlist),
    [['first','iptv-org'],['second','Free-TV'],['failed','Free-TV']]);
  assert.equal(result.failed,1);
  assert.equal(result.items.length,1);
  assert.equal(result.items[0].title,'Canal Uno');
  assert.equal(result.items[0].readOnlyProvider,'iptv-org');
  assert.equal(result.items[0].stream,undefined);
});
