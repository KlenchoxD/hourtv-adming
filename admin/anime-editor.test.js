const test=require('node:test');
const assert=require('node:assert/strict');
const {createAnimeOverridesLoader}=require('./lib/anime-overrides');
const AnimeMetadata=require('./anime-metadata');
const {openWorkspace}=require('./workspace-test-helpers');

const url='https://animeav1.com/media/anime-de-prueba';
const image='https://img.example/portada.png';
const episodes=[
  {url:url+'/1',number:1,title:'Original'},
  {url:url+'/2',number:2,title:'Segundo'}
];
const info={success:true,data:{title:'Anime de prueba',url,description:'Sinopsis anterior',episodes}};
const id=AnimeMetadata.key(url);
const corrections={title:{poster:image,plot:'Sinopsis corregida'},episodes:{[AnimeMetadata.key(episodes[0].url)]:{number:3,title:'Episodio corregido'}}};

test('applies only the Anime1v editorial fields and preserves episode URLs',()=>{
  const expected={...episodes[0],number:3,title:'Episodio corregido'};
  const results=AnimeMetadata.apply({success:true,data:{results:[{url,title:'Anime de prueba'}]}},{[id]:corrections});
  assert.equal(results.data.results[0].image,image);
  assert.equal(results.data.results[0].description,'Sinopsis corregida');
  const output=AnimeMetadata.apply(info,{[id]:corrections},url);
  assert.equal(output.data.image,image);
  assert.equal(output.data.description,'Sinopsis corregida');
  assert.deepEqual(output.data.episodes,[expected,episodes[1]]);
  assert.equal(info.data.episodes[0].title,'Original');
  const duplicate={episodes:{[AnimeMetadata.key(episodes[0].url)]:{number:2,title:'Título nuevo'}}};
  const reverted=AnimeMetadata.apply(info,{[id]:duplicate},url);
  assert.equal(reverted.data.episodes[0].number,1);
  assert.equal(reverted.data.episodes[0].title,'Título nuevo');
});

test('reuses catalog reads, refreshes the published overrides and retains them during an outage',async()=>{
  let time=0, calls=0;
  const loader=createAnimeOverridesLoader(async ()=>{
    calls++;
    if(calls===2)return Response.json({}, {status:503});
    return Response.json({movies:[],series:[],animeOverrides:{[id]:corrections}});
  },()=>time);
  const [a,b]=await Promise.all([loader(),loader()]);
  assert.equal(calls,1);
  assert.equal(a,b);
  assert.deepEqual(a,{[id]:corrections});
  time=61000;
  assert.equal(await loader(),a);
  assert.equal(calls,2);
});

test('finds an Anime1v title beyond the initial page, edits metadata and publishes stable episode corrections',async t=>{
  const config={owner:'test-owner',repo:'test-repo',branch:'master',path:'catalog.json',token:'test'};
  const page=await openWorkspace(t,{storage:{hourtv_admin_cfg:config}});
  if(!page)return;
  page.setDefaultTimeout(15000);
  await page.route('**/api/v1/anime/search?**',route=>route.fulfill({json:{success:true,data:{results:[{url,title:'Anime de prueba'}]}}}));
  await page.route('**/api/v1/anime/info?**',route=>route.fulfill({json:info}));
  let published;
  await page.route('https://api.github.com/**',route=>{
    if(route.request().method()==='PUT'){
      published=JSON.parse(Buffer.from(route.request().postDataJSON().content,'base64').toString('utf8'));
      return route.fulfill({json:{content:{sha:'published'}}});
    }
    const content=Buffer.from(JSON.stringify({version:2,movies:[],series:[],sources:[]})).toString('base64');
    return route.fulfill({json:{sha:'previous',content}});
  });
  await page.locator('[data-catalog-type=anime]').click();
  await page.locator('#search').fill('Anime de prueba');
  await page.getByRole('button',{name:'Editar Anime de prueba',exact:true}).click();
  const poster=page.locator('#xuper-title [data-field=poster]');
  await poster.fill(image);
  await page.locator('#xuper-title [data-field=plot]').fill('Sinopsis corregida');
  await page.locator('[data-episode="0"] summary').click();
  await page.locator('[data-episode="0"] [data-field=title]').fill('Episodio corregido');
  await page.locator('[data-episode="0"] [data-field=number]').fill('3');
  await page.getByRole('button',{name:'Guardar correcciones',exact:true}).click();
  await page.waitForFunction(()=>document.querySelector('#workspace-change-count').textContent.includes('1 cambios')||!document.querySelector('#overlay').classList.contains('open'));
  assert.deepEqual(await page.evaluate(key=>catalog.animeOverrides[key],id),corrections);
  await page.getByRole('button',{name:'Publicar cambios',exact:true}).click();
  await page.waitForFunction(()=>document.querySelector('#workspace-change-count').textContent==='Sin cambios locales');
  assert.deepEqual(published.animeOverrides[id],corrections);
  assert.equal(AnimeMetadata.apply(info,published.animeOverrides,url).data.episodes[0].url,episodes[0].url);
});
