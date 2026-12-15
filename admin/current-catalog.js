(function(root,factory){
  const api=factory(typeof module==='object'?require('./anime-metadata'):root.HourTVAnimeMetadata);
  if(typeof module==='object')module.exports=api;
  else root.HourTVCurrentCatalog=api;
})(globalThis,function(animeMetadata){
  'use strict';

  const raw='https://raw.githubusercontent.com';
  const repo='KlenchoxD/hourtv-adming/master';
  const iptv='https://iptv-org.github.io/iptv';
  const defaultLists=[
    ...['sports','news','kids','animation','movies','series'].map(name=>[iptv+'/categories/'+name+'.m3u','iptv-org']),
    ...'co mx ar cl pe ve es ec uy py bo cr pa do gt pr us'.split(' ').map(code=>[iptv+'/countries/'+code+'.m3u','iptv-org']),
    [iptv+'/languages/spa.m3u','iptv-org'],
    [raw+'/Free-TV/IPTV/master/playlist.m3u8','Free-TV'],
  ];

  async function read(url,fetchImpl,format='json'){
    const response=await fetchImpl(url,{cache:'no-cache',signal:AbortSignal.timeout(12000)});
    if(!response.ok)throw new Error('La fuente respondió con HTTP '+response.status);
    return await response[format]();
  }

  async function loadPublished(config,fetchImpl=fetch){
    const path=(config.path||'catalog.json').split('/').filter(Boolean).map(encodeURIComponent).join('/');
    const target=[config.owner||'KlenchoxD',config.repo||'hourtv-adming',config.branch||'master'].map(encodeURIComponent).join('/');
    const body=await read(raw+'/'+target+'/'+path,fetchImpl);
    if(!body||!Array.isArray(body.movies)||!Array.isArray(body.series))throw new Error('El catálogo publicado tiene un formato inválido');
    return body;
  }

  async function loadProviders(fetchImpl=fetch){
    const body=await read(raw+'/'+repo+'/assets/data/provider_catalog.json',fetchImpl);
    if(!Array.isArray(body?.items)||!body.items.length||new Set(body.items.map(item=>item.id)).size!==body.items.length){
      throw new Error('El catálogo de proveedores tiene un formato inválido');
    }
    return body.items;
  }

  async function loadAnime(fetchImpl=fetch){
    const pages=await Promise.all([1,2].map(page=>read('/api/v1/anime/catalog?page='+page+'&provider=animeav1',fetchImpl)));
    return animeItems(pages);
  }

  async function searchAnime(query,fetchImpl=fetch){
    return animeItems([await read('/api/v1/anime/search?'+new URLSearchParams({q:query}),fetchImpl)]);
  }

  function animeItems(pages){
    const items=new Map();
    for(const page of pages){
      if(!page.success||!Array.isArray(page.data?.results))throw new Error('El catálogo Anime1v tiene un formato inválido');
      for(const item of page.data.results){
        const id=animeMetadata.key(item.url);
        if(!id||!item.title)continue;
        items.set(id,{
          id,mediaType:'series',category:'anime',title:item.title,year:item.year,animeInfoUrl:item.url,
          poster:item.image,backdrop:item.backdrop,rating:item.score,synopsis:item.description??item.plot,genres:['Anime']
        });
      }
    }
    return [...items.values()];
  }

  function parseLive(body,provider){
    if(!body.trimStart().startsWith('#EXTM3U'))throw new Error('La lista de TV tiene un formato inválido');
    const rows=[];
    let metadata;
    for(const line of body.split(/\r?\n/)){
      const value=line.trim();
      if(value.startsWith('#EXTINF:')){
        const separator=/^(?:[^",]|"[^"]*")*,/.exec(value)?.[0].length;
        if(!separator){metadata=null;continue;}
        const fields=Object.fromEntries(Array.from(value.slice(0,separator).matchAll(/([\w-]+)="([^"]*)"/g),match=>match.slice(1)));
        metadata={title:value.slice(separator).trim()||fields['tvg-name'],poster:fields['tvg-logo']};
      }else if(value&&!value.startsWith('#')&&metadata){
        if(metadata.title&&/^https?:\/\//i.test(value)){
          rows.push({stream:value,item:{...metadata,mediaType:'live',type:provider,readOnlyProvider:provider}});
        }
        metadata=null;
      }
    }
    return rows;
  }

  async function loadLive(fetchImpl=fetch,lists=defaultLists){
    const results=await Promise.allSettled(lists.map(async ([url,provider])=>parseLive(await read(url,fetchImpl,'text'),provider)));
    const seen=new Set();
    const items=[];
    let failed=0;
    for(const result of results){
      if(result.status==='rejected'){failed++;continue;}
      for(const {stream,item} of result.value){
        if(seen.has(stream))continue;
        seen.add(stream);
        items.push({...item,id:'default-live:'+items.length});
      }
    }
    return {items,failed};
  }

  return {loadPublished,loadProviders,loadAnime,searchAnime,loadLive,parseLive};
});
