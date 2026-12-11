'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const autofill = require('./catalog-autofill');

const completeDetail = overrides => ({
  tmdbId: 41, tmdbType: 'movie', title: 'New title', originalTitle: 'Original title',
  plot: 'Synopsis', cast: 'Actor', director: 'Director', writer: 'Writer',
  releaseDate: '2020-04-03', year: 2020, genres: ['Drama'], rating: 7.4,
  duration: '90 min', poster: 'https://image.tmdb.org/p/t/p/w500/poster.jpg',
  backdrop: 'https://image.tmdb.org/p/t/p/w1280/backdrop.jpg',
  castPhotos: {Actor:'https://image.tmdb.org/p/t/p/w185/actor.jpg'},
  genreIds: [18], originCountry: ['US'], originalLanguage: 'en', ...overrides
});

test('automatically fills blank movie metadata while preserving curated fields and sources', async () => {
  const servers = [{url:'https://stream.example/watch'}];
  const movie = {id:'local-1', title:'My title', tmdbId:41, tmdbType:'movie', plot:'Curated synopsis',
    poster:'', backdrop:'', categories:[], servers};
  let detailCalls = 0;
  const result = await autofill.completeCatalog({catalog:{movies:[movie],series:[]}, tmdbApi:async params => {
    assert.match(params, /action=detail/); detailCalls++; return completeDetail();
  }, classify:()=>['drama']});
  assert.equal(detailCalls, 1);
  assert.equal(movie.title, 'My title');
  assert.equal(movie.plot, 'Curated synopsis');
  assert.equal(movie.poster, 'https://image.tmdb.org/p/t/p/w500/poster.jpg');
  assert.equal(movie.backdrop, 'https://image.tmdb.org/p/t/p/w1280/backdrop.jpg');
  assert.equal(movie.genre, 'Drama');
  assert.deepEqual(movie.categories, ['drama']);
  assert.deepEqual(movie.servers, servers);
  assert.equal(result.changedItems, 1);
  assert.deepEqual(result.unresolved, []);
});

test('uses only a unique exact title and year when an item has no TMDB id', async () => {
  const movie = {title:'The Same', year:2021};
  const result = await autofill.completeCatalog({catalog:{movies:[movie],series:[]}, tmdbApi:async params => {
    if(params.includes('action=search')) return {results:[
      {tmdbId:5,tmdbType:'tv',title:'The Same',year:2021},
      {tmdbId:6,tmdbType:'movie',title:'The Same',year:2021}
    ]};
    return completeDetail({tmdbId:6,year:2021});
  }});
  assert.equal(movie.tmdbId, 6);
  assert.equal(movie.tmdbType, 'movie');
  assert.equal(result.changedItems, 1);
});

test('does not choose ambiguous exact search matches', async () => {
  const movie = {title:'The Same', year:2021};
  const result = await autofill.completeCatalog({catalog:{movies:[movie],series:[]}, tmdbApi:async () => ({results:[
    {tmdbId:6,tmdbType:'movie',title:'The Same',year:2021},
    {tmdbId:7,tmdbType:'movie',title:'The Same',year:2021}
  ]})});
  assert.equal(movie.tmdbId, undefined);
  assert.equal(result.unresolved[0].reason, 'ambiguous_match');
});

test('fills episode title, synopsis, runtime, and still by episode number', async () => {
  const show = {title:'Show', tmdbId:8, tmdbType:'tv', plot:'Show synopsis', cast:'Actor', director:'Director',
    writer:'Writer', releaseDate:'2020-01-01', year:2020, genre:'Drama', rating:7, duration:'40 min',
    poster:'https://image.tmdb.org/p/t/p/w500/show.jpg', backdrop:'https://image.tmdb.org/p/t/p/w1280/show.jpg',
    castPhotos:{Actor:'https://image.tmdb.org/p/t/p/w185/actor.jpg'}, categories:['drama'],
    seasons:[{number:1,episodes:[{number:2,servers:[{url:'https://stream.example/episode'}]}]}]};
  const result = await autofill.completeCatalog({catalog:{movies:[],series:[show]}, tmdbApi:async params => {
    if(params.includes('action=detail')) return completeDetail({tmdbId:8,tmdbType:'tv'});
    return {seasonNumber:1,episodes:[{number:2,title:'Episode two',plot:'Episode synopsis',duration:'42 min',poster:'https://image.tmdb.org/p/t/p/w300/still.jpg'}]};
  }});
  const episode=show.seasons[0].episodes[0];
  assert.equal(episode.title,'Episode two');
  assert.equal(episode.plot,'Episode synopsis');
  assert.equal(episode.duration,'42 min');
  assert.equal(episode.poster,'https://image.tmdb.org/p/t/p/w300/still.jpg');
  assert.equal(episode.servers[0].url,'https://stream.example/episode');
  assert.equal(result.episodesUpdated,1);
  assert.equal(result.unresolvedEpisodes,0);
});

test('reports remaining fields when TMDB has no synopsis', async () => {
  const movie={title:'No synopsis',tmdbId:10,tmdbType:'movie'};
  const result=await autofill.completeCatalog({catalog:{movies:[movie],series:[]},tmdbApi:async()=>completeDetail({tmdbId:10,plot:''})});
  assert.equal(result.unresolved.length,1);
  assert.equal(result.unresolved[0].reason,'incomplete_tmdb_data');
});
