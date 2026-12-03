import {test} from 'node:test';import assert from 'node:assert/strict';
import {mergeCatalog} from '../scripts/provider_catalog.mjs';
test('backup matching preserves provider IDs and primary source, refuses remakes and ambiguities',()=>{
 const primary=[{id:'xuper:movies:1',title:'El héroe (2012)',mediaType:'movie',year:'2012',genres:[]}];
 const source={id:'openplayer:movie:2',title:'El heroe',mediaType:'movie',year:'2012',tmdbId:2,servers:[{name:'OpenPlayer',url:'https://openplayer.sbs/e/movie/2'}]};
 const result=mergeCatalog(primary,[source]);assert.equal(result.matched,1);assert.equal(result.items.length,1);assert.equal(result.items[0].id,primary[0].id);assert.equal(result.items[0].servers[0].name,'OpenPlayer');assert.equal(result.items[0].tmdbId,2);
 assert.equal(mergeCatalog(primary,[{...source,year:'2020'}]).items.length,2);
 assert.equal(mergeCatalog([...primary,{...primary[0],id:'another'}],[source]).matched,0);
});
test('new movies, series, anime, novels and channels remain catalog entries',()=>{
 const items=['movie','series','series','series','live'].map((mediaType,i)=>({id:String(i),title:'Title '+i,mediaType,year:'2020',servers:[]}));
 assert.equal(mergeCatalog([],items).items.length,5);
});
