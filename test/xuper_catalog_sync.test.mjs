import test from 'node:test';
import assert from 'node:assert/strict';

import {
  buildXuperCatalog,
  normalizeMovieZonePost,
  resolveImageUrl,
} from '../scripts/sync_xuper_catalog.mjs';

test('normalizes Xuper metadata without exposing taxonomy IDs as genres', () => {
  const item = normalizeMovieZonePost('animes', {
    _id: 42,
    type: 'animes',
    title: 'Tokyo Story (2026)',
    original_title: 'Tokyo Story',
    release_date: '2026-10-14',
    overview: 'A short synopsis.',
    rating: 8.2,
    runtime: '24.0',
    genres: [33, { id: 2 }, { name: 'Acción' }, { slug: 'drama' }],
    images: [{ poster: '/2026/poster.jpg', backdrop: '/2026/backdrop.jpg' }],
  });

  assert.equal(item.id, 'xuper:animes:42');
  assert.equal(item.mediaType, 'series');
  assert.equal(item.category, 'anime');
  assert.equal(item.year, '2026');
  assert.equal(item.duration, '24 min');
  assert.equal(item.synopsis, 'A short synopsis.');
  assert.deepEqual(item.genres, ['Anime', 'Acción', 'drama']);
  assert.equal(item.poster, 'https://lamovie.org/wp-content/uploads/2026/poster.jpg');
  assert.equal(item.backdrop, 'https://lamovie.org/wp-content/uploads/2026/backdrop.jpg');
  assert.equal('servers' in item, false);
  assert.equal('url' in item, false);
});

test('uses the poster as backdrop when the upstream record has no backdrop', () => {
  const item = normalizeMovieZonePost('movies', {
    _id: 'movie-7',
    title: 'Movie Seven',
    images: { poster: 'https://images.test/poster.jpg' },
  });

  assert.equal(item.year, '');
  assert.equal(item.backdrop, item.poster);
  assert.deepEqual(item.genres, []);
});

test('resolves absolute upload paths without duplicating the uploads prefix', () => {
  assert.equal(
    resolveImageUrl('/wp-content/uploads/poster.jpg'),
    'https://lamovie.org/wp-content/uploads/poster.jpg',
  );
});

test('downloads every page for each supported catalog type with bounded concurrency', async () => {
  const calls = [];
  const catalog = await buildXuperCatalog({
    concurrency: 2,
    fetchPageImpl: async (_base, postType, page) => {
      calls.push(`${postType}:${page}`);
      return {
        lastPage: 2,
        total: 2,
        posts: [{ _id: `${postType}-${page}`, title: `${postType} ${page}` }],
      };
    },
  });

  assert.equal(catalog.items.length, 8);
  assert.deepEqual(catalog.totals, {
    movies: 2,
    tvshows: 2,
    animes: 2,
    novels: 2,
  });
  assert.equal(calls.length, 8);
  assert.ok(calls.includes('movies:2'));
  assert.ok(calls.includes('animes:2'));
});
