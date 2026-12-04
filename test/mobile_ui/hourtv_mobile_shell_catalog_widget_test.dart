import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streamtv/database/catalog_database.dart';
import 'package:streamtv/database/daos/catalog_dao.dart';
import 'package:streamtv/mobile_ui/hourtv_mobile_shell.dart';
import 'package:streamtv/models/channel.dart';
import 'package:streamtv/services/catalog/catalog_dtos.dart';
import 'package:streamtv/services/catalog/catalog_repository.dart';
import 'package:streamtv/services/catalog/catalog_sync_engine.dart';
import 'package:streamtv/services/catalog_parser.dart';
import 'package:streamtv/services/catalog/supabase_catalog_gateway.dart';
import 'package:streamtv/new_ui/hourtv_detail_page.dart';
import 'package:streamtv/new_ui/hourtv_player_screen.dart';
import 'package:streamtv/services/content_store.dart';
import 'package:streamtv/services/storage_service.dart';
import 'package:streamtv/services/catalog_presentation_index.dart';

class TestFailingCatalogDao extends CatalogDao {
  TestFailingCatalogDao(super.attachedDatabase);
  bool failNext = false;

  @override
  Future<List<LocalTitle>> getPage({
    int limit = 20,
    DateTime? cursorCreatedAt,
    String? cursorId,
    String? mediaType,
    String? genreSlug,
    CatalogSortOrder sort = CatalogSortOrder.recent,
    int? year,
  }) async {
    if (failNext) {
      throw Exception('Simulated database failure');
    }
    return super.getPage(
      limit: limit,
      cursorCreatedAt: cursorCreatedAt,
      cursorId: cursorId,
      mediaType: mediaType,
      genreSlug: genreSlug,
      sort: sort,
      year: year,
    );
  }
}

class _PendingCatalogPageSource extends CatalogPageSource {
  _PendingCatalogPageSource({required super.dao});
  @override
  bool get isLoading => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CatalogDatabase db;
  late CatalogDao dao;
  late CatalogRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();

    db = CatalogDatabase.inMemory();
    dao = db.catalogDao;
    repository = CatalogRepository(
      dao: dao,
      gateway: SupabaseCatalogGateway(),
      syncEngine: CatalogSyncEngine(
        gateway: SupabaseCatalogGateway(),
        dao: dao,
      ),
    );
    CatalogRepository.setInstanceForTesting(repository);
  });

  tearDown(() async {
    CatalogRepository.setInstanceForTesting(null);
    await db.close();
  });

  Future<void> preparePublishedCatalog(List<Channel> channels) async {
    final store = ContentStore.instance;
    store.resetForTesting();
    await store.load(
      cacheLoader: () async => [],
      seriesCacheLoader: () async => [],
      remoteLoader: () async => channels,
    );
  }

  group('HourTvMobileShell Catalog Widget Tests', () {
    testWidgets(
      'published Home remains visible while provider index is loading',
      (tester) async {
        final movie = Channel(
          name: 'Published movie',
          url: 'https://video.test/movie.mp4',
          forcedType: 'movie',
        );
        await preparePublishedCatalog([movie]);
        final pending = _PendingCatalogPageSource(dao: dao);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HourTvMobileHome(
                movies: [movie],
                allContent: [movie],
                store: ContentStore.instance,
                onOpen: (_) {},
                onSearch: () {},
                onProfile: () {},
                catalogRepository: repository,
                moviesPageSource: pending,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Published movie'), findsWidgets);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
    testWidgets('Inicio no pagina previews durante el scroll', (tester) async {
      final now = DateTime.utc(2026, 9, 10, 12);
      for (var i = 1; i <= 45; i++) {
        await dao.upsertTitle(
          LocalTitlesCompanion.insert(
            id: 'smooth-movie-$i',
            mediaType: 'movie',
            title: 'Smooth Movie $i',
            normalizedTitle: 'smooth movie $i',
            createdAt: now.add(Duration(minutes: i)),
            updatedAt: now.add(Duration(minutes: i)),
          ),
        );
      }

      final pageSource = CatalogPageSource(
        dao: dao,
        mediaType: 'movie',
        pageSize: 10,
      );
      await pageSource.loadInitialPage();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HourTvMobileHome(
              movies: const [],
              allContent: const [],
              store: ContentStore.instance,
              onOpen: (_) {},
              onSearch: () {},
              onProfile: () {},
              catalogRepository: repository,
              moviesPageSource: pageSource,
            ),
          ),
        ),
      );
      await tester.pump();

      final home = find.byKey(const PageStorageKey('hourtv-mobile-home'));
      await tester.drag(home, const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 150));

      expect(
        pageSource.items.length,
        equals(10),
        reason: 'El scroll vertical no debe cargar datos invisibles',
      );
    });

    testWidgets('1. Inicio conserva su página de preview durante el scroll', (
      tester,
    ) async {
      final now = DateTime.utc(2026, 9, 10, 12, 0, 0);

      // Insertar 25 títulos de películas
      for (var i = 1; i <= 25; i++) {
        await dao.upsertTitle(
          LocalTitlesCompanion.insert(
            id: 'movie-$i',
            mediaType: 'movie',
            title: 'Drift Movie $i',
            normalizedTitle: 'drift movie $i',
            createdAt: now.add(Duration(minutes: i)),
            updatedAt: now.add(Duration(minutes: i)),
          ),
        );
      }

      final pageSource = CatalogPageSource(
        dao: dao,
        mediaType: 'movie',
        pageSize: 10,
      );
      await pageSource.loadInitialPage();
      expect(pageSource.items.length, equals(10));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HourTvMobileHome(
              movies: const [],
              allContent: const [],
              store: ContentStore.instance,
              onOpen: (_) {},
              onSearch: () {},
              onProfile: () {},
              catalogRepository: repository,
              moviesPageSource: pageSource,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Verificar que los primeros items están presentes en la UI
      expect(find.text('Drift Movie 25'), findsOneWidget);

      // Deslizar para activar la paginación perezosa
      final scrollFinder = find.byKey(
        const PageStorageKey('hourtv-mobile-home'),
      );
      expect(scrollFinder, findsOneWidget);

      await tester.drag(scrollFinder, const Offset(0, -5000));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Ver más tiene paginación propia; Inicio no carga páginas invisibles.
      expect(pageSource.items.length, equals(10));
    });

    testWidgets(
      '2. La búsqueda usa el catálogo publicado aunque Drift tenga otros títulos',
      (tester) async {
        final now = DateTime.utc(2026, 9, 10, 12, 0, 0);

        await dao.upsertTitle(
          LocalTitlesCompanion.insert(
            id: 'movie-matrix',
            mediaType: 'movie',
            title: 'Matrix Revolution',
            normalizedTitle: 'matrix revolution',
            plot: const Value('Zion battle'),
            createdAt: now,
            updatedAt: now,
          ),
        );

        await dao.upsertTitle(
          LocalTitlesCompanion.insert(
            id: 'movie-batman',
            mediaType: 'movie',
            title: 'Batman Begins',
            normalizedTitle: 'batman begins',
            plot: const Value('Gotham knight'),
            createdAt: now.add(const Duration(minutes: 1)),
            updatedAt: now.add(const Duration(minutes: 1)),
          ),
        );

        final searchPageSource = CatalogPageSource(dao: dao, pageSize: 20);
        final publishedChannels = [
          Channel(
            name: 'Matrix Revolution',
            url: 'https://published.example.com/matrix.mp4',
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HourTvMobileSearch(
                content: publishedChannels,
                presentationIndex: CatalogPresentationIndex.build(
                  publishedChannels,
                ),
                onOpen: (_) {},
                catalogRepository: repository,
                catalogPageSource: searchPageSource,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Escribir en el buscador
        final searchField = find.byKey(
          const ValueKey('hourtv-mobile-search-field'),
        );
        expect(searchField, findsOneWidget);

        await tester.enterText(searchField, 'matrix');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        // La publicación del panel es la fuente de búsqueda textual. El título
        // que solo existe en Drift (Batman) no se mezcla en los resultados.
        expect(find.text('Matrix Revolution'), findsOneWidget);
        expect(find.text('Batman Begins'), findsNothing);
      },
    );

    testWidgets('3. Visualización de estado de error y acción de reintento', (
      tester,
    ) async {
      final failingDao = TestFailingCatalogDao(db);
      final failingSource = CatalogPageSource(dao: failingDao, pageSize: 10);

      // Forzar fallo en la carga
      failingDao.failNext = true;
      await failingSource.loadInitialPage();
      expect(failingSource.hasError, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HourTvMobileHome(
              movies: const [],
              allContent: const [],
              store: ContentStore.instance,
              onOpen: (_) {},
              onSearch: () {},
              onProfile: () {},
              catalogRepository: repository,
              moviesPageSource: failingSource,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Verificar que se muestra el banner de error con botón de reintentar
      expect(find.text('Reintentar'), findsOneWidget);

      // Quitar la condición de fallo y pulsar reintentar
      failingDao.failNext = false;
      await tester.tap(find.text('Reintentar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // El error debe haberse limpiado
      expect(failingSource.hasError, isFalse);
    });

    testWidgets(
      '4. Película del panel prevalece sobre Drift y se reproduce con sus servidores',
      (tester) async {
        final publishedMovie = CatalogParser.parse({
          'movies': [
            {
              'id': 'movie-real-1',
              'title': 'Interstellar Real',
              'servers': [
                {
                  'name': 'Servidor Principal',
                  'url': 'https://stream.example.com/interstellar.mp4',
                },
                {
                  'name': 'Servidor Mirror',
                  'url': 'https://mirror.example.com/interstellar.mp4',
                },
              ],
            },
          ],
        }).channels;
        await preparePublishedCatalog(publishedMovie);
        await dao.upsertTitle(
          LocalTitlesCompanion.insert(
            id: 'movie-real-1',
            mediaType: 'movie',
            title: 'Interstellar Real',
            normalizedTitle: 'interstellar real',
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
        await dao.upsertSource(
          LocalSourcesCompanion.insert(
            id: 'src-real-1',
            titleId: const Value('movie-real-1'),
            name: 'Servidor Principal',
            url: 'https://stream.example.com/interstellar.mp4',
            orderIndex: const Value(0),
          ),
        );
        await dao.upsertSource(
          LocalSourcesCompanion.insert(
            id: 'src-real-2',
            titleId: const Value('movie-real-1'),
            name: 'Servidor Mirror',
            url: 'https://mirror.example.com/interstellar.mp4',
            orderIndex: const Value(1),
          ),
        );

        final pageSource = CatalogPageSource(
          dao: dao,
          mediaType: 'movie',
          pageSize: 10,
        );
        await pageSource.loadInitialPage();

        await tester.pumpWidget(
          MaterialApp(
            home: HourTvMobileShell(
              store: ContentStore.instance,
              catalogRepository: repository,
              catalogPageSource: pageSource,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Tocar la tarjeta de la película asegurando visibilidad (el banner
        // de 5 puede dejarla debajo del borde de la pantalla).
        final cardFinder = find.text('Interstellar Real');
        expect(cardFinder, findsOneWidget);
        await tester.ensureVisible(cardFinder);
        await tester.pump();
        await tester.tap(cardFinder);

        // Esperar hidratación y navegación
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byType(HourTvDetailPage), findsOneWidget);
        final detailPage = tester.widget<HourTvDetailPage>(
          find.byType(HourTvDetailPage),
        );
        expect(
          detailPage.channel.url,
          'https://stream.example.com/interstellar.mp4',
        );
        expect(detailPage.channel.servers.length, 2);

        // Tocar reproducir asegurando visibilidad
        final playBtn = find.text('Reproducir');
        expect(playBtn, findsOneWidget);
        await tester.ensureVisible(playBtn);
        await tester.pump();
        await tester.tap(playBtn);

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Verificar que PlayerScreen se abrió y recibió la URL real HTTPS y ambos servidores
        expect(find.byType(PlayerScreen), findsOneWidget);
        final player = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
        expect(
          player.channel.url,
          'https://stream.example.com/interstellar.mp4',
        );
        expect(player.channel.servers.length, 2);
        expect(
          player.channel.servers.first.url,
          'https://stream.example.com/interstellar.mp4',
        );
        expect(
          player.channel.servers.last.url,
          'https://mirror.example.com/interstellar.mp4',
        );
        expect(player.channel.url.startsWith('catalog://'), isFalse);
      },
    );

    testWidgets('5. Catálogo publicado vacío oculta series antiguas de Drift', (
      tester,
    ) async {
      await preparePublishedCatalog([]);
      await dao.upsertTitle(
        LocalTitlesCompanion.insert(
          id: 'series-real-1',
          mediaType: 'series',
          title: 'Breaking Bad Real',
          normalizedTitle: 'breaking bad real',
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        ),
      );
      final seriesPageSource = CatalogPageSource(
        dao: dao,
        mediaType: 'series',
        pageSize: 10,
      );
      await seriesPageSource.loadInitialPage();

      await tester.pumpWidget(
        MaterialApp(
          home: HourTvMobileShell(
            store: ContentStore.instance,
            catalogRepository: repository,
            seriesPageSource: seriesPageSource,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // A database from an older build can still contain this title, but an
      // authoritative empty panel snapshot must keep it out of the UI.
      final seriesCard = find.text('Breaking Bad Real');
      expect(seriesCard, findsNothing);
    });
  });
}
