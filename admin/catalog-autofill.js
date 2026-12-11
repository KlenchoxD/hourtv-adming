(function(root, factory){
  const api = factory();
  if(typeof module === 'object' && module.exports) module.exports = api;
  else root.HourTVCatalogAutofill = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function(){
  'use strict';

  const detailFields = [
    'plot', 'cast', 'director', 'writer', 'releaseDate', 'year', 'genre',
    'rating', 'duration', 'poster', 'backdrop', 'tmdbId', 'tmdbType',
    'castPhotos', 'categories'
  ];

  function isMissing(value){
    if(value == null) return true;
    if(typeof value === 'string') return value.trim() === '';
    if(Array.isArray(value)) return value.length === 0;
    if(typeof value === 'object') return Object.keys(value).length === 0;
    return false;
  }

  function missingFields(item, type){
    const missing = detailFields.filter(field => isMissing(item[field]));
    if(isMissing(item.poster) && !isMissing(item.poster_url)) missing.splice(missing.indexOf('poster'), 1);
    if(isMissing(item.backdrop) && !isMissing(item.backdrop_url)) missing.splice(missing.indexOf('backdrop'), 1);
    if(type === 'tv' && (item.seasons || []).some(season => (season.episodes || []).some(episode =>
      ['title', 'plot', 'duration', 'poster'].some(field => isMissing(episode[field]))))) missing.push('episodes');
    return missing;
  }

  function normalizeTitle(value){
    return String(value || '').toLowerCase().normalize('NFD')
      .replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9]+/g, ' ').trim();
  }

  function query(params){
    return Object.entries(params).filter(([, value]) => value != null && value !== '')
      .map(([key, value]) => encodeURIComponent(key) + '=' + encodeURIComponent(String(value))).join('&');
  }

  function resolveType(_item, expected){return expected;}

  async function resolveDetail(item, expectedType, tmdbApi){
    const tmdbId = Number(item.tmdbId);
    if(Number.isSafeInteger(tmdbId) && tmdbId > 0){
      const type = resolveType(item, expectedType);
      const detail = await tmdbApi(query({action:'detail', type, id:tmdbId}));
      if(Number(detail.tmdbId) !== tmdbId || detail.tmdbType !== type)
        throw new Error('identity_mismatch');
      return detail;
    }

    const year = item.year || (item.releaseDate && String(item.releaseDate).slice(0, 4));
    const search = await tmdbApi(query({action:'search', q:item.title, year}));
    const title = normalizeTitle(item.title);
    const exact = (search.results || []).filter(candidate => {
      if(candidate.tmdbType !== expectedType) return false;
      const sameTitle = [candidate.title, candidate.originalTitle].some(value => normalizeTitle(value) === title);
      return sameTitle && (!year || Number(candidate.year) === Number(year));
    });
    if(exact.length !== 1) throw new Error(exact.length ? 'ambiguous_match' : 'no_match');
    const detail = await tmdbApi(query({action:'detail', type:expectedType, id:exact[0].tmdbId}));
    if(Number(detail.tmdbId) !== Number(exact[0].tmdbId) || detail.tmdbType !== expectedType)
      throw new Error('identity_mismatch');
    return detail;
  }

  function firstImage(...values){
    return values.find(value => typeof value === 'string' && value.trim()) || null;
  }

  function fillDetail(item, detail, classify){
    let fieldsFilled = 0;
    const set = (field, value) => {
      if(isMissing(item[field]) && !isMissing(value)){
        item[field] = value;
        fieldsFilled++;
      }
    };

    set('plot', detail.plot);
    set('cast', detail.cast);
    set('director', detail.director);
    set('writer', detail.writer);
    set('releaseDate', detail.releaseDate);
    set('year', detail.year);
    set('genre', Array.isArray(detail.genres) && detail.genres.length ? detail.genres.join(', ') : null);
    set('rating', detail.rating);
    set('duration', detail.duration);
    set('originalTitle', detail.originalTitle);
    set('tmdbId', detail.tmdbId);
    set('tmdbType', detail.tmdbType);

    const oldPoster = firstImage(item.poster, item.poster_url);
    const oldBackdrop = firstImage(item.backdrop, item.backdrop_url);
    set('poster', firstImage(detail.poster, oldPoster, detail.backdrop, oldBackdrop));
    set('backdrop', firstImage(detail.backdrop, oldBackdrop, detail.poster, oldPoster));

    if(isMissing(item.castPhotos) && detail.castPhotos && Object.keys(detail.castPhotos).length){
      item.castPhotos = detail.castPhotos;
      fieldsFilled++;
    }
    if(isMissing(item.categories) && typeof classify === 'function'){
      const categories = classify(detail);
      if(Array.isArray(categories) && categories.length){item.categories = categories; fieldsFilled++;}
    }
    return fieldsFilled;
  }

  async function fillEpisodes(item, detail, tmdbApi){
    const result = {updated:0, unresolved:0};
    for(const season of item.seasons || []){
      const episodes = season.episodes || [];
      if(!episodes.some(episode => ['title', 'plot', 'duration', 'poster'].some(field => isMissing(episode[field])))) continue;
      const number = Number(season.number);
      if(!Number.isSafeInteger(number) || number < 0){result.unresolved += episodes.length; continue;}
      try{
        const data = await tmdbApi(query({action:'season', id:detail.tmdbId, season:number, include_details:'true'}));
        if(Number(data.seasonNumber) !== number || !Array.isArray(data.episodes)) throw new Error('invalid_season');
        const byNumber = new Map(data.episodes.map(episode => [Number(episode.number), episode]));
        for(const episode of episodes){
          const metadata = byNumber.get(Number(episode.number));
          if(!metadata){
            if(['title', 'plot', 'duration', 'poster'].some(field => isMissing(episode[field]))) result.unresolved++;
            continue;
          }
          let changed = false;
          const set = (field, value) => {
            if(isMissing(episode[field]) && !isMissing(value)){episode[field] = value; changed = true;}
          };
          set('title', metadata.title);
          set('plot', metadata.plot);
          set('duration', metadata.duration);
          set('poster', firstImage(metadata.poster, episode.backdrop, episode.thumbnail, detail.backdrop, detail.poster));
          if(changed) result.updated++;
          if(['title', 'plot', 'duration', 'poster'].some(field => isMissing(episode[field]))) result.unresolved++;
        }
      }catch(_){
        result.unresolved += episodes.filter(episode => ['title', 'plot', 'duration', 'poster'].some(field => isMissing(episode[field]))).length;
      }
    }
    return result;
  }

  async function completeCatalog({catalog, tmdbApi, classify, onProgress, onItemUpdated} = {}){
    if(!catalog || typeof catalog !== 'object' || typeof tmdbApi !== 'function')
      throw new TypeError('catalog y tmdbApi son obligatorios');
    const entries = [
      ...(catalog.movies || []).map(item => ({item, type:'movie'})),
      ...(catalog.series || []).map(item => ({item, type:'tv'}))
    ].filter(({item, type}) => missingFields(item, type).length > 0);
    const result = {scanned:entries.length, changedItems:0, fieldsFilled:0, episodesUpdated:0, unresolvedEpisodes:0, unresolved:[]};

    for(let index = 0; index < entries.length; index++){
      const {item, type} = entries[index];
      if(typeof onProgress === 'function') onProgress({index:index+1, total:entries.length, title:item.title || 'Contenido'});
      try{
        const detail = await resolveDetail(item, type, tmdbApi);
        let changed = fillDetail(item, detail, classify);
        if(type === 'tv'){
          const episodes = await fillEpisodes(item, detail, tmdbApi);
          result.episodesUpdated += episodes.updated;
          result.unresolvedEpisodes += episodes.unresolved;
          changed += episodes.updated;
        }
        if(changed){
          result.changedItems++;
          result.fieldsFilled += changed;
          if(typeof onItemUpdated === 'function') await onItemUpdated(item);
        }
        if(missingFields(item, type).length)
          result.unresolved.push({title:item.title || 'Contenido', reason:'incomplete_tmdb_data'});
      }catch(error){
        result.unresolved.push({title:item.title || 'Contenido', reason:error && error.message || 'tmdb_unavailable'});
      }
    }
    result.changed = result.changedItems > 0;
    return result;
  }

  return {isMissing, missingFields, normalizeTitle, completeCatalog};
});
