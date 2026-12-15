'use strict';

const catalogUrl='https://raw.githubusercontent.com/KlenchoxD/hourtv-adming/master/catalog.json';
const refreshPeriod=60000;

function createAnimeOverridesLoader(fetchImpl=fetch,now=Date.now){
  let value={};
  let nextRefresh=0;
  let pending;
  return function load(){
    if(pending)return pending;
    if(now()<nextRefresh)return Promise.resolve(value);
    pending=(async()=>{
      try{
        const url=catalogUrl+'?anime='+Math.floor(now()/refreshPeriod);
        const response=await fetchImpl(url,{signal:AbortSignal.timeout(2000)});
        if(!response.ok)throw new Error('Catálogo no disponible');
        const catalog=await response.json();
        if(!Array.isArray(catalog?.movies)||!Array.isArray(catalog?.series))throw new Error('Catálogo inválido');
        const overrides=catalog.animeOverrides;
        value=overrides&&typeof overrides==='object'&&!Array.isArray(overrides)?overrides:{};
        nextRefresh=now()+refreshPeriod;
      }catch{
        nextRefresh=now()+10000;
      }
      return value;
    })().finally(()=>{pending=null});
    return pending;
  };
}

module.exports={createAnimeOverridesLoader};
