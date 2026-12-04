import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:streamtv/models/channel.dart';
import 'package:streamtv/services/catalog_parser.dart';

void main() {
  group('CatalogParser', () {
    test('el catálogo publicado conserva todas las series y episodios', () {
      final raw = jsonDecode(File('catalog.json').readAsStringSync());
      final payload = CatalogParser.parse(raw);
      final declared = (raw as Map<String, dynamic>)['series'] as List<dynamic>;
      expect(payload.series.length, declared.length);
      expect(payload.series, isNotEmpty);
      expect(
        payload.series.every((item) => item.episodes?.isNotEmpty == true),
        isTrue,
      );
      expect(
        payload.series
            .expand((item) => item.episodes ?? const <Channel>[])
            .every(
              (episode) =>
                  episode.servers.isNotEmpty &&
                  episode.type == MediaType.series,
            ),
        isTrue,
      );
    });

    test('maps the rich admin catalog', () {
      final payload = CatalogParser.parse({
        'version': 1,
        'movies': [
          {
            'id': 'movie-1',
            'title': 'Movie One',
            'poster': 'https://img.test/poster.jpg',
            'backdrop': 'https://img.test/backdrop.jpg',
            'year': 2026,
            'rating': 8.4,
            'duration': '120 min',
            'genre': 'Drama',
            'plot': 'Plot',
            'cast': 'Actor One',
            'director': 'Director One',
            'writer': 'Writer One',
            'releaseDate': '2026-05-17',
            'categories': ['estrenos', 'drama'],
            'featured': true,
            'servers': [
              {
                'name': 'Servidor 1',
                'url': 'https://video.test/one.m3u8',
                'language': 'Español',
              },
              {
                'name': 'Servidor 2',
                'url': 'https://video.test/two.m3u8',
                'language': 'Inglés',
              },
            ],
          },
        ],
        'series': [
          {
            'id': 'series-1',
            'title': 'Series One',
            'poster': 'https://img.test/series.jpg',
            'plot': 'Series plot',
            'writer': 'Series Writer',
            'releaseDate': '2024-11-01',
            'seasons': [
              {
                'number': 2,
                'episodes': [
                  {
                    'number': 3,
                    'title': 'Episode Three',
                    'servers': [
                      {
                        'name': 'Servidor 1',
                        'url': 'https://video.test/s02e03.m3u8',
                        'language': 'Español',
                      },
                      {
                        'name': 'Servidor 2',
                        'url': 'https://backup.test/s02e03.m3u8',
                        'language': 'Inglés',
                      },
                    ],
                  },
                ],
              },
            ],
          },
        ],
        'liveChannels': [
          {
            'name': 'Live One',
            'logo': 'https://img.test/live.png',
            'group': 'News',
            'url': 'https://video.test/live.m3u8',
            'userAgent': 'HourTV Test',
          },
        ],
        'sources': [
          {
            'name': 'Movies M3U',
            'url': 'https://list.test/movies.m3u',
            'type': 'movie',
          },
        ],
      });

      expect(payload.channels, hasLength(2));
      final movie = payload.channels.first;
      expect(movie.type, MediaType.movie);
      expect(movie.url, 'https://video.test/one.m3u8');
      expect(movie.servers, hasLength(2));
      expect(movie.categories, ['estrenos', 'drama']);
      expect(movie.isFeatured, isTrue);
      expect(movie.year, '2026');
      expect(movie.rating, '8.4');
      expect(movie.writer, 'Writer One');
      expect(movie.releaseDate, '2026-05-17');
      expect(movie.servers.first.language, 'Español');

      final live = payload.channels.last;
      expect(live.type, MediaType.live);
      expect(live.userAgent, 'HourTV Test');

      expect(payload.series, hasLength(1));
      final series = payload.series.single;
      expect(series.episodes, hasLength(1));
      expect(series.episodes!.single.group, 'T2');
      expect(series.episodes!.single.type, MediaType.series);
      expect(series.episodes!.single.servers, hasLength(2));
      expect(series.writer, 'Series Writer');
      expect(series.releaseDate, '2024-11-01');
      expect(series.episodes!.single.servers.last.language, 'Inglés');
      expect(payload.lists.single.mediaType, 'movie');
    });

    test('maps Xuper metadata into browseable titles without stream URLs', () {
      final payload = CatalogParser.parse(
        const {'version': 1},
        xuperCatalog: {
          'schemaVersion': 1,
          'items': [
            {
              'id': 'xuper:animes:42',
              'mediaType': 'series',
              'category': 'anime',
              'title': 'Tokyo Story',
              'year': '2026',
              'rating': '8.2',
              'duration': '24 min',
              'synopsis': 'A short synopsis.',
              'genres': [
                'Anime',
                33,
                {'id': 1, 'name': 'Acción'},
              ],
              'poster': 'https://images.test/poster.jpg',
              'backdrop': 'https://images.test/backdrop.jpg',
            },
          ],
        },
      );

      expect(payload.channels, isEmpty);
      expect(payload.xuperChannels, hasLength(1));
      final item = payload.xuperChannels.single;
      expect(item.type, MediaType.series);
      expect(item.url, 'xuper://title/xuper%3Aanimes%3A42');
      expect(item.name, 'Tokyo Story');
      expect(item.year, '2026');
      expect(item.genre, 'Anime, Acción');
      expect(item.plot, 'A short synopsis.');
      expect(item.logo, 'https://images.test/poster.jpg');
      expect(item.backdrop, 'https://images.test/backdrop.jpg');
      expect(item.servers, hasLength(1));
      expect(item.servers.first.name, 'MovieZone');
      expect(item.isDriftCatalog, isFalse);
      expect(payload.series, isEmpty);
    });

    test('keeps the legacy flat source format', () {
      final payload = CatalogParser.parse([
        {
          'name': 'Legacy movies',
          'url': 'https://list.test/legacy.m3u',
          'type': 'movie',
          'userAgent': 'Legacy UA',
        },
        {'name': 'Guide', 'url': 'https://list.test/guide.xml', 'type': 'epg'},
      ]);

      expect(payload.channels, isEmpty);
      expect(payload.series, isEmpty);
      expect(payload.lists, hasLength(1));
      expect(payload.lists.single.mediaType, 'movie');
      expect(payload.lists.single.userAgent, 'Legacy UA');
      expect(payload.epgUrls, ['https://list.test/guide.xml']);
    });

    test('excludes legacy VOD when parsing a bundled fallback', () {
      final payload = CatalogParser.parse({
        'movies': [
          {
            'id': 'prototype-movie',
            'title': 'Prototype movie',
            'servers': [
              {'url': 'https://video.test/prototype.mp4'},
            ],
          },
        ],
        'series': [
          {'id': 'prototype-series', 'title': 'Prototype series'},
        ],
        'liveChannels': [
          {'name': 'Live', 'url': 'https://tv.test/live.m3u8'},
        ],
        'sources': [
          {
            'name': 'Old movies',
            'url': 'https://list.test/movies.m3u',
            'type': 'movie',
          },
          {
            'name': 'Linear channels',
            'url': 'https://list.test/live.m3u',
            'type': 'live',
          },
          {
            'name': 'Guide',
            'url': 'https://list.test/guide.xml',
            'type': 'epg',
          },
        ],
      }, includeVod: false);

      expect(payload.channels, hasLength(1));
      expect(payload.channels.single.type, MediaType.live);
      expect(payload.series, isEmpty);
      expect(payload.lists, hasLength(1));
      expect(payload.lists.single.name, 'Linear channels');
      expect(payload.lists.single.mediaType, isNull);
      expect(payload.epgUrls, ['https://list.test/guide.xml']);
    });

    test('persists alternate servers in Channel JSON', () {
      final channel = Channel(
        name: 'Movie',
        url: 'https://video.test/one.m3u8',
        forcedType: 'movie',
        categories: const ['featured'],
        isFeatured: true,
        writer: 'Writer',
        releaseDate: '2025-03-04',
        servers: const [
          ChannelServer(
            name: 'Servidor 1',
            url: 'https://video.test/one.m3u8',
            language: 'Español',
          ),
          ChannelServer(
            name: 'Servidor 2',
            url: 'https://video.test/two.m3u8',
            language: 'Inglés',
          ),
        ],
      );

      final restored = Channel.fromJson(channel.toJson());
      expect(restored.servers, hasLength(2));
      expect(restored.servers.last.url, 'https://video.test/two.m3u8');
      expect(restored.servers.last.language, 'Inglés');
      expect(restored.writer, 'Writer');
      expect(restored.releaseDate, '2025-03-04');
      expect(restored.categories, ['featured']);
      expect(restored.isFeatured, isTrue);
    });

    test(
      'preserva identidad, salud y reemplazos de servidores del catálogo',
      () {
        final payload = CatalogParser.parse({
          'movies': [
            {
              'id': 'movie-health',
              'title': 'Movie Health',
              'servers': [
                {
                  'id': '550e8400-e29b-41d4-a716-446655440000',
                  'name': 'Servidor saludable',
                  'url': 'https://video.test/health.m3u8',
                  'health': {
                    'status': 'degraded',
                    'consecutiveFailures': 2,
                    'httpCode': 503,
                  },
                  'replacementForId': 'old-source',
                  'replacedById': 'new-source',
                },
              ],
            },
          ],
        });

        final server = payload.channels.single.servers.single;
        expect(server.id, '550e8400-e29b-41d4-a716-446655440000');
        expect(server.health?.status, 'degraded');
        expect(server.health?.consecutiveFailures, 2);
        expect(server.replacementForId, 'old-source');
        expect(server.replacedById, 'new-source');
      },
    );
  });
}
