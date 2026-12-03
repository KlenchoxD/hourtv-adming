(function(root,factory){const api=factory();if(typeof module==='object')module.exports=api;else root.HourTVXuper=api;})(globalThis,function(){
  'use strict';
  function saveOverride(existing, title, episodes) {
    const result=JSON.parse(JSON.stringify(existing||{}));
    result.title={...result.title,...title};
    result.episodes={...result.episodes};
    for(const ep of episodes) {
      if(!(/^(?:xuper:episode:\d+|openplayer:episode:(?:tv|anime|novel):\d+:\d+:\d+)$/.test(ep.id))||!Number.isInteger(ep.number)||ep.number<1||!Number.isInteger(ep.season)||ep.season<1)throw new Error('Número de temporada o episodio no válido');
      result.episodes[ep.id]={...result.episodes[ep.id],...ep};
    }
    return result;
  }
  function create({getCatalog,save,render,toast,modal,overlay,fetchImpl=fetch}) {
    const escape=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
    let generation=0, current, initialTitle, episodes=[], episodesLoaded=false;
    const api=async params=>{const response=await fetchImpl('/api/xuper?'+new URLSearchParams(params));const body=await response.json();if(!response.ok)throw new Error(body.error||'No se pudo cargar Xuper');return body;};
    function shell(title,body,footer='') {modal.innerHTML=`<div class="modal-head"><h3>${escape(title)}</h3><button type="button" data-xuper="close" class="btn-ghost">Cerrar</button></div><div class="modal-body">${body}</div><div class="modal-foot">${footer}</div>`;overlay.classList.add('open');}
    async function loadItems() {
      const first=await api({action:'index',page:1});
      if(!Array.isArray(first.items)||!Number.isInteger(first.total)||first.total<0||first.total>100000)throw new Error('Respuesta de catálogo inválida');
      const items=[...first.items];
      const pages=Math.ceil(first.total/500);
      for(let page=2;page<=pages;page+=3){
        const batch=await Promise.all(Array.from({length:Math.min(3,pages-page+1)},(_,i)=>api({action:'index',page:page+i})));
        for(const data of batch){if(!Array.isArray(data.items)||data.total!==first.total)throw new Error('El catálogo cambió durante la carga; vuelve a intentarlo');items.push(...data.items);}
      }
      if(items.length!==first.total)throw new Error('La fuente devolvió un catálogo incompleto');
      return items;
    }
    const field=(key,label,value,textarea=false)=>`<label class="row">${label}${textarea?`<textarea data-field="${key}">${escape(value)}</textarea>`:`<input data-field="${key}" value="${escape(value)}">`}</label>`;
    function edit(item) {
      ++generation;current=item;episodes=[];episodesLoaded=false;
      const patch=getCatalog().xuperOverrides?.[item.id]||{};
      const title={...item,plot:item.synopsis,...patch.title};
      initialTitle={...title,genre:title.genre??item.genres?.join(', ')};
      shell(item.title,`<p>Guardar conserva la fuente de reproducción y tus correcciones anteriores.</p><section id="xuper-title">${field('title','Título',title.title)}${field('poster','Carátula',title.poster)}${field('backdrop','Fondo',title.backdrop)}${field('plot','Sinopsis',title.plot,true)}${field('year','Año',title.year)}${field('duration','Duración',title.duration)}${field('genre','Géneros',title.genre??item.genres?.join(', '))}</section>${item.mediaType==='series'?'<button type="button" class="btn-ghost" data-xuper="episodes">Cargar episodios para editar</button><div id="xuper-episodes"></div>':''}`,
        '<button type="button" class="btn-ghost" data-xuper="close">Volver al catálogo</button><button type="button" class="btn-primary" data-xuper="save">Guardar correcciones</button>');
    }
    async function loadEpisodes(button) {
      const request=++generation,id=current.id;button.disabled=true;
      try {
        const data=await api({action:'episodes',id});
        if(request!==generation||!overlay.classList.contains('open')||current.id!==id)return;
        const patches=getCatalog().xuperOverrides?.[id]?.episodes||{};
        episodes=data.episodes.map(ep=>({...ep,...patches[ep.id]}));episodesLoaded=true;
        modal.querySelector('#xuper-episodes').innerHTML=episodes.map((ep,i)=>`<details data-episode="${i}"><summary>T${ep.season}: E${ep.number} · ${escape(ep.title)}</summary>${field('number','Número de episodio',ep.number)}${field('season','Temporada',ep.season)}${field('title','Título',ep.title)}${field('poster','Miniatura',ep.poster)}${field('plot','Sinopsis',ep.plot,true)}${field('duration','Duración',ep.duration)}</details>`).join('');
        button.textContent=`${episodes.length} episodios cargados`;
      }catch(e){toast(e.message,'err');button.disabled=false;}
    }
    function collect(section){return Object.fromEntries([...section.querySelectorAll('[data-field]')].map(el=>[el.dataset.field,el.value.trim()]));}
    function saveEdits() {
      try {
        const edited=episodesLoaded?[...modal.querySelectorAll('[data-episode]')].map(section=>{
          const ep=episodes[Number(section.dataset.episode)],patch=collect(section);
          const changes=Object.fromEntries(Object.entries(patch).filter(([key,value])=>value!==String(ep[key]??'')));
          return Object.keys(changes).length?{...changes,id:ep.id,number:Number(patch.number),season:Number(patch.season)}:null;
        }).filter(Boolean):[];
        for(const section of [collect(modal.querySelector('#xuper-title')),...edited])for(const key of ['poster','backdrop'])if(section[key]){const u=new URL(section[key]);if(!['https:','http:'].includes(u.protocol)||u.username||u.password)throw new Error('La imagen debe tener una URL HTTP o HTTPS válida');}
        const catalog=getCatalog();const title=collect(modal.querySelector('#xuper-title'));
        if(!title.title)throw new Error('Escribe un título');
        const titleChanges=Object.fromEntries(Object.entries(title).filter(([key,value])=>value!==String(initialTitle[key]??'')));
        catalog.xuperOverrides={...catalog.xuperOverrides,[current.id]:saveOverride(catalog.xuperOverrides?.[current.id],titleChanges,edited)};
        save();render();toast('Correcciones guardadas. Pulsa Publicar cambios para aplicarlas.','ok');overlay.classList.remove('open');++generation;
      }catch(e){toast(e.message,'err');}
    }
    modal.addEventListener('click',e=>{const b=e.target.closest('[data-xuper]');if(!b)return;const a=b.dataset.xuper;if(a==='close'){++generation;overlay.classList.remove('open');}if(a==='save')saveEdits();if(a==='episodes')loadEpisodes(b);});
    return {edit,loadItems};
  }
  return {create,saveOverride};
});
