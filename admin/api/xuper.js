// Read-only metadata proxy. Playback URLs and arbitrary upstream URLs are never accepted.
const SNAPSHOT = 'https://raw.githubusercontent.com/KlenchoxD/hourtv-adming/master/assets/data/provider_catalog.json';
let cached, expires = 0;
async function json(url) {
  const response = await fetch(url, {headers:{Accept:'application/json',Referer:'https://lamovie.org/'},signal:AbortSignal.timeout(15000)});
  if (!response.ok) throw new Error('Fuente de metadatos no disponible');
  return response.json();
}
function episode(post, season, index) {
  const images = Array.isArray(post.images) ? post.images[0] : post.images;
  const still = images?.still;
  const poster = post.still_path ? `https://image.tmdb.org/t/p/w500${post.still_path}` : still ? new URL(still.replace(/^\//,''),'https://lamovie.org/wp-content/uploads/').href : '';
  return {id:`xuper:episode:${post._id}`,number:Number(post.episode_number)||index+1,season:Number(post.season_number)||season,
    title:String(post.title||''),poster,plot:String(post.overview||post.synopsis||''),duration:post.runtime ? `${post.runtime} min` : ''};
}
async function handler(req,res) {
  res.setHeader('Content-Type','application/json; charset=utf-8');
  if(req.method && req.method!=='GET')return res.status(405).json({error:'Método no permitido'});
  try {
    if(req.query.action==='episodes') {
      const id=String(req.query.id||'');
      const op=/^openplayer:(tv|anime|novel):(\d+)$/.exec(id);
      if(op){
        const data=await json(`https://openplayer.sbs/api/${op[1]}/${op[2]}`);
        if(String(data.id)!==op[2]||!Array.isArray(data.episodes))throw new Error('Respuesta inválida');
        return res.status(200).json({episodes:data.episodes.map(ep=>({id:`openplayer:episode:${op[1]}:${op[2]}:${ep.season}:${ep.episode}`,season:Number(ep.season),number:Number(ep.episode),title:String(ep.name||''),poster:ep.img||'',plot:ep.overview||'',duration:ep.duration||''}))});
      }
      if(!/^xuper:(tvshows|animes|novels):\d+$/.test(id))return res.status(400).json({error:'Serie no válida'});
      const load=(season,page=1)=>json(`https://lamovie.org/wp-api/v1/single/episodes/list?_id=${id.split(':')[2]}&season=${season}&page=${page}&postsPerPage=100`);
      const first=await load(1);
      if(!Array.isArray(first.data?.posts))throw new Error('Respuesta inválida');
      const seasons=[...new Set((first.data.seasons||[1]).map(Number))].filter(n=>Number.isInteger(n)&&n>0&&n<=100).sort((a,b)=>a-b);
      const episodes=[];
      for(const season of seasons) {
        let data=season===1?first:await load(season);
        let pages=Number(data.data?.pagination?.totalPages||data.data?.pagination?.total_pages||data.data?.pagination?.last_page||1);
        if(!Number.isInteger(pages)||pages<1||pages>100)throw new Error('Paginación inválida');
        for(let page=1;page<=pages;page++) {
          if(page>1)data=await load(season,page);
          if(!Array.isArray(data.data?.posts))throw new Error('Respuesta inválida');
          episodes.push(...data.data.posts.filter(p=>p._id!=null).map((p,i)=>episode(p,season,i+(page-1)*100)));
        }
      }
      return res.status(200).json({episodes});
    }
    if(!cached || Date.now()>expires) {
      const data=await json(SNAPSHOT);
      if(!Array.isArray(data.items))throw new Error('Catálogo inválido');
      cached=data.items; expires=Date.now()+300000;
    }
    const query=String(req.query.q||'').toLocaleLowerCase().slice(0,200);
    const type=String(req.query.type||'');
    const page=Math.max(1,Math.min(10000,Number.parseInt(req.query.page)||1));
    const pageSize=req.query.action==='index'?500:25;
    const items=cached.filter(i=>(!type||i.mediaType===type)&&(!query||`${i.title} ${i.originalTitle||''}`.toLocaleLowerCase().includes(query)));
    return res.status(200).json({items:items.slice((page-1)*pageSize,page*pageSize),total:items.length,page});
  } catch (_) { return res.status(502).json({error:'No se pudieron cargar los metadatos Xuper. Tus correcciones siguen guardadas.'}); }
}
module.exports=handler;
module.exports.episode=episode;
