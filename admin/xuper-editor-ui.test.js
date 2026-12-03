const {test}=require('node:test');const assert=require('node:assert/strict');
const {openWorkspace}=require('./workspace-test-helpers');
test('admin browses Xuper and persists title and episode corrections without importing the full snapshot',async t=>{
  const page=await openWorkspace(t);if(!page)return;
  const errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.route('**/api/xuper?**',route=>{
    const u=new URL(route.request().url());
    const data=u.searchParams.get('action')==='episodes'?{episodes:[{id:'xuper:episode:103226',number:1,season:1,title:'Original',poster:'https://img.test/one.jpg',plot:'Original plot',duration:'22 min'}]}:
      {total:1,page:1,items:[{id:'xuper:tvshows:103224',mediaType:'series',title:'Batman, el Valiente',year:'2008',genres:[],poster:'https://img.test/show.jpg'}]};
    return route.fulfill({json:data});
  });
  await page.click('[data-action="xuper"]');
  await page.click('[data-xuper-item="0"]');
  await page.locator('#xuper-title [data-field="title"]').fill('Batman corregido');
  await page.click('[data-xuper="episodes"]');
  await page.locator('[data-episode="0"] summary').click();
  await page.locator('[data-episode="0"] [data-field="number"]').fill('2');
  await page.locator('[data-episode="0"] [data-field="plot"]').fill('Sinopsis corregida');
  await page.locator('[data-episode="0"] [data-field="duration"]').fill('23 min');
  await page.locator('[data-episode="0"] [data-field="poster"]').fill('');
  await page.click('[data-xuper="save"]');
  const saved=await page.evaluate(()=>normalize(JSON.parse(localStorage.getItem('hourtv_admin_catalog'))));
  const patch=saved.xuperOverrides['xuper:tvshows:103224'];
  assert.equal(patch.title.title,'Batman corregido');assert.equal(patch.episodes['xuper:episode:103226'].number,2);
  assert.equal(patch.episodes['xuper:episode:103226'].plot,'Sinopsis corregida');assert.equal(patch.episodes['xuper:episode:103226'].duration,'23 min');assert.equal(patch.episodes['xuper:episode:103226'].poster,'');
  assert.equal(saved.movies.length,0);assert.equal(saved.series.length,0);
  await page.click('[data-action="xuper"]');await page.click('[data-xuper-item="0"]');
  assert.equal(await page.locator('#xuper-title [data-field="title"]').inputValue(),'Batman corregido');
  await page.click('[data-xuper="episodes"]');await page.locator('[data-episode="0"] summary').click();
  assert.equal(await page.locator('[data-episode="0"] [data-field="number"]').inputValue(),'2');
  assert.deepEqual(errors,[]);
});
