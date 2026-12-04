import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streamtv/models/channel.dart';
import 'package:streamtv/services/catalog_parser.dart';
import 'package:streamtv/services/content_store.dart';
import 'package:streamtv/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    ContentStore.instance.resetForTesting();
  });

  test(
    'bundled Xuper titles appear in movie, series and anime views',
    () async {
      final raw = await rootBundle.loadString('assets/data/xuper_catalog.json');
      final payload = CatalogParser.parse(const {
        'sources': [],
      }, xuperCatalog: jsonDecode(raw));
      expect(payload.xuperChannels, isNotEmpty);

      final store = ContentStore.instance;
      store.xuperCatalog = List.unmodifiable(payload.xuperChannels);

      // The merge deduplicates titles with the same name+year, so the visible
      // count may be smaller than the raw xuper catalog.
      expect(store.visibleCatalog.length,
          greaterThanOrEqualTo(payload.xuperChannels.length * 9 ~/ 10));
      expect(
        store.movies,
        hasLength(
          payload.xuperChannels
              .where((item) => item.type == MediaType.movie)
              .length,
        ),
      );
      expect(store.seriesChannels, isNotEmpty);
      expect(store.anime, isNotEmpty);
    },
  );
}
