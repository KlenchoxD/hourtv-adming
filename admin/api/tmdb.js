// Proxy a TMDB (themoviedb.org) para el panel de administración.
//
// Por qué existe: la ficha (año, género, rating, sinopsis, reparto, carátula)
// y sobre todo LAS TENDENCIAS tienen que salir de una fuente real, no de
// marcarlas a mano. TMDB tiene ficha en español y cubre películas,
// series, anime y telenovelas.
//
// La clave vive en la variable de entorno TMDB_KEY del proyecto de Vercel,
// así no viaja al navegador. Acepta tanto una API key v3 como un token v4.
//
// Acciones:
//   /api/tmdb?action=search&q=Matrix[&year=1999]
//   /api/tmdb?action=detail&type=movie|tv&id=603
//   /api/tmdb?action=season&id=1399&season=1
//   /api/tmdb?action=trending[&window=day|week]

const BASE = 'https://api.themoviedb.org/3';
const IMG = 'https://image.tmdb.org/t/p';
const LANG = 'es-ES';

function auth() {
  const key = process.env.TMDB_KEY;
  if (!key) return null;
  // Los tokens v4 son JWT y van por cabecera; las api_key v3 van por query.
  return key.startsWith('eyJ')
    ? { header: { Authorization: 'Bearer ' + key } }
    : { query: 'api_key=' + encodeURIComponent(key) };
}

async function tmdb(path, params, a, language = LANG) {
  const qs = [a.query, 'language=' + encodeURIComponent(language), params].filter(Boolean).join('&');
  const r = await fetch(BASE + path + '?' + qs, { headers: a.header || {}, signal: AbortSignal.timeout(15000) });
  if (!r.ok) throw new Error('TMDB ' + r.status + ' en ' + path);
  return r.json();
}

const img = (path, size) => (path ? IMG + '/' + size + path : null);

// Resultado de búsqueda, ya normalizado a lo que usa el panel.
function card(row) {
  const type = row.media_type || (row.title ? 'movie' : 'tv');
  if (type !== 'movie' && type !== 'tv') return null;
  const date = row.release_date || row.first_air_date || '';
  return {
    tmdbId: row.id,
    tmdbType: type,
    title: row.title || row.name || '',
    originalTitle: row.original_title || row.original_name || '',
    year: date ? Number(date.slice(0, 4)) : null,
    releaseDate: date || null,
    plot: row.overview || '',
    rating: row.vote_average ? Math.round(row.vote_average * 10) / 10 : null,
    votes: row.vote_count || 0,
    popularity: row.popularity || 0,
    poster: img(row.poster_path, 'w500'),
    backdrop: img(row.backdrop_path, 'w1280'),
    genreIds: row.genre_ids || [],
  };
}

module.exports = async (req, res) => {
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  const a = auth();
  if (!a) {
    return res.status(500).json({
      error:
        'Falta la clave de TMDB. Añade la variable de entorno TMDB_KEY en ' +
        'Vercel (Settings → Environment Variables) con tu API key de ' +
        'themoviedb.org y vuelve a desplegar.',
    });
  }

  const { action, q, year, type, id, window, season } = req.query;
  try {
    if (action === 'season') {
      const seriesId = Number(id), seasonNumber = Number(season);
      if (!/^\d+$/.test(String(id)) || !Number.isSafeInteger(seriesId) || seriesId < 1 ||
          !/^\d+$/.test(String(season)) || !Number.isSafeInteger(seasonNumber) || seasonNumber < 0) {
        return res.status(400).json({ error: 'id debe ser un entero positivo y season un entero igual o mayor que cero.' });
      }
      const data = await tmdb('/tv/' + seriesId + '/season/' + seasonNumber, '', a);
      if (data.season_number !== seasonNumber || !Array.isArray(data.episodes))
        throw new Error('TMDB devolvió una temporada no válida.');
      const includeDetails = req.query.include_details === 'true';
      let fallbackEpisodes = new Map();
      if (includeDetails && data.episodes.some(episode => !episode.name || !episode.overview)) {
        for (const language of ['es-MX', 'en-US']) {
          try {
            const fallback = await tmdb('/tv/' + seriesId + '/season/' + seasonNumber, '', a, language);
            for (const episode of fallback.episodes || []) {
              const previous = fallbackEpisodes.get(episode.episode_number) || {};
              fallbackEpisodes.set(episode.episode_number, {
                name: previous.name || episode.name || '',
                overview: previous.overview || episode.overview || '',
                runtime: previous.runtime || episode.runtime || null,
              });
            }
          } catch (_) {}
          const allCovered = data.episodes.every(episode => {
            const fallback = fallbackEpisodes.get(episode.episode_number) || {};
            return (episode.name || fallback.name) && (episode.overview || fallback.overview) &&
              (episode.runtime || fallback.runtime);
          });
          if (allCovered) break;
        }
      }
      return res.status(200).json({
        seasonNumber,
        episodes: data.episodes.map(episode => ({
          number: episode.episode_number,
          poster: img(episode.still_path, 'w300'),
          ...(includeDetails ? {
            title: episode.name || (fallbackEpisodes.get(episode.episode_number) || {}).name || '',
            plot: episode.overview || (fallbackEpisodes.get(episode.episode_number) || {}).overview || '',
            duration: episode.runtime || (fallbackEpisodes.get(episode.episode_number) || {}).runtime
              ? (episode.runtime || fallbackEpisodes.get(episode.episode_number).runtime) + ' min' : null,
          } : {}),
        })),
      });
    }
    if (action === 'search') {
      if (!q) return res.status(400).json({ error: 'Falta el parámetro q.' });
      const params =
        'query=' +
        encodeURIComponent(q) +
        '&include_adult=false' +
        (year ? '&year=' + encodeURIComponent(year) : '');
      const data = await tmdb('/search/multi', params, a);
      const results = (data.results || []).map(card).filter(Boolean);
      return res.status(200).json({ results });
    }

    if (action === 'summary') {
      const summaryId = Number(id);
      if (!/^\d+$/.test(String(id)) || !Number.isSafeInteger(summaryId) || summaryId < 1 ||
          (type !== 'movie' && type !== 'tv')) {
        return res.status(400).json({ error: 'Faltan type (movie|tv) e id.' });
      }
      let data = await tmdb('/' + type + '/' + id, '', a);
      if (req.query.include_overview === 'true' && !data.overview) {
        for (const language of ['es-MX', 'en-US']) {
          try {
            const fallback = await tmdb('/' + type + '/' + id, '', a, language);
            if (fallback.overview) { data = {...data, overview:fallback.overview}; break; }
          } catch (_) {}
        }
      }
      const base = card({ ...data, media_type: type });
      const runtime = data.runtime || (data.episode_run_time && data.episode_run_time[0]);
      return res.status(200).json({
        ...base,
        genres: (data.genres || []).map(g => g.name),
        genreIds: (data.genres || []).map(g => g.id),
        originCountry: data.origin_country || [],
        originalLanguage: data.original_language || '',
        duration: runtime ? runtime + ' min' : null,
        seasons: data.number_of_seasons || null,
        episodes: data.number_of_episodes || null,
      });
    }

    if (action === 'detail') {
      if (!id || (type !== 'movie' && type !== 'tv')) {
        return res.status(400).json({ error: 'Faltan type (movie|tv) e id.' });
      }
      let data = await tmdb(
        '/' + type + '/' + id,
        'append_to_response=credits',
        a,
      );
      if (!data.overview) {
        for (const language of ['es-MX', 'en-US']) {
          try {
            const fallback = await tmdb('/' + type + '/' + id, 'append_to_response=credits', a, language);
            if (fallback.overview) { data = {...data, overview:fallback.overview}; break; }
          } catch (_) {}
        }
      }
      const base = card({ ...data, media_type: type });
      const crew = (data.credits && data.credits.crew) || [];
      const cast = (data.credits && data.credits.cast) || [];
      const runtime =
        data.runtime || (data.episode_run_time && data.episode_run_time[0]);
      const writingJobs = /^(writer|screenplay|teleplay|story|screenstory|adaptation)$/i;
      const writers = [...new Set(crew.filter(person => writingJobs.test(person.job || '') && person.name)
        .map(person => person.name))];
      if (!writers.length && type === 'tv') {
        writers.push(...new Set((data.created_by || []).map(person => person.name).filter(Boolean)));
      }
      return res.status(200).json({
        ...base,
        genres: (data.genres || []).map((g) => g.name),
        genreIds: (data.genres || []).map((g) => g.id),
        originCountry: data.origin_country || [],
        originalLanguage: data.original_language || '',
        duration: runtime ? runtime + ' min' : null,
        cast: cast
          .slice(0, 30)
          .map((c) => c.name)
          .join(', '),
        castPhotos: Object.fromEntries(cast.slice().sort((a,b)=>(a.order||0)-(b.order||0)).slice(0,6).filter(c=>c.profile_path).map(c=>[c.name,'https://image.tmdb.org/t/p/w185'+c.profile_path])),
        director: (
          crew.find((c) => c.job === 'Director') ||
          (data.created_by && data.created_by[0]) ||
          {}
        ).name,
        writer: writers.join(', ') || null,
        seasons: data.number_of_seasons || null,
        episodes: data.number_of_episodes || null,
      });
    }

    if (action === 'trending') {
      const w = window === 'day' ? 'day' : 'week';
      const data = await tmdb('/trending/all/' + w, '', a);
      const results = (data.results || []).map(card).filter(Boolean);
      return res.status(200).json({ window: w, results });
    }

    return res.status(400).json({ error: 'action debe ser search, detail, season o trending.' });
  } catch (e) {
    return res.status(502).json({ error: e.message });
  }
};
