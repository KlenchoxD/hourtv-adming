'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { createAnimeEpisodeArtwork } = require('./lib/anime-tmdb-artwork');

const manual = 'https://images.example/owned.jpg';
const episode = (number) => ({number, url: 'https://example.test/watch/' + number});
const anime = {success: true, data: {title: 'Black Clover', url: 'https://example.test/black-clover',
  startDate: '2017-10-03', episodes: [episode(1), {...episode(2), still: manual}, episode(171)]}};
const season = { season_number: 1, episodes: [
  {episode_number: 1, still_path: '/first.jpg'}, {episode_number: 2, still_path: '/second.jpg'},
] };

test('verified link fills matching episodes, preserves custom stills and skips extras', async () => {
  let requests = 0;
  const enrich = createAnimeEpisodeArtwork({env: {TMDB_KEY: 'test'}, fetchImpl: async (raw) => {
    const url = new URL(raw);
    assert.equal(url.pathname, '/3/tv/73223/season/1');
    requests++;
    return Response.json(season);
  }});
  const link = {tmdbId: 73223, tmdbSeason: 1};
  const result = await enrich(anime, link);
  assert.deepEqual(result.data.episodes, [
    {...episode(1), still: 'https://image.tmdb.org/t/p/w300/first.jpg'},
    {...episode(2), still: manual},
    episode(171),
  ]);
  await enrich(anime, link);
  assert.equal(requests, 1);
  assert.equal(anime.data.episodes[0].still, undefined);
});

test('an unlinked title is matched by original name and year, but only with a single season', async () => {
  for (const seasons of [1, 2]) {
    const enrich = createAnimeEpisodeArtwork({env: {TMDB_KEY: 'test'}, fetchImpl: async (raw) => {
      const {pathname} = new URL(raw);
      if (pathname === '/3/search/tv') return Response.json({total_pages: 1, results: [
        {id: 73223, name: 'Trébol negro', original_name: 'Black Clover', first_air_date: '2017-10-03'},
      ]});
      if (pathname === '/3/tv/73223') return Response.json({number_of_seasons: seasons});
      return Response.json(season);
    }});
    const result = await enrich(anime);
    assert.equal(Boolean(result.data.episodes[0].still), seasons === 1);
  }
});

test('TMDB outage returns the original Anime1v response', async () => {
  const enrich = createAnimeEpisodeArtwork({env: {TMDB_KEY: 'test'}, fetchImpl: async () => {
    throw new Error('unavailable');
  }});
  assert.equal(await enrich(anime, {tmdbId: 73223, tmdbSeason: 1}), anime);
});

test('Anime1v retries with the English alias when the display name has no results', async () => {
  const titles = [];
  const translated = {...anime, data: {...anime.data, title: 'Trébol oscuro', originalTitle: 'Black Clover'}};
  const enrich = createAnimeEpisodeArtwork({env: {TMDB_KEY: 'test'}, fetchImpl: async (raw) => {
    const url = new URL(raw);
    if (url.pathname === '/3/search/tv') {
      const title = url.searchParams.get('query');
      titles.push(title);
      return Response.json(title === 'Black Clover'
        ? {total_pages: 1, results: [{id: 73223, name: 'Black Clover', first_air_date: '2017-10-03'}]}
        : {total_pages: 0, results: []});
    }
    if (url.pathname === '/3/tv/73223') return Response.json({number_of_seasons: 1});
    return Response.json(season);
  }});
  const result = await enrich(translated);
  assert.deepEqual(titles, ['Trébol oscuro', 'Black Clover']);
  assert.equal(result.data.episodes[0].still, 'https://image.tmdb.org/t/p/w300/first.jpg');
});
