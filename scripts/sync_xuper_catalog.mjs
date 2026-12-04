import { mkdir, rename, writeFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const REPOSITORY_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const DEFAULT_API_BASE = 'https://lamovie.org/wp-api/v1';
const DEFAULT_UPLOADS_BASE = 'https://lamovie.org/wp-content/uploads';
const PAGE_SIZE = 30;
const REQUEST_TIMEOUT_MS = 20_000;
const CONCURRENCY = 4;
const MAX_ATTEMPTS = 4;

export const XUPER_POST_TYPES = Object.freeze([
  { postType: 'movies', mediaType: 'movie', category: 'pelicula', label: 'Películas' },
  { postType: 'tvshows', mediaType: 'series', category: 'serie', label: 'Series' },
  { postType: 'animes', mediaType: 'series', category: 'anime', label: 'Anime' },
  { postType: 'novels', mediaType: 'series', category: 'novela', label: 'Novelas' },
]);

function firstText(...values) {
  for (const value of values) {
    if (typeof value === 'string' || typeof value === 'number') {
      const text = String(value).trim();
      if (text && text.toLowerCase() !== 'null') return text;
    }
  }
  return '';
}

function imageValue(post, key) {
  const images = Array.isArray(post?.images) ? post.images[0] : post?.images;
  if (images && typeof images === 'object') return images[key];
  return '';
}

export function resolveImageUrl(value, uploadsBase = DEFAULT_UPLOADS_BASE) {
  const path = firstText(value);
  if (!path) return '';
  if (/^https?:\/\//i.test(path)) return path;
  if (path.startsWith('//')) return `https:${path}`;

  const origin = new URL(uploadsBase).origin;
  if (/^\/(?:wp-content\/uploads\/|uploads\/)/i.test(path)) {
    return new URL(path, `${origin}/`).toString();
  }
  return new URL(path.replace(/^\/+/, ''), `${uploadsBase.replace(/\/+$/, '')}/`).toString();
}

function genreNames(value) {
  if (!Array.isArray(value)) return [];
  const names = [];
  for (const genre of value) {
    let name = '';
    if (typeof genre === 'string') {
      name = genre;
    } else if (genre && typeof genre === 'object') {
      name = firstText(genre.name, genre.label, genre.slug);
    }
    // The upstream listing also sends numeric taxonomy IDs. Keep those out of
    // the UI instead of displaying implementation objects or opaque IDs.
    if (name && !/^\d+$/.test(name) && !names.includes(name)) names.push(name);
  }
  return names;
}

function yearOf(post, title) {
  const releaseDate = firstText(post?.release_date);
  const fromDate = releaseDate.match(/(?:^|\D)(\d{4})(?:\D|$)/)?.[1];
  const fromTitle = title.match(/\((\d{4})\)/)?.[1];
  const year = fromDate || fromTitle || '';
  return year && Number(year) > 1900 && Number(year) < 2100 ? year : '';
}

function durationOf(value) {
  const raw = firstText(value);
  if (!raw) return '';
  const minutes = Number.parseFloat(raw);
  return Number.isFinite(minutes) && minutes > 0
    ? `${Math.round(minutes)} min`
    : raw;
}

export function normalizeMovieZonePost(postType, post, uploadsBase = DEFAULT_UPLOADS_BASE) {
  if (!post || typeof post !== 'object') return null;
  const config = XUPER_POST_TYPES.find((item) => item.postType === postType);
  if (!config) return null;

  const rawId = firstText(post._id, post.id);
  const title = firstText(post.title, post.original_title);
  if (!rawId || !title) return null;

  const originalTitle = firstText(post.original_title);
  const releaseDate = firstText(post.release_date);
  const genres = genreNames(post.genres);
  const displayGenres = [...genres];
  if (config.category === 'anime' && !displayGenres.includes('Anime')) {
    displayGenres.unshift('Anime');
  }
  if (config.category === 'novela' && !displayGenres.includes('Novela')) {
    displayGenres.unshift('Novela');
  }

  const rating = firstText(post.rating, post.community_rating);
  const poster = resolveImageUrl(imageValue(post, 'poster'), uploadsBase);
  const backdrop = resolveImageUrl(imageValue(post, 'backdrop'), uploadsBase);

  return {
    id: `xuper:${postType}:${rawId}`,
    mediaType: config.mediaType,
    category: config.category,
    title,
    originalTitle,
    year: yearOf(post, title),
    rating,
    duration: durationOf(post.runtime),
    releaseDate,
    synopsis: firstText(post.overview),
    genres: displayGenres,
    poster,
    backdrop: backdrop || poster,
  };
}

function safeApiBase(value) {
  const parsed = new URL(value || DEFAULT_API_BASE);
  if (parsed.protocol !== 'https:' || parsed.username || parsed.password) {
    throw new Error('XUPER_CATALOG_API_URL must be an HTTPS URL without credentials.');
  }
  return parsed.toString().replace(/\/+$/, '');
}

async function fetchPage(apiBase, postType, page) {
  const url = new URL(`${apiBase}/listing/movies`);
  url.search = new URLSearchParams({
    page: String(page),
    orderBy: 'ID',
    order: 'desc',
    postType,
    postsPerPage: String(PAGE_SIZE),
  });

  let lastError;
  for (let attempt = 0; attempt < MAX_ATTEMPTS; attempt += 1) {
    try {
      const response = await fetch(url, {
        headers: {
          Accept: 'application/json',
          'User-Agent': 'HourTV catalog sync/1.1.56',
        },
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      });
      if (response.status === 429 || response.status >= 500) {
        lastError = new Error(`HTTP ${response.status}`);
        if (attempt + 1 < MAX_ATTEMPTS) {
          const retryAfter = Number.parseFloat(response.headers.get('retry-after') || '');
          const delay = Number.isFinite(retryAfter)
            ? Math.min(30_000, retryAfter * 1000)
            : Math.min(15_000, 750 * (2 ** attempt));
          await new Promise((resolveDelay) => setTimeout(resolveDelay, delay));
          continue;
        }
        break;
      }
      if (!response.ok) throw new Error(`HTTP ${response.status}`);

      const json = await response.json();
      const data = json?.data;
      if (!Array.isArray(data?.posts) || !data?.pagination) {
        throw new Error('Unexpected catalog response shape');
      }
      return {
        posts: data.posts,
        lastPage: Math.max(1, Number.parseInt(data.pagination.last_page, 10) || 1),
        total: Math.max(0, Number.parseInt(data.pagination.total, 10) || 0),
      };
    } catch (error) {
      lastError = error;
      if (attempt + 1 < MAX_ATTEMPTS) {
        await new Promise((resolveDelay) =>
          setTimeout(resolveDelay, Math.min(15_000, 750 * (2 ** attempt))),
        );
      }
    }
  }

  const reason = lastError?.message?.startsWith('HTTP ')
    ? lastError.message
    : lastError?.name || 'network error';
  throw new Error(`Xuper catalog request failed (${postType}, page ${page}, ${reason}).`);
}

async function mapWithConcurrency(items, limit, mapper) {
  const output = new Array(items.length);
  let cursor = 0;
  const workers = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (true) {
      const index = cursor;
      cursor += 1;
      if (index >= items.length) return;
      output[index] = await mapper(items[index], index);
    }
  });
  await Promise.all(workers);
  return output;
}

export async function buildXuperCatalog({
  apiBase = DEFAULT_API_BASE,
  uploadsBase = DEFAULT_UPLOADS_BASE,
  concurrency = CONCURRENCY,
  fetchPageImpl = fetchPage,
} = {}) {
  const base = safeApiBase(apiBase);
  const firstPages = await Promise.all(
    XUPER_POST_TYPES.map(async (config) => ({
      config,
      first: await fetchPageImpl(base, config.postType, 1),
    })),
  );

  const remainingTasks = [];
  for (const { config, first } of firstPages) {
    for (let page = 2; page <= first.lastPage; page += 1) {
      remainingTasks.push({ config, page });
    }
  }

  const remainingPages = await mapWithConcurrency(
    remainingTasks,
    concurrency,
    ({ config, page }) => fetchPageImpl(base, config.postType, page),
  );
  let remainingIndex = 0;
  const items = [];
  const totals = {};

  for (const { config, first } of firstPages) {
    const pages = [first];
    for (let page = 2; page <= first.lastPage; page += 1) {
      pages.push(remainingPages[remainingIndex]);
      remainingIndex += 1;
    }

    const unique = new Map();
    for (const result of pages) {
      for (const post of result.posts) {
        const item = normalizeMovieZonePost(config.postType, post, uploadsBase);
        if (item) unique.set(item.id, item);
      }
    }
    if (first.total > 0 && unique.size < Math.floor(first.total * 0.95)) {
      throw new Error(
        `Xuper catalog was incomplete for ${config.postType} (${unique.size}/${first.total}).`,
      );
    }
    totals[config.postType] = unique.size;
    items.push(...unique.values());
  }

  if (items.length === 0) throw new Error('Xuper catalog returned no usable titles.');
  return {
    schemaVersion: 1,
    generatedAt: new Date().toISOString(),
    source: 'MovieZone',
    totals,
    items,
  };
}

export async function syncXuperCatalog({
  output = process.env.XUPER_CATALOG_OUTPUT || 'assets/data/xuper_catalog.json',
  apiBase = process.env.XUPER_CATALOG_API_URL || DEFAULT_API_BASE,
} = {}) {
  const catalog = await buildXuperCatalog({ apiBase });
  const outputPath = resolve(REPOSITORY_ROOT, output);
  await mkdir(dirname(outputPath), { recursive: true });
  const temporaryPath = `${outputPath}.tmp`;
  await writeFile(temporaryPath, `${JSON.stringify(catalog)}\n`, 'utf8');
  await rename(temporaryPath, outputPath);
  const counts = Object.entries(catalog.totals)
    .map(([type, count]) => `${type}=${count}`)
    .join(' ');
  console.log(`[XuperCatalog] Synced ${catalog.items.length} metadata records (${counts}).`);
  return catalog;
}

const invokedPath = process.argv[1]
  ? pathToFileURL(resolve(process.argv[1])).href
  : '';
if (invokedPath === import.meta.url) {
  syncXuperCatalog().catch((error) => {
    console.error(`[XuperCatalog] ${error.message}`);
    process.exitCode = 1;
  });
}
