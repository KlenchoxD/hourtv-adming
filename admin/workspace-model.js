(function(root,factory){
  const api=factory();
  if(typeof module==='object'&&module.exports)module.exports=api;
  else root.HourTVWorkspaceModel=api;
})(typeof globalThis!=='undefined'?globalThis:this,function(){
  const collections=['movies','series','sources'];
  const objectKeys=new WeakMap();let nextKey=1;
  function stable(value){
    if(Array.isArray(value))return '['+value.map(stable).join(',')+']';
    if(value&&typeof value==='object')return '{'+Object.keys(value).filter(k=>value[k]!==undefined).sort().map(k=>JSON.stringify(k)+':'+stable(value[k])).join(',')+'}';
    return JSON.stringify(value);
  }
  function entries(catalog){
    const result=[];
    for(const collection of collections){
      const items=Array.isArray(catalog&&catalog[collection])?catalog[collection]:[];
      const counts=new Map();const seen=new Map();
      for(const item of items)if(item&&typeof item==='object'&&item.id!=null)counts.set(String(item.id),(counts.get(String(item.id))||0)+1);
      items.forEach((item,index)=>{
        if(!item||typeof item!=='object'||Array.isArray(item))return;
        const id=item.id==null?null:String(item.id);
        const occurrence=seen.get(id)||0;seen.set(id,occurrence+1);
        const comparison=collection+':'+(id===null?'index:'+index:'id:'+JSON.stringify(id)+':'+occurrence);
        let key=collection+':id:'+JSON.stringify(id);
        if(id===null||counts.get(id)>1){
          if(!objectKeys.has(item))objectKeys.set(item,nextKey++);
          key=collection+':object:'+objectKeys.get(item)+':'+occurrence;
        }
        result.push({key,comparison,collection,index,item});
      });
    }
    return result;
  }
  function missing(item){
    const fields=[];
    if(!item.year)fields.push('año');
    if(!item.genre)fields.push('género');
    if(item.rating==null||item.rating==='')fields.push('rating');
    return fields;
  }
  function isAnime(item){
    const categories=Array.isArray(item&&item.categories)?item.categories:[];
    const genres=String(item&&item.genre||'').split(/[,;|/]/);
    return [...categories,...genres].some(value=>typeof value==='string'&&value.trim().toLocaleLowerCase()==='anime');
  }
  function getCatalogCounts(catalog,xuperItems=[]){
    const counts={movies:0,series:0,anime:0};
    for(const row of buildRows(catalog,null,xuperItems)){
      if(row.collection!=='sources')counts[isAnime(row.item)?'anime':row.collection]++;
    }
    return counts;
  }
  function buildRows(catalog,baseline,xuperItems=[]){
    const base=baseline?new Map(entries(baseline).map(r=>[r.comparison,r.item])):null;
    const rows=entries(catalog).map(row=>({
      key:row.key,collection:row.collection,index:row.index,item:row.item,
      catalogType:row.collection==='sources'?'sources':isAnime(row.item)?'anime':row.collection,
      missing:row.collection==='sources'?[]:missing(row.item),
      change:!base?'unknown':!base.has(row.comparison)?'added':stable(row.item)===stable(base.get(row.comparison))?'unchanged':'modified'
    }));
    const existing=new Set(rows.map(row=>String(row.item.id)));
    for(const source of xuperItems){
      if(existing.has(String(source.id)))continue;
      existing.add(String(source.id));
      const overrideKey=source.animeInfoUrl?'animeOverrides':'xuperOverrides';
      const patch=catalog[overrideKey]?.[source.id];
      const item={...source,categories:source.category==='anime'?['anime']:[],plot:source.synopsis,genre:(source.genres||[]).join(', '),...patch?.title};
      const previous=baseline?.[overrideKey]?.[source.id];
      rows.push({key:'xuper:'+source.id,collection:source.mediaType==='live'?'sources':source.mediaType==='movie'?'movies':'series',index:-1,item,
        source:'xuper',sourceItem:source,readOnly:!!source.readOnlyProvider,catalogType:source.mediaType==='live'?'sources':isAnime(item)?'anime':source.mediaType==='movie'?'movies':'series',missing:source.readOnlyProvider?[]:missing(item),
        change:source.readOnlyProvider?'unchanged':!baseline?'unknown':stable(patch)===stable(previous)?'unchanged':previous?'modified':patch?'added':'removed'});
    }
    return rows;
  }
  function getView(rows,options){
    const o=options||{};const section=o.section||'catalog';const query=String(o.query||'').toLocaleLowerCase().trim();
    const filtered=rows.filter(row=>{
      if(section==='live'?row.collection!=='sources':row.collection==='sources')return false;
      if(section==='pending'&&!row.missing.length)return false;
      if(o.type==='anime'){if(row.catalogType!=='anime')return false}
      else if(o.type&&o.type!=='all'&&row.collection!==o.type)return false;
      if(section==='catalog'&&['movies','series'].includes(o.type)&&row.catalogType==='anime')return false;
      if(o.status==='complete'&&row.missing.length)return false;
      if(o.status==='incomplete'&&!row.missing.length)return false;
      if(o.status==='changed'&&!['added','modified'].includes(row.change))return false;
      return !query||String(row.item.title||row.item.name||'').toLocaleLowerCase().includes(query);
    });
    const requested=Number(o.pageSize);
    const pageSize=requested>100?100:[25,50,100].includes(requested)?requested:25;
    const pageCount=Math.max(1,Math.ceil(filtered.length/pageSize));
    const page=Math.min(pageCount,Math.max(1,Math.floor(Number(o.page)||1)));
    return {rows:filtered.slice((page-1)*pageSize,page*pageSize),total:filtered.length,page,pageCount,pageSize};
  }
  function summarizeChanges(catalog,baseline){
    if(!baseline)return {known:false,added:0,modified:0,removed:0,total:0};
    const local=entries(catalog),base=entries(baseline);
    const baseMap=new Map(base.map(r=>[r.comparison,r.item]));const localKeys=new Set(local.map(r=>r.comparison));
    let added=0,modified=0,removed=0;
    for(const row of local){if(!baseMap.has(row.comparison))added++;else if(stable(row.item)!==stable(baseMap.get(row.comparison)))modified++;}
    for(const row of base)if(!localKeys.has(row.comparison))removed++;
    for(const key of ['xuperOverrides','animeOverrides']){
      const lp=catalog[key]||{},bp=baseline[key]||{};
      for(const id of new Set([...Object.keys(lp),...Object.keys(bp)])){
        if(!(id in bp))added++;else if(!(id in lp))removed++;else if(stable(lp[id])!==stable(bp[id]))modified++;
      }
    }
    return {known:true,added,modified,removed,total:added+modified+removed};
  }
  function resolveSelection(rows,key){return rows.find(row=>row.key===key)||null;}
  return {buildRows,getView,summarizeChanges,resolveSelection,isAnime,getCatalogCounts};
});
