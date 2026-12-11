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

test('completes missing metadata for Xuper titles without replacing source data', async () => {
  const item={id:'xuper:movies:603',mediaType:'movie',title:'The Matrix',tmdbId:603,
    poster:'https://source.example/poster.jpg',synopsis:'',year:1999,genres:[],
    servers:[{url:'https://stream.example/movie'}]};
  const catalog={xuperOverrides:{[item.id]:{title:{backdrop:'Curated backdrop'}}}};
  const result=await autofill.completeXuperCatalog({items:[item],catalog,tmdbApi:async params=>{
    assert.match(params,/action=summary/);
    assert.match(params,/include_overview=true/);
    return {tmdbId:603,tmdbType:'movie',plot:'Verified synopsis',genres:['Science Fiction','Action'],
      duration:'136 min',poster:'https://image.tmdb.org/p/w500/poster.jpg',
      backdrop:'https://image.tmdb.org/p/w1280/backdrop.jpg'};
  }});
  const title=catalog.xuperOverrides[item.id].title;
  assert.equal(title.plot,'Verified synopsis');
  assert.equal(title.backdrop,'Curated backdrop');
  assert.equal(title.genre,'Science Fiction, Action');
  assert.equal(title.duration,'136 min');
  assert.equal(title.poster,undefined);
  assert.deepEqual(item.servers,[{url:'https://stream.example/movie'}]);
  assert.equal(result.changedItems,1);
  assert.equal(result.fieldsFilled,3);
  assert.deepEqual(result.unresolved,{});
});

test('Xuper matching strips a release-year suffix and requires one exact candidate', async () => {
  const item={id:'xuper:tvshows:7',mediaType:'series',title:'Example Show (2024)',year:2024};
  const catalog={};
  const calls=[];
  const result=await autofill.completeXuperCatalog({items:[item],catalog,tmdbApi:async params=>{
    calls.push(params);
    if(params.includes('action=search'))return {results:[
      {tmdbId:7,tmdbType:'tv',title:'Example Show',year:2024},
      {tmdbId:8,tmdbType:'tv',title:'Example Show',year:2023},
    ]};
    return {tmdbId:7,tmdbType:'tv',genres:['Drama'],plot:'Plot',year:2024,
      duration:'42 min',poster:'poster',backdrop:'backdrop'};
  }});
  assert.match(calls[0],/q=Example/);
  assert.match(calls[1],/id=7/);
  assert.equal(catalog.xuperOverrides[item.id].title.genre,'Drama');
  assert.equal(result.changedItems,1);
});

test('Xuper retries an unmatched localized title using its original title', async () => {
  const item={id:'xuper:movies:9',mediaType:'movie',title:'La celebración macabra (2024)',
    originalTitle:'Founders Day',year:2024};
  const catalog={};const searches=[];
  const result=await autofill.completeXuperCatalog({items:[item],catalog,tmdbApi:async params=>{
    if(params.includes('action=search')){
      searches.push(decodeURIComponent(params.match(/q=([^&]+)/)[1]));
      if(searches.length===1)return {results:[]};
      return {results:[{tmdbId:9,tmdbType:'movie',title:'Founders Day',originalTitle:'Founders Day',year:2024}]};
    }
    return {tmdbId:9,tmdbType:'movie',genres:['Horror'],plot:'Synopsis',year:2024,
      duration:'107 min',poster:'poster',backdrop:'backdrop'};
  }});
  assert.deepEqual(searches,['La celebración macabra','Founders Day']);
  assert.equal(catalog.xuperOverrides[item.id].title.genre,'Horror');
  assert.equal(result.changedItems,1);
});

test('Xuper falls back to exact search when the provider TMDB id is stale', async () => {
  const item={id:'xuper:movies:10',mediaType:'movie',title:'Known movie',tmdbId:999,year:2024};
  const catalog={};let summaryCalls=0;
  const result=await autofill.completeXuperCatalog({items:[item],catalog,tmdbApi:async params=>{
    if(params.includes('action=search'))return {results:[{tmdbId:100,tmdbType:'movie',title:'Known movie',year:2024}]};
    summaryCalls++;
    if(params.includes('id=999'))throw new Error('tmdb_not_found');
    return {tmdbId:100,tmdbType:'movie',genres:['Drama'],plot:'Synopsis',year:2024,
      duration:'95 min',poster:'poster',backdrop:'backdrop'};
  }});
  assert.equal(summaryCalls,2);
  assert.equal(catalog.xuperOverrides[item.id].title.genre,'Drama');
  assert.equal(result.changedItems,1);
});

test('Xuper skips live entries and avoids repeating unresolved lookups during cooldown', async () => {
  const now=1_800_000_000_000;
  const item={id:'xuper:movies:8',mediaType:'movie',title:'Missing title'};
  const live={id:'xuper:live:1',mediaType:'live',title:'Live channel'};
  const catalog={};let calls=0;
  const search=async()=>{calls++;return {results:[
    {tmdbId:1,tmdbType:'movie',title:'Missing title',year:2020},
    {tmdbId:2,tmdbType:'movie',title:'Missing title',year:2020},
  ]};};
  const first=await autofill.completeXuperCatalog({items:[item,live],catalog,tmdbApi:search,now:()=>now});
  assert.equal(first.skippedLive,1);
  assert.equal(first.unresolved.ambiguous_match,1);
  assert.equal(calls,1);
  const second=await autofill.completeXuperCatalog({items:[item,live],catalog,tmdbApi:search,now:()=>now+1000});
  assert.equal(second.skippedCooldown,1);
  assert.equal(calls,1);
});
