(function(root,factory){const api=factory();if(typeof module==='object')module.exports=api;else root.HourTVXuper=api;})(globalThis,function(){
  'use strict';
  function saveOverride(existing, title, episodes) {
    const result=JSON.parse(JSON.stringify(existing||{}));
    result.title={...result.title,...title};
    result.episodes={...result.episodes};
    for(const ep of episodes) {
      if(!/^xuper:episode:\d+$/.test(ep.id)||!Number.isInteger(ep.number)||ep.number<1||!Number.isInteger(ep.season)||ep.season<1)throw new Error('Número de temporada o episodio no válido');
      result.episodes[ep.id]={...result.episodes[ep.id],...ep};
    }
    return result;
  }
  function create({getCatalog,save,render,toast,modal,overlay,fetchImpl=fetch}) {
    const escape=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
    let generation=0, page=1, query='', type='', current, initialTitle, episodes=[], episodesLoaded=false, timer;
    const api=async params=>{const response=await fetchImpl('/api/xuper?'+new URLSearchParams(params));const body=await response.json();if(!response.ok)throw new Error(body.error||'No se pudo cargar Xuper');return body;};
    function shell(title,body,footer='') {modal.innerHTML=`<div class="modal-head"><h3>${escape(title)}</h3><button type="button" data-xuper="close" class="btn-ghost">Cerrar</button></div><div class="modal-body">${body}</div><div class="modal-foot">${footer}</div>`;overlay.classList.add('open');}
    async function browse() {
      const focused=document.activeElement?.id==='xuper-query';
      const cursor=document.activeElement?.selectionStart;
      const request=++generation;
      shell('Catálogo Xuper',`<p>Las correcciones se guardan aparte de la fuente original. Después pulsa «Publicar cambios».</p><div class="row"><label>Buscar título<input id="xuper-query" value="${escape(query)}"></label><label>Tipo<select id="xuper-type"><option value="">Todos</option><option value="movie" ${type==='movie'?'selected':''}>Películas</option><option value="series" ${type==='series'?'selected':''}>Series y anime</option></select></label></div><div id="xuper-results">Cargando…</div>`);
      if(focused){const input=modal.querySelector('#xuper-query');input.focus();input.setSelectionRange(cursor,cursor);}
      try {
        const data=await api({q:query,type,page});
        if(request!==generation||!overlay.classList.contains('open'))return;
        modal.querySelector('#xuper-results').innerHTML=`<p>${data.total} títulos · Página ${page}</p>`+data.items.map((item,index)=>`<p><button type="button" class="btn-ghost" data-xuper-item="${index}">${escape(item.title)} · ${escape(item.year)}${getCatalog().xuperOverrides?.[item.id]?' · Corregido':''}</button></p>`).join('')+`<button type="button" class="btn-ghost" data-xuper="prev" ${page<=1?'disabled':''}>Anterior</button> <button type="button" class="btn-ghost" data-xuper="next" ${page*25>=data.total?'disabled':''}>Siguiente</button>`;
        for(const button of modal.querySelectorAll('[data-xuper-item]'))button.onclick=()=>edit(data.items[Number(button.dataset.xuperItem)]);
      }catch(e){if(request===generation)modal.querySelector('#xuper-results').textContent=e.message;}
    }
    const field=(key,label,value,textarea=false)=>`<label class="row">${label}${textarea?`<textarea data-field="${key}">${escape(value)}</textarea>`:`<input data-field="${key}" value="${escape(value)}">`}</label>`;
    function edit(item) {
      ++generation;current=item;episodes=[];episodesLoaded=false;
      const patch=getCatalog().xuperOverrides?.[item.id]||{};
      const title={...item,plot:item.synopsis,...patch.title};
      initialTitle={...title,genre:title.genre??item.genres?.join(', ')};
      shell(item.title,`<p>Guardar conserva la fuente de reproducción y tus correcciones anteriores.</p><section id="xuper-title">${field('title','Título',title.title)}${field('poster','Carátula',title.poster)}${field('backdrop','Fondo',title.backdrop)}${field('plot','Sinopsis',title.plot,true)}${field('year','Año',title.year)}${field('duration','Duración',title.duration)}${field('genre','Géneros',title.genre??item.genres?.join(', '))}</section>${item.mediaType==='series'?'<button type="button" class="btn-ghost" data-xuper="episodes">Cargar episodios para editar</button><div id="xuper-episodes"></div>':''}`,
        '<button type="button" class="btn-ghost" data-xuper="back">Volver al catálogo</button><button type="button" class="btn-primary" data-xuper="save">Guardar correcciones</button>');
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
    modal.addEventListener('click',e=>{const b=e.target.closest('[data-xuper]');if(!b)return;const a=b.dataset.xuper;if(a==='close'){++generation;overlay.classList.remove('open');}if(a==='save')saveEdits();if(a==='back')browse();if(a==='episodes')loadEpisodes(b);if(a==='prev'){page--;browse();}if(a==='next'){page++;browse();}});
    modal.addEventListener('input',e=>{if(e.target.id==='xuper-query'){query=e.target.value;page=1;clearTimeout(timer);timer=setTimeout(browse,400);}});
    modal.addEventListener('change',e=>{if(e.target.id==='xuper-type'){type=e.target.value;page=1;browse();}});
    return {browse};
  }
  return {create,saveOverride};
});
