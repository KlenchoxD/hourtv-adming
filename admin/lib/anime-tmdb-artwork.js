"use strict";

const { image } = require("../anime-metadata");
const base = "https://api.themoviedb.org/3";
const images = "https://image.tmdb.org/t/p/w300";
const cacheTtl = 6 * 60 * 60 * 1000;

function integer(value, minimum) {
  const text = String(value ?? "");
  if (!/^\d+$/.test(text)) return null;
  const parsed = Number(text);
  return Number.isSafeInteger(parsed) && parsed >= minimum ? parsed : null;
}

function titleKey(value) {
  return typeof value === "string"
    ? value.normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim()
    : "";
}

function createAnimeEpisodeArtwork({ env = process.env, fetchImpl = fetch } = {}) {
  const credential = String(env.TMDB_KEY || "").trim();
  const cache = new Map();

  function get(path, params, signal) {
    const url = new URL(base + path);
    url.searchParams.set("language", "es-ES");
    const headers = { Accept: "application/json" };
    if (credential.startsWith("eyJ")) headers.Authorization = "Bearer " + credential;
    else url.searchParams.set("api_key", credential);
    for (const [key, value] of Object.entries(params)) url.searchParams.set(key, value);
    return fetchImpl(url.href, { headers, signal }).then((response) => {
      if (!response.ok) throw new Error("TMDB artwork unavailable");
      return response.json();
    });
  }

  async function findStills(data, override) {
    const signal = AbortSignal.timeout(2500);
    const explicitId = integer(override?.tmdbId, 1);
    const explicitSeason = integer(override?.tmdbSeason, 0);
    if (explicitId !== null && explicitSeason !== null) {
      const season = await get(`/tv/${explicitId}/season/${explicitSeason}`, {}, signal);
      return readSeason(season, explicitSeason);
    }
    const year = /\b(\d{4})\b/.exec(String(data.year ?? data.startDate ?? ""))?.[1];
    const aliases = [data.alternativeTitles, data.alternateTitles, data.aliases]
      .flatMap((value) => Array.isArray(value) ? value : []);
    const variants = new Map();
    for (const name of [data.title, data.originalTitle, data.original_name, ...aliases]) {
      const key = titleKey(name);
      if (key && !variants.has(key)) variants.set(key, name);
    }
    if (!year || variants.size === 0) return null;
    let id = explicitId;
    if (id === null) {
      const names = Array.from(variants.values()).slice(0, 3);
      const responses = await Promise.all(names.map((query) => get("/search/tv", {
        query, first_air_date_year: year, include_adult: "false",
      }, signal)));
      if (responses.some((result) => ![0, 1].includes(result.total_pages) ||
          !Array.isArray(result.results))) return null;
      const matches = new Set(responses.flatMap((result) => result.results).filter((item) =>
        String(item.first_air_date || "").startsWith(year + "-") &&
        [item.name, item.original_name].some((name) => variants.has(titleKey(name))) &&
        integer(item.id, 1) !== null,
      ).map((item) => Number(item.id)));
      if (matches.size !== 1) return null;
      id = matches.values().next().value;
    }
    const detail = await get(`/tv/${id}`, {}, signal);
    if (detail.number_of_seasons !== 1) return null;
    const season = await get(`/tv/${id}/season/1`, {}, signal);
    return readSeason(season, 1);
  }

  function readSeason(data, number) {
    if (data?.season_number !== number || !Array.isArray(data.episodes)) return null;
    const result = new Map();
    const seen = new Set();
    for (const episode of data.episodes) {
      const episodeNumber = integer(episode.episode_number, 1);
      if (episodeNumber === null || seen.has(episodeNumber)) return null;
      seen.add(episodeNumber);
      if (typeof episode.still_path === "string" &&
          /^\/[\w.-]+\.(?:jpe?g|webp|png)$/i.test(episode.still_path)) {
        result.set(episodeNumber, images + episode.still_path);
      }
    }
    return result;
  }

  return async function enrich(response, override) {
    const data = response?.data;
    if (!credential || !response?.success || !Array.isArray(data?.episodes) ||
        !data.episodes.some((episode) => !image(episode.still))) return response;
    const key = JSON.stringify([data.url, data.title, data.year ?? data.startDate, override?.tmdbId, override?.tmdbSeason]);
    let entry = cache.get(key);
    if (!entry || entry.expires <= Date.now()) {
      if (cache.size >= 200) cache.delete(cache.keys().next().value);
      entry = { expires: Date.now() + cacheTtl };
      entry.promise = findStills(data, override).catch(() => {
        if (cache.get(key) === entry) cache.delete(key);
        return null;
      });
      cache.set(key, entry);
    }
    const stills = await entry.promise;
    if (!stills?.size) return response;
    const episodes = data.episodes.map((episode) => {
      if (image(episode.still)) return episode;
      const still = stills.get(integer(episode.number, 1));
      return still ? { ...episode, still } : episode;
    });
    return { ...response, data: { ...data, episodes } };
  };
}

module.exports = { createAnimeEpisodeArtwork };
