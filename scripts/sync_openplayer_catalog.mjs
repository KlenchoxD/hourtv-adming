import {writeFile,rename,mkdir,readFile} from 'node:fs/promises';
import {mergeCatalog} from './provider_catalog.mjs';
import {resolve,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const kinds=[['movies','movie','pelicula'],['tv','series','serie'],['animes','series','anime'],['novels','series','novela'],['channels','live','live']];
async function page(path,number){
  for(let attempt=0;attempt<4;attempt++){
    const response=await fetch(`https://openplayer.sbs/api/${path}?page=${number}&limit=20`,{signal:AbortSignal.timeout(20000)});
    if(response.status===429||response.status>=500){
      if(attempt===3)throw new Error(`Provider unavailable: ${response.status}`);
      const delay=Math.min(30000,Math.max(1000,Number(response.headers.get('retry-after'))*1000||1000*(attempt+1)));
      await new Promise(r=>setTimeout(r,delay));continue;
    }
    if(!response.ok)throw new Error(`Provider HTTP ${response.status}`);
    const data=await response.json();
    if(!Number.isInteger(data.total)||!Number.isInteger(data.pages)||!Array.isArray(data.items||data.channels))throw new Error('Invalid provider pagination');
    return data;
  }
}
export function normalize(item,path,type,category){
  const kind={movies:'movie',tv:'tv',animes:'anime',novels:'novel',channels:'channel'}[path];
  const embed=item.embed?new URL(item.embed):null;
  if(embed&&(embed.protocol!=='https:'||embed.hostname!=='openplayer.sbs'||embed.username||embed.password))throw new Error('Invalid embed URL');
  const id=String(item.id||embed?.pathname.split('/').at(-1)||'');
  if(!id||!item.name)throw new Error('Missing provider identity');
  const url=type==='series'?`openplayer://series/${kind}/${id}`:embed?.href;
  if(!url)throw new Error('Missing embed');
  return {id:`openplayer:${kind}:${id}`,mediaType:type,category,title:item.name,year:item.year?String(item.year):'',poster:item.img||'',
    tmdbId:kind==='channel'?null:Number(id)||null,url,servers:[{name:'OpenPlayer',url}],genres:category==='anime'?['Anime']:category==='novela'?['Novela']:type==='live'&&item.category?[String(item.category)]:[]};
}
export async function sync(){
  const items=[];
  for(const [path,type,category]of kinds){
    const first=await page(path,1),posts=[...(first.items||first.channels)];
    for(let start=2;start<=first.pages;start+=3){
      const batch=await Promise.all(Array.from({length:Math.min(3,first.pages-start+1)},(_,i)=>page(path,start+i)));
      for(const data of batch){if(data.total!==first.total)throw new Error('Provider catalog changed during sync');posts.push(...(data.items||data.channels));}
      if(start%30===2)console.log(`${path}: ${Math.min(posts.length,first.total)}/${first.total}`);
    }
    const unique=new Map(posts.map(p=>{const item=normalize(p,path,type,category);return[item.id,item]}));
    if(posts.length!==first.total)throw new Error(`Incomplete ${path}: ${posts.length}/${first.total}`);
    if(unique.size!==posts.length)console.log(`${path}: deduplicated ${posts.length-unique.size} repeated provider IDs`);
    items.push(...unique.values());console.log(`${path}: complete (${unique.size})`);
  }
  const file=resolve(root,'assets/data/openplayer_catalog.json');await mkdir(dirname(file),{recursive:true});
  await writeFile(file+'.tmp',JSON.stringify({version:1,generatedAt:new Date().toISOString(),items})+'\n');await rename(file+'.tmp',file);
  const primary=JSON.parse(await readFile(resolve(root,'assets/data/xuper_catalog.json'),'utf8'));
  const combined=mergeCatalog(primary.items,items);
  await writeFile(resolve(root,'assets/data/provider_catalog.json'),JSON.stringify({version:1,generatedAt:new Date().toISOString(),items:combined.items})+'\n');
  console.log(`Matched backups: ${combined.matched}; unified entries: ${combined.items.length}`);
  console.log(`OpenPlayer: ${items.length} entries saved`);
}
if(process.argv[1]&&resolve(process.argv[1])===fileURLToPath(import.meta.url))await sync();
