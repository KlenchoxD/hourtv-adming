export function normalizedTitle(value){return String(value||'').normalize('NFD').replace(/\p{M}/gu,'').toLowerCase().replace(/\s*\(\d{4}\)\s*$/,'').replace(/[^a-z0-9]+/g,' ').trim();}
function keys(item){
  if(item.mediaType==='live')return [normalizedTitle(item.title)].filter(Boolean).map(n=>'live|'+n);
  if(!/^\d{4}$/.test(String(item.year||'')))return [];
  return [...new Set([item.title,item.originalTitle].filter(Boolean).map(normalizedTitle))].map(n=>`${item.mediaType}|${item.year}|${n}`);
}
export function mergeCatalog(primary,additional){
  const result=primary.map(item=>({...item,servers:[...(item.servers||[])]}));
  const index=new Map();
  result.forEach((item,i)=>{for(const key of keys(item)){const matches=index.get(key)||new Set();matches.add(i);index.set(key,matches);}});
  let matched=0;
  for(const item of additional){
    const candidates=new Set(keys(item).flatMap(key=>[...(index.get(key)||[])]));
    if(candidates.size===1){
      const target=result[[...candidates][0]];const urls=new Set([target.url,...target.servers.map(s=>s.url)]);
      target.tmdbId??=item.tmdbId;
      if(item.category==='anime'){
        target.genres=[...new Set([...(target.genres||[]),'Anime'])];target.category='anime';
      }
      for(const server of item.servers||[])if(!urls.has(server.url)){target.servers.push(server);urls.add(server.url);}
      matched++;
    }else{
      const i=result.push({...item,servers:[...(item.servers||[])]})-1;
      for(const key of keys(item)){const matches=index.get(key)||new Set();matches.add(i);index.set(key,matches);}
    }
  }
  return {items:result,matched};
}
