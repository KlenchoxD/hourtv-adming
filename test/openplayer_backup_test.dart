import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:streamtv/models/channel.dart';
import 'package:streamtv/services/openplayer_service.dart';
import 'package:streamtv/services/provider_channel_merge.dart';
import 'package:streamtv/services/catalog_parser.dart';
import 'package:streamtv/services/playback_source_fallback.dart';
import 'package:streamtv/new_ui/openplayer_embed_view.dart';
import 'package:streamtv/database/catalog_database.dart';
import 'package:streamtv/services/catalog/catalog_repository.dart';

void main() {
  test(
    'existing installs index new provider titles without deleting local data',
    () async {
      final db = CatalogDatabase.inMemory();
      final repo = CatalogRepository(
        dao: db.catalogDao,
        fallbackPayloadLoader: () async => CatalogParser.parse(
          {},
          xuperCatalog: {
            'items': [
              {
                'id': 'openplayer:movie:1',
                'title': 'New movie',
                'mediaType': 'movie',
                'url': 'https://openplayer.sbs/e/movie/1',
                'servers': [
                  {
                    'name': 'OpenPlayer',
                    'url': 'https://openplayer.sbs/e/movie/1',
                  },
                ],
              },
            ],
          },
        ),
      );
      addTearDown(() async {
        repo.dispose();
        CatalogRepository.setInstanceForTesting(null);
        await db.close();
      });
      await repo.populateFromPayload(
        CatalogParser.parse({
          'movies': [
            {
              'id': 'manual',
              'title': 'Manual movie',
              'servers': [
                {'url': 'https://my.test/movie.mp4'},
              ],
            },
          ],
        }),
      );
      await repo.migrateProviderCatalog();
      expect(await repo.countMovies(), 2);
      expect(
        (await repo.hydrateChannel('manual'))!.url,
        'https://my.test/movie.mp4',
      );
      expect(
        (await repo.hydrateChannel('openplayer:movie:1'))!.url,
        'https://openplayer.sbs/e/movie/1',
      );
      await repo.migrateProviderCatalog();
      expect(await repo.countMovies(), 2);
    },
  );
  test('existing movie retains identity and first server; backup is next', () {
    final old = Channel(
      name: 'Madagascar 3',
      url: 'https://primary.test/movie.mp4',
      year: '2012',
      forcedType: 'movie',
      tvgId: 'my-movie',
    );
    final incoming = Channel(
      name: 'Madagascar 3 (2012)',
      url: 'xuper://title/xuper%3Amovies%3A4',
      year: '2012',
      forcedType: 'movie',
      servers: [
        ChannelServer(
          name: 'OpenPlayer',
          url: 'https://openplayer.sbs/e/movie/80321',
        ),
      ],
    );
    final merged = ProviderChannelMerge.merge([old], [incoming]);
    expect(merged, hasLength(1));
    expect(merged.single.tvgId, 'my-movie');
    expect(merged.single.url, old.url);
    final plan = PlaybackSourcePlan.forChannel(merged.single);
    expect(plan.current, old.url);
    expect(plan.advance(), incoming.url);
    expect(
      plan.acceptsFailure(
        'https://resolved.test/video.m3u8',
        resolvedActiveUrl: 'https://resolved.test/video.m3u8',
      ),
      isTrue,
    );
    expect(plan.advance(), 'https://openplayer.sbs/e/movie/80321');
  });
  test('remakes and ambiguous matches never get another titles stream', () {
    final a = Channel(
      name: 'The thing',
      year: '1982',
      url: 'https://a.test',
      forcedType: 'movie',
    );
    final b = Channel(
      name: 'The thing',
      year: '2011',
      url: 'https://b.test',
      forcedType: 'movie',
    );
    expect(ProviderChannelMerge.merge([a], [b]), hasLength(2));
  });
  test('TV channel backup merges by exact normalized channel name', () {
    final main = Channel(name: 'ESPN 1', url: 'https://primary.test/live.m3u8');
    final backup = Channel(
      name: 'ESPN 1',
      url: 'https://openplayer.sbs/e/channel/q5z44okw7m',
      servers: [
        ChannelServer(
          name: 'OpenPlayer',
          url: 'https://openplayer.sbs/e/channel/q5z44okw7m',
        ),
      ],
    );
    final result = ProviderChannelMerge.coalesceLive([main, backup]);
    expect(result, hasLength(1));
    expect(result.single.url, main.url);
    expect(result.single.servers, hasLength(1));
  });
  test(
    'provider catalog parses movies, anime and live with real embed sources',
    () {
      final payload = CatalogParser.parse(
        {},
        xuperCatalog: {
          'items': [
            {
              'id': 'openplayer:movie:1',
              'title': 'Movie',
              'mediaType': 'movie',
              'url': 'https://openplayer.sbs/e/movie/1',
              'servers': [
                {
                  'name': 'OpenPlayer',
                  'url': 'https://openplayer.sbs/e/movie/1',
                },
              ],
            },
            {
              'id': 'openplayer:anime:2',
              'title': 'Anime',
              'category': 'anime',
              'mediaType': 'series',
              'url': 'openplayer://series/anime/2',
            },
            {
              'id': 'openplayer:channel:3',
              'title': 'ESPN',
              'mediaType': 'live',
              'url': 'https://openplayer.sbs/e/channel/3',
            },
          ],
        },
      );
      expect(payload.xuperChannels, hasLength(2));
      expect(payload.channels.single.type, MediaType.live);
      expect(
        payload.xuperChannels.first.url,
        'https://openplayer.sbs/e/movie/1',
      );
    },
  );
  test(
    'series API validates episode identity and attaches only same season and episode',
    () async {
      final client = MockClient(
        (req) async => http.Response(
          jsonEncode({
            'id': '39351',
            'episodes': [
              {
                'season': 1,
                'episode': 1,
                'name': 'Uno',
                'embed': 'https://openplayer.sbs/e/tv/39351/1/1',
              },
              {
                'season': 2,
                'episode': 1,
                'name': 'Otro',
                'embed': 'https://openplayer.sbs/e/tv/39351/2/1',
              },
              {'season': 1, 'episode': 2, 'embed': 'https://evil.test/video'},
              {
                'season': 1,
                'episode': 3,
                'embed': 'https://openplayer.sbs/e/tv/99999/1/3',
              },
            ],
          }),
          200,
        ),
      );
      final backup = await OpenPlayerService.episodes(
        'openplayer://series/tv/39351',
        client: client,
      );
      expect(backup, hasLength(2));
      final main = Channel(
        name: 'My episode',
        url: 'xuper://episode',
        forcedType: 'series',
        group: 'T1',
        episodeNumber: 1,
        tvgId: 'xuper:episode:103226',
      );
      final result = OpenPlayerService.attachEpisodes([main], backup).single;
      expect(result.url, main.url);
      expect(result.tvgId, main.tvgId);
      expect(
        result.servers.single.url,
        'https://openplayer.sbs/e/tv/39351/1/1',
      );
    },
  );
  test(
    'official player is embedded in iframe and rejects foreign embed URLs',
    () {
      expect(
        OpenPlayerEmbedView.document('https://openplayer.sbs/e/movie/80321'),
        contains('<iframe src="https://openplayer.sbs/e/movie/80321"'),
      );
      expect(
        () => OpenPlayerEmbedView.document('https://evil.test/e/movie/1'),
        throwsFormatException,
      );
      expect(
        OpenPlayerService.isEmbed('https://openplayer.sbs@evil.test/e/movie/1'),
        isFalse,
      );
    },
  );
}
