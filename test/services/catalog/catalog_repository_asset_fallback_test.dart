import 'package:flutter_test/flutter_test.dart';
import 'package:streamtv/models/channel.dart';
import 'package:streamtv/services/catalog/catalog_repository.dart';
import 'package:streamtv/database/catalog_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'cold startup imports bundled Xuper into the actual app repository',
    () async {
      final db = CatalogDatabase.inMemory();
      final repo = CatalogRepository(
        dao: db.catalogDao,
        fallbackPayloadLoader: CatalogRepository.loadAssetSources,
      );
      addTearDown(() async {
        repo.dispose();
        CatalogRepository.setInstanceForTesting(null);
        await db.close();
      });
      expect(await repo.initialize(), CatalogRepositoryStatus.offlineReady);
      expect(await repo.countMovies(), greaterThan(1000));
      expect(await repo.countSeries(), greaterThan(100));
      final movies = await repo.getTitlesPage(mediaType: 'movie');
      final movie = await repo.hydrateChannel(movies.first.id);
      expect(movie!.url, anyOf(startsWith('xuper://title/'), startsWith('https://openplayer.sbs/e/movie/')));
      expect(movie.logo, isNotEmpty);
      final series = await repo.getTitlesPage(mediaType: 'series');
      final show = await repo.hydrateSeries(series.first.id);
      expect(show!.seriesId, series.first.id);
      expect(show.cover, isNotEmpty);
    },
  );
  test('bundled fallback never imports prototype movies or series', () async {
    final payload = await CatalogRepository.loadAssetSources();

    expect(payload.series, isEmpty);
    expect(
      payload.channels.where((channel) => channel.type != MediaType.live),
      isEmpty,
    );
    expect(
      payload.lists.where(
        (list) => list.mediaType == 'movie' || list.mediaType == 'series',
      ),
      isEmpty,
    );
  });
}
