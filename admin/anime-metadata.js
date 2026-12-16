(function(root,factory){
  const api=factory();
  if(typeof module==='object')module.exports=api;
  else root.HourTVAnimeMetadata=api;
})(globalThis,function(){
  'use strict';

  function key(value){
    try{
      const url=new URL(value);
      if(!['http:','https:'].includes(url.protocol)||url.username||url.password)return null;
      return 'anime1v:'+url.host+url.pathname.replace(/\/+$/,'')+url.search;
    }catch{return null;}
  }

  function number(value){
    if(typeof value!=='number'&&typeof value!=='string')return null;
    const text=String(value).trim();
    return /^\d{1,6}(?:\.\d{1,4})?$/.test(text)?Number(text):null;
  }

  function image(value){
    if(typeof value!=='string'||!value||value.length>2048)return false;
    try{
      const url=new URL(value);
      return ['http:','https:'].includes(url.protocol)&&!url.username&&!url.password;
    }catch{return false;}
  }

  function applyTitle(item,patch){
    if(!patch)return item;
    return {...item,
      ...(image(patch.poster)?{image:patch.poster}:{}),
      ...(typeof patch.plot==='string'&&patch.plot.length<=12000?{description:patch.plot}:{})
    };
  }

  function apply(response,overrides,infoUrl){
    const data=response?.data;
    if(!response?.success||!data)return response;
    if(Array.isArray(data.results)){
      return {...response,data:{...data,results:data.results.map(item=>applyTitle(item,overrides[key(item?.url)]?.title))}};
    }
    if(!infoUrl)return response;
    const patch=overrides[key(data.url)]??overrides[key(infoUrl)];
    if(!patch)return response;
    const title=applyTitle(data,patch.title);
    if(!Array.isArray(data.episodes))return {...response,data:title};
    const planned=data.episodes.map(episode=>{
      const edit=patch.episodes?.[key(episode?.url)];
      return {episode,edit,number:edit?.number==null?null:number(edit.number)};
    });
    const counts=new Map();
    for(const entry of planned){
      const value=entry.number??number(entry.episode?.number);
      if(value!=null)counts.set(value,(counts.get(value)??0)+1);
    }
    const renumberSafe=planned.every(entry=>entry.number==null||counts.get(entry.number)===1);
    const episodes=planned.map(({episode,edit,number:replacement})=>edit?{
      ...episode,
      ...(typeof edit.title==='string'&&edit.title.length<=250?{title:edit.title}:{}),
      ...(image(edit.poster)?{still:edit.poster}:{}),
      ...(replacement!=null&&renumberSafe?{number:replacement}:{})
    }:episode);
    return {...response,data:{...title,episodes}};
  }

  return {key,number,image,apply};
});
