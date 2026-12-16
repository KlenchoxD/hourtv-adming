import { catalogTitleAliases, normalizeTitle } from "./catalog.js";
import { episodeArtworkSeason, searchTvTitles } from "./tmdb.js";

type RecordValue = Record<string, unknown>;
const artworkKeys = ["poster", "backdrop", "thumbnail", "image", "logo", "still_url", "stillUrl"] as const;
const empty = { updated: 0, preserved: 0, missing: 0, review: 0, errors: 0 };
export type EpisodeArtworkReport = typeof empty;

export type EpisodeArtworkClient = {
  search: typeof searchTvTitles;
  season: typeof episodeArtworkSeason;
};

function record(value: unknown): value is RecordValue {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function records(value: unknown): RecordValue[] {
  return Array.isArray(value) ? value.filter(record) : [];
}

function number(value: unknown, minimum: number): number | undefined {
  if (typeof value !== "number" && (typeof value !== "string" || !/^\d+$/.test(value))) return undefined;
  const result = Number(value);
  return Number.isSafeInteger(result) && result >= minimum ? result : undefined;
}

function title(value: unknown): string {
  return typeof value === "string"
    ? value.split("|")[0].replace(/\s*\(\d{4}\)\s*$/, "")
        .replace(/\s*[-–—:]\s*(?:temporada|season)\s+\d+\s*$/i, "").trim()
    : "";
}

function still(episode: RecordValue): string | undefined {
  for (const key of artworkKeys) {
    const value = episode[key];
    if (typeof value === "string" && /^https?:\/\/\S+$/i.test(value.trim())) return value.trim();
  }
  return undefined;
}

export function createEpisodeArtworkEnricher(
  client: EpisodeArtworkClient = { search: searchTvTitles, season: episodeArtworkSeason },
) {
  const searches = new Map<string, ReturnType<EpisodeArtworkClient["search"]>>();
  const seasons = new Map<string, ReturnType<EpisodeArtworkClient["season"]>>();

  async function findSeries(series: RecordValue): Promise<number | undefined> {
    if (series.tmdbType && series.tmdbType !== "tv") return undefined;
    const linked = number(series.tmdbId ?? series.tmdb_id, 1);
    if (linked !== undefined) return linked;

    const mainTitle = series.title ?? series.name;
    const suffixYear = typeof mainTitle === "string"
      ? /\((\d{4})\)\s*(?:\||$)/.exec(mainTitle)?.[1]
      : undefined;
    const year = number(series.year ?? suffixYear, 1888);
    if (year === undefined || year > 9999) return undefined;
    const names = [...new Set(catalogTitleAliases(series).map(title).filter(Boolean))];
    const normalized = new Set(names.map(normalizeTitle));
    const matches = new Set<number>();
    for (const name of names) {
      const key = `${normalizeTitle(name)}:${year}`;
      let request = searches.get(key);
      if (!request) {
        request = client.search(name, year);
        searches.set(key, request);
      }
      const result = await request;
      if (result.totalPages > 1) return undefined;
      for (const item of result.titles) {
        if (item.year === year &&
            item.names.some((candidate) => normalized.has(normalizeTitle(candidate)))) {
          matches.add(item.id);
        }
      }
    }
    return matches.size === 1 ? matches.values().next().value : undefined;
  }

  return async function fillEpisodeArtwork(seriesList: unknown[]): Promise<EpisodeArtworkReport> {
    const report = { ...empty };
    for (const series of seriesList.filter(record)) {
      const pending = records(series.seasons).map((season) => ({
        season: number(season.number, 0),
        episodes: records(season.episodes).filter((episode) => {
          const existing = still(episode);
          if (!existing) return true;
          report.preserved++;
          // El lector de HourTV recibe la miniatura por poster.
          if (!(typeof episode.poster === "string" && episode.poster.trim()) &&
              series.poster !== existing && series.backdrop !== existing && series.cover !== existing) {
            episode.poster = existing;
            report.updated++;
          }
          return false;
        }),
      })).filter(({ episodes }) => episodes.length > 0);
      if (pending.length === 0) continue;

      let tmdbId: number | undefined;
      try {
        tmdbId = await findSeries(series);
      } catch {
        report.errors++;
      }
      if (tmdbId === undefined) {
        report.review += pending.reduce((total, season) => total + season.episodes.length, 0);
        continue;
      }
      for (const { season, episodes } of pending) {
        if (season === undefined) {
          report.review += episodes.length;
          continue;
        }
        try {
          const key = `${tmdbId}:${season}`;
          let request = seasons.get(key);
          if (!request) {
            request = client.season(tmdbId, season);
            seasons.set(key, request);
          }
          const images = await request;
          for (const episode of episodes) {
            const episodeNumber = number(episode.number, 1);
            if (episodeNumber === undefined) {
              report.review++;
              continue;
            }
            const image = images.get(episodeNumber);
            if (!image) {
              report.missing++;
              continue;
            }
            episode.poster = image;
            report.updated++;
          }
        } catch {
          report.errors++;
          report.review += episodes.length;
        }
      }
    }
    return report;
  };
}
