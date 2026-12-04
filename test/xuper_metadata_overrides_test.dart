import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:streamtv/models/channel.dart';
import 'package:streamtv/services/catalog_parser.dart';
import 'package:streamtv/services/xuper_moviezone_service.dart';

void main() {
  test(
    'Batman provider ID never becomes episode number; editorial values survive caching',
    () async {
      final client = MockClient(
        (req) async => http.Response(
          jsonEncode({
            'data': {
              'seasons': [1],
              'posts': [
                {
                  '_id': 103226,
                  'episode_number': 1,
                  'title': 'Batman: Episodio 1',
                  'runtime': '22',
                  'still_path': '/episode.jpg',
                },
              ],
            },
          }),
          200,
        ),
      );
      final original = await XuperMovieZoneService.fetchEpisodes(
        'xuper:tvshows:103224',
        client: client,
      );
      final episode = original.episodes.single;
      expect(episode.episodeNumberOr(9), 1);
      expect(episode.logo, 'https://image.tmdb.org/t/p/w500/episode.jpg');
      expect(episode.duration, '22 min');
      final edited = await XuperMovieZoneService.fetchEpisodes(
        'xuper:tvshows:103224',
        client: client,
        overrides: {
          'xuper:tvshows:103224': {
            'episodes': {
              'xuper:episode:103226': {
                'number': 2,
                'season': 3,
                'title': 'Corregido',
                'poster': '',
                'plot': 'Sinopsis corregida',
                'duration': '23 min',
              },
            },
          },
        },
      );
      final cached = Channel.fromJson(edited.episodes.single.toJson());
      expect(cached.episodeNumberOr(9), 2);
      expect(cached.group, 'T3');
      expect(cached.name, 'Corregido');
      expect(cached.plot, 'Sinopsis corregida');
      expect(cached.duration, '23 min');
      expect(cached.logo, '');
      expect(cached.tvgId, episode.tvgId);
      expect(cached.url, episode.url);
      expect(cached.copyWith(name: 'Otra').episodeNumber, 2);
      expect(
        Channel(
          name: 'Antiguo',
          url: episode.url,
          tvgId: episode.tvgId,
        ).episodeNumberOr(1),
        1,
      );
    },
  );

  test(
    'new snapshots preserve title corrections without changing playback identity',
    () {
      final payload = CatalogParser.parse(
        {
          'xuperOverrides': {
            'xuper:movies:42': {
              'title': {
                'title': 'Título corregido',
                'poster': 'https://img.test/fixed.jpg',
                'plot': 'Corregida',
                'genre': 'Acción, Drama',
                'duration': '90 min',
              },
            },
          },
        },
        xuperCatalog: {
          'items': [
            {
              'id': 'xuper:movies:42',
              'mediaType': 'movie',
              'title': 'Nuevo de la fuente',
              'poster': 'https://img.test/new.jpg',
            },
          ],
        },
      );
      final item = payload.xuperChannels.single;
      expect(item.name, 'Título corregido');
      expect(item.logo, 'https://img.test/fixed.jpg');
      expect(item.categories, ['Acción', 'Drama']);
      expect(item.duration, '90 min');
      expect(item.url, 'xuper://title/xuper%3Amovies%3A42');
    },
  );

  test('episode lists include later pages', () async {
    final client = MockClient((req) async {
      final page = int.parse(req.url.queryParameters['page']!);
      return http.Response(
        jsonEncode({
          'data': {
            'seasons': [1],
            'pagination': {'last_page': 2},
            'posts': [
              {
                '_id': 100 + page,
                'episode_number': page,
                'title': 'Episode $page',
              },
            ],
          },
        }),
        200,
      );
    });
    final data = await XuperMovieZoneService.fetchEpisodes(
      'xuper:tvshows:42',
      client: client,
    );
    expect(data.episodes.map((ep) => ep.episodeNumber), [1, 2]);
  });
}
