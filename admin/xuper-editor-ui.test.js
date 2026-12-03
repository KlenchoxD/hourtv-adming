const {test}=require('node:test');const assert=require('node:assert/strict');
const {openWorkspace}=require('./workspace-test-helpers');
test('admin browses Xuper and persists title and episode corrections without importing the full snapshot',async t=>{
  const page=await openWorkspace(t,{xuperItems:[{id:'xuper:tvshows:103224',mediaType:'series',title:'Batman, el Valiente',year:'2008',genres:[],poster:'https://img.test/show.jpg'}]});if(!page)return;
  const errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.route('**/api/xuper?**',route=>{
    const u=new URL(route.request().url());
    const data=u.searchParams.get('action')==='episodes'?{episodes:[{id:'xuper:episode:103226',number:1,season:1,title:'Original',poster:'https://img.test/one.jpg',plot:'Original plot',duration:'22 min'}]}:
      {total:1,page:1,items:[{id:'xuper:tvshows:103224',mediaType:'series',title:'Batman, el Valiente',year:'2008',genres:[],poster:'https://img.test/show.jpg'}]};
    return route.fulfill({json:data});
  });
  await page.click('[data-catalog-type=series]');
  await page.locator('#list [data-edit]').first().click();
  await page.locator('#xuper-title [data-field="title"]').fill('Batman corregido');
  await page.click('[data-xuper="episodes"]');
  await page.locator('[data-episode="0"] summary').click();
  await page.locator('[data-episode="0"] [data-field="number"]').fill('2');
  await page.locator('[data-episode="0"] [data-field="plot"]').fill('Sinopsis corregida');
  await page.locator('[data-episode="0"] [data-field="duration"]').fill('23 min');
  await page.locator('[data-episode="0"] [data-field="poster"]').fill('');
  await page.click('[data-xuper="save"]');
  const saved=await page.evaluate(()=>normalize((()=>{const value=JSON.parse(localStorage.getItem('hourtv_admin_catalog'));return value.catalog||value})()));
  const patch=saved.xuperOverrides['xuper:tvshows:103224'];
  assert.equal(patch.title.title,'Batman corregido');assert.equal(patch.episodes['xuper:episode:103226'].number,2);
  assert.equal(patch.episodes['xuper:episode:103226'].plot,'Sinopsis corregida');assert.equal(patch.episodes['xuper:episode:103226'].duration,'23 min');assert.equal(patch.episodes['xuper:episode:103226'].poster,'');
  assert.equal(saved.movies.length,0);assert.equal(saved.series.length,0);
  await page.locator('#list [data-edit]').first().click();
  assert.equal(await page.locator('#xuper-title [data-field="title"]').inputValue(),'Batman corregido');
  await page.click('[data-xuper="episodes"]');await page.locator('[data-episode="0"] summary').click();
  assert.equal(await page.locator('[data-episode="0"] [data-field="number"]').inputValue(),'2');
  assert.deepEqual(errors,[]);
});

test('full source catalog loads into the main table with normal search, filters, inspector and pagination',async t=>{
  const items=Array.from({length:1201},(_,i)=>({id:'xuper:movies:'+i,title:'Source '+i,mediaType:i%2?'series':'movie',year:'2008',genres:['Acción'],rating:'7'}));
  items[600].title='Batman, el Valiente';
  const page=await openWorkspace(t,{xuperItems:items});if(!page)return;
  await page.waitForFunction(()=>document.querySelector('#workspace-summary').textContent.includes('601 películas'));
  assert.equal(await page.locator('[data-action="xuper"]').count(),0);
  assert.equal(await page.locator('#list tbody tr').count(),25);
  assert.match(await page.locator('#workspace-result-count').innerText(),/601/);
  assert.match(await page.locator('[data-catalog-type=series]').innerText(),/600/);
  await page.fill('#search','Batman');
  await page.locator('#list [data-select]').filter({hasText:'Batman'}).click();
  assert.match(await page.locator('#workspace-inspector').innerText(),/Batman, el Valiente/);
  await page.click('#workspace-inspector [data-action="edit"]');
  assert.equal(await page.locator('#xuper-title [data-field="title"]').inputValue(),'Batman, el Valiente');
  await page.click('[data-xuper="close"]');
  await page.fill('#search','');await page.press('#search','Enter');
  await page.click('[data-catalog-type=series]');
  await page.waitForFunction(()=>document.querySelector('#workspace-result-count').textContent.includes('600'));
  assert.equal(await page.evaluate(()=>(()=>{const value=JSON.parse(localStorage.getItem('hourtv_admin_catalog'));return (value.catalog||value).movies.length})()),0);
});

test('source failure is visible and retry restores the main table without replacing local data',async t=>{
  const page=await openWorkspace(t,{xuperIndexFailure:true,catalog:{movies:[{id:'local',title:'My movie',year:2020}],series:[],sources:[]}});if(!page)return;
  await page.getByRole('button',{name:'Reintentar',exact:true}).waitFor();
  assert.match(await page.locator('#list').innerText(),/My movie/);
  await page.route(url=>url.pathname==='/api/xuper'&&url.searchParams.get('action')==='index',route=>route.fulfill({json:{items:[{id:'xuper:movies:5',mediaType:'movie',title:'Recovered'}],total:1,page:1}}));
  await page.getByRole('button',{name:'Reintentar',exact:true}).click();
  await page.locator('#list [data-select]').filter({hasText:'Recovered'}).waitFor();
  assert.match(await page.locator('#list').innerText(),/My movie/);
});
