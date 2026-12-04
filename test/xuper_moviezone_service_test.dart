import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../lib/services/embed_resolver.dart';
import '../lib/services/xuper_moviezone_service.dart';

void main() {
  test(
    'resolves a title through MovieZone player and a direct embed stream',
    () async {
      final client = MockClient((request) async {
        expect(request.url.host, 'lamovie.org');
        expect(request.url.path, '/wp-api/v1/player');
        expect(request.url.queryParameters, {'postId': '104073', 'demo': '0'});
        expect(request.headers['Referer'], 'https://lamovie.org/');
        return http.Response(
          jsonEncode({
            'data': {
              'embeds': [
                {'url': 'https://embed.test/watch/abc'},
              ],
            },
          }),
          200,
        );
      });
      Map<String, String>? passedHeaders;
      final resolved = await XuperMovieZoneService.resolveContentId(
        'xuper:movies:104073',
        client: client,
        embedResolver:
            (url, {client, request, requestHeaders = const {}}) async {
              expect(url, 'https://embed.test/watch/abc');
              passedHeaders = requestHeaders;
              return const EmbedResolution(
                stream: ResolvedStream('https://cdn.test/movie/master.m3u8', {
                  'Referer': 'https://embed.test/',
                }),
              );
            },
      );

      expect(resolved.url, 'https://cdn.test/movie/master.m3u8');
      expect(passedHeaders, {'Referer': 'https://lamovie.org/'});
    },
  );

  test('loads every season as normal episode channels', () async {
    final client = MockClient((request) async {
      final season = request.url.queryParameters['season'];
      expect(request.url.path, '/wp-api/v1/single/episodes/list');
      expect(request.url.queryParameters['_id'], 'show-42');
      return http.Response(
        jsonEncode({
          'data': {
            'seasons': [1, 2],
            'posts': [
              {
                '_id': 'episode-$season',
                'title': 'Episode $season',
                'episode_number': 1,
                'runtime': 24,
                'images': {'still': '/episode-$season.jpg'},
              },
            ],
          },
        }),
        200,
      );
    });

    final catalog = await XuperMovieZoneService.fetchEpisodes(
      'xuper:animes:show-42',
      client: client,
    );

    expect(catalog.seasons, [1, 2]);
    expect(catalog.episodes, hasLength(2));
    expect(catalog.episodes.map((episode) => episode.group), ['T1', 'T2']);
    expect(
      catalog.episodes.first.url,
      'xuper://title/xuper%3Aepisode%3Aepisode-1',
    );
    expect(
      catalog.episodes.first.logo,
      'https://lamovie.org/wp-content/uploads/episode-1.jpg',
    );
  });

  test('rejects non-Xuper URLs and invalid content IDs', () async {
    expect(
      XuperMovieZoneService.contentIdFromInternalUrl(
        'https://lamovie.org/player?id=104073',
      ),
      isNull,
    );
    expect(
      () => XuperMovieZoneService.resolveContentId('xuper:movies:'),
      throwsA(isA<XuperPlaybackException>()),
    );
  });

  test('rejects API responses redirected outside MovieZone', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'data': {'embeds': []},
        }),
        200,
        request: http.Request('GET', Uri.parse('https://other.example/')),
      );
    });

    await expectLater(
      XuperMovieZoneService.fetchEpisodes(
        'xuper:animes:show-42',
        client: client,
      ),
      throwsA(
        isA<XuperPlaybackException>().having(
          (error) => error.message,
          'message',
          contains('redirigió'),
        ),
      ),
    );
  });
}
