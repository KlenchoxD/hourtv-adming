import 'hourtv_empty_state.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/channel.dart';
import '../services/anime1v_service.dart';
import '../services/content_store.dart';
import '../services/device_type.dart';

import 'hourtv_artwork.dart';
import 'hourtv_focusable.dart';
import 'hourtv_live_page.dart';
import 'hourtv_profile_page.dart';
import 'hourtv_search_keyboard.dart';
import 'hourtv_series_detail_page.dart';
import '../services/catalog/catalog_detail_navigator.dart';
import '../services/catalog/catalog_page_source.dart';
import '../services/catalog/catalog_repository.dart';
import '../services/recommendations/recommendation_engine.dart';
import '../services/parental_control_service.dart';
import '../services/storage_service.dart';

const _red = Color(0xFF00C781);
const _black = Color(0xFF050505);
const _surface = Color(0xFF101412);
const _line = Color(0xFF27302C);
const _muted = Color(0xFFA6A6B0);

enum _Section { home, movies, series, anime, search, live, list, profile }

class HourTvNewShell extends StatefulWidget {
  const HourTvNewShell({
    super.key,
    this.catalogRepository,
    this.moviesPageSource,
    this.seriesPageSource,
    this.recommendationEngine,
    this.initialRecommendations,
  });

  final CatalogRepository? catalogRepository;
  final CatalogPageSource? moviesPageSource;
  final CatalogPageSource? seriesPageSource;
  final RecommendationEngine? recommendationEngine;
  final List<RecommendationItem>? initialRecommendations;

  @override
  State<HourTvNewShell> createState() => _HourTvNewShellState();
}

class _HourTvNewShellState extends State<HourTvNewShell> {
  final ContentStore store = ContentStore.instance;
  _Section section = _Section.home;
  bool _loaded = false;
  final LiveBackController _liveBack = LiveBackController();
  CatalogPageSource? _moviesPageSource;
  CatalogPageSource? _seriesPageSource;

  // Hover/foco del rail viven en un ValueNotifier aparte: asi el rail se
  // expande/colapsa repintando SOLO su propio subarbol, sin reconstruir toda
  // la seccion (grillas de posters) en cada evento -> evita el traba de ~1-2s
  // al abrir el menu lateral en el TV.
  bool _railHoverRaw = false;
  bool _railFocusRaw = false;
  // expanded: ancho grande (iconos+texto). hidden: el rail desaparece del
  // todo (ancho 0) mientras ves En Vivo a pantalla completa, como en el
  // diseño original -> reaparece solo cuando el foco vuelve al rail.
  // railFocused: hay foco de D-pad EN el rail ahora mismo (navegando entre
  // items). Se usa para que el resalte de "seccion activa" solo se muestre
  // cuando el foco esta afuera (viendo contenido) -> nunca dos resaltados a
  // la vez: uno solo que se mueve contigo.
  final ValueNotifier<({bool expanded, bool hidden, bool railFocused})>
  _railVisual = ValueNotifier((
    expanded: false,
    hidden: false,
    railFocused: false,
  ));
  bool get _railFocused => _railFocusRaw;
  // Un FocusNode FIJO por seccion (nunca se reasigna): reusar un solo nodo
  // "actual" y reencadenarlo entre items causaba nodos fantasma con foco
  // (dos items resaltados a la vez, foco que no se movia bien). El back "de
  // mas" pide foco al nodo de la seccion en la que estas, no a Inicio.
  final Map<_Section, FocusNode> _railFocusNodes = {
    for (final s in _Section.values) s: FocusNode(debugLabel: 'rail-$s'),
  };

  @override
  void initState() {
    super.initState();
    store.addListener(_refresh);
    _initPageSources();
    // Marca cuando termina la carga inicial: hasta entonces mostramos un
    // loading, nunca el catalogo de PREVIEW (evita el parpadeo del demo).
    store.ensureLoaded().whenComplete(() {
      if (mounted) setState(() => _loaded = true);
    });
  }

  void _initPageSources() {
    final repo =
        widget.catalogRepository ??
        (CatalogRepository.hasInstance ? CatalogRepository.instance : null);

    if (widget.moviesPageSource != null) {
      _moviesPageSource = widget.moviesPageSource;
    } else if (repo != null) {
      _moviesPageSource = CatalogPageSource(
        dao: repo.dao,
        mediaType: 'movie',
        pageSize: 40,
      );
      unawaited(_moviesPageSource!.loadInitialPage());
    }

    if (widget.seriesPageSource != null) {
      _seriesPageSource = widget.seriesPageSource;
    } else if (repo != null) {
      _seriesPageSource = CatalogPageSource(
        dao: repo.dao,
        mediaType: 'series',
        pageSize: 40,
      );
      unawaited(_seriesPageSource!.loadInitialPage());
    }

    _moviesPageSource?.addListener(_refresh);
    _seriesPageSource?.addListener(_refresh);
  }

  /// Aun cargando el catalogo real y todavia sin contenido: mostrar loading.
  bool get _booting {
    final hasDrift =
        !store.hasAuthoritativeAdminSnapshot &&
        ((_moviesPageSource != null && _moviesPageSource!.items.isNotEmpty) ||
            (_seriesPageSource != null && _seriesPageSource!.items.isNotEmpty));
    if (hasDrift) return false;
    return !_loaded && store.movies.isEmpty && store.visibleCatalog.isEmpty;
  }

  @override
  void dispose() {
    store.removeListener(_refresh);
    _moviesPageSource?.removeListener(_refresh);
    _seriesPageSource?.removeListener(_refresh);
    if (widget.moviesPageSource == null) {
      _moviesPageSource?.dispose();
    }
    if (widget.seriesPageSource == null) {
      _seriesPageSource?.dispose();
    }
    for (final node in _railFocusNodes.values) {
      node.dispose();
    }
    _railVisual.dispose();
    super.dispose();
  }

  void _updateRailVisual() {
    _railVisual.value = (
      expanded: _railHoverRaw || _railFocusRaw,
      hidden: section == _Section.live && !_railFocusRaw,
      railFocused: _railFocusRaw,
    );
  }

  void _onRailHover(bool value) {
    _railHoverRaw = value;
    _updateRailVisual();
  }

  void _onRailFocus(bool value) {
    _railFocusRaw = value;
    _updateRailVisual();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  List<Channel> get movies {
    // Drift no trae géneros: con perfil infantil/parental no se puede filtrar.
    final drift =
        _moviesPageSource != null &&
            _moviesPageSource!.items.isNotEmpty &&
            ParentalControlService.filterMode == 0
        ? _moviesPageSource!.items
              .map(CatalogRepository.titleToChannel)
              .toList()
        : const <Channel>[];
    final catalogMovies = store.visibleCatalog
        .where((item) => item.type == MediaType.movie)
        .toList();
    if (!store.hasAuthoritativeAdminSnapshot && drift.isNotEmpty) {
      return [...drift, ...catalogMovies];
    }
    return catalogMovies;
  }

  List<Channel> get series {
    final drift =
        _seriesPageSource != null &&
            _seriesPageSource!.items.isNotEmpty &&
            ParentalControlService.filterMode == 0
        ? _seriesPageSource!.items
              .map(CatalogRepository.titleToChannel)
              .toList()
        : const <Channel>[];
    final direct = store.visibleCatalog
        .where((item) => item.type == MediaType.series)
        .toList();
    final favoriteUrls = store.favorites.map((item) => item.url).toSet();
    final converted = store.visibleSeries
        .map(hourTvSeriesChannel)
        .map(
          (item) => item.copyWith(isFavorite: favoriteUrls.contains(item.url)),
        );
    final seen = <String>{};
    final animeNames = {
      for (final a in store.anime) a.displayName.trim().toLowerCase(),
    };
    final real = <Channel>[
      for (final item in [
        if (!store.hasAuthoritativeAdminSnapshot) ...drift,
        ...direct,
        ...converted,
      ])
        if (seen.add(item.displayName.trim().toLowerCase()) &&
            !animeNames.contains(item.displayName.trim().toLowerCase()))
          item,
    ];
    return real;
  }

  bool get showingSeriesPreview {
    if (_seriesPageSource != null && _seriesPageSource!.items.isNotEmpty)
      return false;
    return !store.hasAuthoritativeAdminSnapshot &&
        store.visibleSeries.isEmpty &&
        store.visibleCatalog
            .where((item) => item.type == MediaType.series)
            .isEmpty;
  }

  List<Channel> get live {
    final real = store.visibleAll
        .where((item) => item.type == MediaType.live)
        .toList();
    return real;
  }

  bool get showingPreview {
    if (_moviesPageSource != null && _moviesPageSource!.items.isNotEmpty)
      return false;
    return !store.hasAuthoritativeAdminSnapshot && store.movies.isEmpty;
  }

  /// Back por capas: deshace una cosa a la vez y solo sale de la app cuando ya
  /// no queda nada que cerrar y estamos en Inicio.
  void _handleBack() {
    // 1. Teclado en pantalla abierto -> cerrarlo.
    if (MediaQuery.viewInsetsOf(context).bottom > 0) {
      FocusManager.instance.primaryFocus?.unfocus();
      return;
    }
    // 2. La seccion actual puede consumir el back (En Vivo: salir de extendido).
    if (section == _Section.live && _liveBack.handleBack()) return;

    // TV/tablet/desktop, back por capas:
    // 1) foco en el contenido -> foco al rail, en la MISMA seccion.
    // 2) foco ya en el rail pero en otro item -> a Inicio.
    // 3) foco en el rail y ya en Inicio -> salir de la app.
    if (!_railFocused) {
      _railFocusNodes[section]!.requestFocus();
      return;
    }
    if (_railFocusNodes[_Section.home]?.hasFocus != true) {
      _railFocusNodes[_Section.home]!.requestFocus();
      return;
    }
    SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final tablet = DeviceProfile.isTablet(context);
    final tv = DeviceProfile.isTv(context);

    final body = _booting
        ? const _BootLoading()
        : _sectionBody(phone: false, tablet: tablet, tv: tv);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleBack();
      },
      child: Scaffold(
        backgroundColor: _black,
        body: Row(
          children: [
            _SideRail(
              current: section,
              visualListenable: _railVisual,
              tv: tv,
              focusNodes: _railFocusNodes,
              onHover: _onRailHover,
              onRailFocus: _onRailFocus,
              onSelect: (value) => setState(() {
                section = value;
                _updateRailVisual();
              }),
            ),
            Expanded(
              child: section == _Section.live
                  ? body
                  : SafeArea(left: false, child: body),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionBody({
    required bool phone,
    required bool tablet,
    required bool tv,
  }) {
    final repo =
        widget.catalogRepository ??
        (CatalogRepository.hasInstance ? CatalogRepository.instance : null);

    // Sin catálogo (cargando o sin conexión): un estado honesto en lugar de
    // títulos de ejemplo que no reproducían nada.
    HourTvEmptyState? empty(bool isEmpty, String title) => isEmpty
        ? HourTvEmptyState(
            loading: store.loading,
            title: title,
            message: 'No se pudo cargar el catálogo. Revisa tu conexión.',
            onRetry: store.retry,
          )
        : null;

    switch (section) {
      case _Section.home:
        final none = empty(
          movies.isEmpty && series.isEmpty,
          'No hay contenido disponible',
        );
        if (none != null) return none;
        return _HomePage(
          movies: movies,
          series: series,
          store: store,
          preview: showingPreview,
          phone: phone,
          tablet: tablet,
          onSearch: () => setState(() => section = _Section.search),
          tv: tv,
          catalogRepository: repo,
          recommendationEngine: widget.recommendationEngine,
          initialRecommendations: widget.initialRecommendations,
        );
      case _Section.movies:
        final none = empty(movies.isEmpty, 'No hay películas disponibles');
        if (none != null) return none;
        return _CatalogPage(
          title: 'Películas',
          items: movies,
          store: store,
          preview: showingPreview,
          phone: phone,
          tablet: tablet,
          tv: tv,
          catalogRepository: repo,
        );
      case _Section.series:
        final none = empty(series.isEmpty, 'No hay series disponibles');
        if (none != null) return none;
        return _CatalogPage(
          title: 'Series',

          items: series,

          store: store,
          preview: showingSeriesPreview,
          phone: phone,
          tablet: tablet,
          tv: tv,
          catalogRepository: repo,
        );
      case _Section.anime:
        final animeItems = store.anime;
        final none = empty(animeItems.isEmpty, 'No hay anime disponible');
        if (none != null) return none;
        return _CatalogPage(
          title: 'Anime',
          items: animeItems,
          store: store,
          preview: false,
          phone: phone,
          tablet: tablet,
          tv: tv,
          catalogRepository: repo,
        );
      case _Section.search:
        final baseSearch = [...movies, ...series];
        final seenTitles = {
          for (final c in baseSearch) c.displayName.trim().toLowerCase(),
        };
        final extraAnimes = store.anime
            .where((a) => seenTitles.add(a.displayName.trim().toLowerCase()))
            .toList(growable: false);
        return _CatalogPage(
          title: 'Buscar',
          subtitle: 'Películas, series o géneros',
          items: [...baseSearch, ...extraAnimes],
          store: store,
          preview: showingPreview,
          phone: phone,
          tablet: tablet,
          tv: tv,
          searchAutofocus: true,
          catalogRepository: repo,
        );
      case _Section.live:
        final none = empty(live.isEmpty, 'No hay canales en vivo');
        if (none != null) return none;
        return HourTvLivePage(
          channels: live,
          preview: store.visibleCatalog
              .where((c) => c.type == MediaType.live)
              .isEmpty,
          phone: phone,
          tablet: tablet,
          tv: tv,
          backController: _liveBack,
        );
      case _Section.list:
        return _CatalogPage(
          title: 'Mi lista',
          subtitle: 'Tus favoritos, siempre a mano',
          items: store.favorites,
          store: store,
          preview: false,
          phone: phone,
          tablet: tablet,
          tv: tv,
          emptyMessage: 'Todavía no agregaste contenido a Mi lista.',
          catalogRepository: repo,
        );
      case _Section.profile:
        return HourTvProfilePage(
          phone: phone,
          tablet: tablet,
          tv: tv,
          onLoggedOut: () => setState(() => section = _Section.home),
        );
    }
  }
}

class _BootLoading extends StatelessWidget {
  const _BootLoading();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          HourTvLogo(height: 64),
          SizedBox(height: 26),
          SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.4, color: _red),
          ),
        ],
      ),
    );
  }
}

class _SideRail extends StatelessWidget {
  const _SideRail({
    required this.current,
    required this.visualListenable,
    required this.tv,
    required this.focusNodes,
    required this.onHover,
    required this.onRailFocus,
    required this.onSelect,
  });

  final _Section current;
  // ValueListenable en vez de bool: el hover/foco solo repinta este widget,
  // no el resto de la pantalla (grillas de posters), evitando el traba al
  // abrir el rail. "hidden" lo esconde del todo en En Vivo a pantalla
  // completa, como en el diseño original.
  final ValueListenable<({bool expanded, bool hidden, bool railFocused})>
  visualListenable;
  final bool tv;
  // Nodo FIJO por seccion (nunca se reasigna entre items).
  final Map<_Section, FocusNode> focusNodes;
  final ValueChanged<bool> onHover;
  final ValueChanged<bool> onRailFocus;
  final ValueChanged<_Section> onSelect;

  static const entries = <(_Section, IconData, String)>[
    (_Section.home, Icons.home_rounded, 'Inicio'),
    (_Section.movies, Icons.movie_creation_outlined, 'Películas'),
    (_Section.series, Icons.video_library_outlined, 'Series'),
    (_Section.anime, Icons.auto_awesome_outlined, 'Anime'),
    (_Section.search, Icons.search_rounded, 'Buscar'),
    (_Section.live, Icons.sensors_rounded, 'TV en vivo'),
    (_Section.list, Icons.favorite_border_rounded, 'Mi lista'),
    (_Section.profile, Icons.person_outline_rounded, 'Perfil'),
  ];

  // Arriba/abajo explicito en vez de confiar en el traversal direccional
  // implicito de Flutter: justo despues de un salto de foco programatico
  // (ej. el back que vuelve al rail) ese traversal a veces no encuentra el
  // siguiente item y el foco se pierde por completo. Recorriendo `entries`
  // a mano el movimiento es siempre predecible.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.ignored;
    }
    final currentIndex = entries.indexWhere(
      (entry) => focusNodes[entry.$1]?.hasFocus == true,
    );
    if (currentIndex < 0) return KeyEventResult.ignored;
    final delta = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
    final nextIndex = (currentIndex + delta).clamp(0, entries.length - 1);
    if (nextIndex != currentIndex) {
      focusNodes[entries[nextIndex].$1]?.requestFocus();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<
      ({bool expanded, bool hidden, bool railFocused})
    >(
      valueListenable: visualListenable,
      builder: (context, visual, _) {
        // Colapsado a iconos (88); se EXPANDE (208) cuando el foco del control
        // entra al rail (TV) o el mouse pasa encima. Como en el prototipo.
        // "hidden" lo colapsa a 0: en En Vivo a pantalla completa el rail
        // desaparece del todo y solo vuelve cuando el foco regresa a el.
        final expanded = visual.expanded;
        final width = visual.hidden ? 0.0 : (expanded ? 208.0 : 88.0);
        return MouseRegion(
          onEnter: (_) => onHover(true),
          onExit: (_) => onHover(false),
          child: IgnorePointer(
            ignoring: visual.hidden,
            child: AnimatedOpacity(
              opacity: visual.hidden ? 0 : 1,
              duration: const Duration(milliseconds: 200),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                width: width,
                decoration: const BoxDecoration(
                  color: Color(0xFF070708),
                  border: Border(right: BorderSide(color: _line)),
                ),
                // Detecta cuando el foco (D-pad) entra/sale de cualquier item
                // del rail para expandir/colapsar. No es enfocable en si mismo.
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onFocusChange: onRailFocus,
                  onKeyEvent: _onKey,
                  child: SafeArea(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        expanded ? 20 : 14,
                        22,
                        14,
                        18,
                      ),
                      child: Column(
                        children: [
                          SizedBox(
                            height: 72,
                            child: Align(
                              // Centrado siempre, expandido o colapsado.
                              alignment: Alignment.center,
                              child: HourTvLogo(
                                height: expanded ? 54 : 42,
                                compact: !expanded,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          for (final entry in entries) ...[
                            _RailItem(
                              icon: entry.$2,
                              label: entry.$3,
                              selected: current == entry.$1,
                              railHasFocus: visual.railFocused,
                              showLabel: expanded,
                              // En Vivo roba el foco el mismo (pantalla
                              // completa); si tambien autofocamos aqui se
                              // pelean los dos requestFocus() y el rail nunca
                              // se oculta. El regreso desde En Vivo ya pide
                              // foco explicito en _handleBack().
                              autofocus:
                                  tv &&
                                  current == entry.$1 &&
                                  current != _Section.live,
                              focusNode: focusNodes[entry.$1],
                              onTap: () => onSelect(entry.$1),
                            ),
                            const SizedBox(height: 8),
                          ],
                          const Spacer(),
                          if (expanded)
                            const Text(
                              'HOURTV  •  ENTRETENIMIENTO SIN LÍMITES',
                              style: TextStyle(
                                color: Color(0xFF55555E),
                                fontSize: 8.5,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RailItem extends StatefulWidget {
  const _RailItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.railHasFocus,
    required this.showLabel,
    required this.onTap,
    this.autofocus = false,
    this.focusNode,
  });
  final IconData icon;
  final String label;
  final bool selected;
  // Hay foco de D-pad EN ALGUN item del rail ahora mismo (navegando el
  // menu). Cuando es true, solo se resalta el item con foco literal; cuando
  // es false (foco esta en el contenido, fuera del rail), se resalta la
  // seccion activa. Nunca las dos cosas a la vez: un solo resalte que se
  // mueve contigo.
  final bool railHasFocus;
  final bool showLabel;
  final VoidCallback onTap;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bool active = _focused || (widget.selected && !widget.railHasFocus);
    final Color bg = active
        ? _red
        : (_hovered ? const Color(0xFF1E1E23) : Colors.transparent);
    final Color fg = active ? Colors.white : _muted;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: TvFocusable(
        onTap: widget.onTap,
        autofocus: widget.autofocus,
        focusNode: widget.focusNode,
        decorated: false,
        scale: 1.0,
        borderRadius: BorderRadius.circular(14),
        onFocusChange: (value) => setState(() => _focused = value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(14),
          ),
          child: SizedBox(
            height: 48,
            child: Row(
              mainAxisAlignment: widget.showLabel
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: [
                if (widget.showLabel) const SizedBox(width: 14),
                Icon(widget.icon, color: fg, size: 22),
                if (widget.showLabel) ...[
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      style: TextStyle(
                        color: fg,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HomePage extends StatefulWidget {
  const _HomePage({
    required this.movies,
    required this.series,
    required this.store,
    required this.preview,
    required this.phone,
    required this.tablet,
    required this.tv,
    required this.onSearch,
    this.catalogRepository,
    this.recommendationEngine,
    this.initialRecommendations,
  });
  final List<Channel> movies;
  final List<Channel> series;
  final ContentStore store;
  final bool preview;
  final bool phone;
  final bool tablet;
  final bool tv;
  final VoidCallback onSearch;
  final CatalogRepository? catalogRepository;
  final RecommendationEngine? recommendationEngine;
  final List<RecommendationItem>? initialRecommendations;

  @override
  State<_HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<_HomePage> {
  List<RecommendationItem> _recommendations = [];

  @override
  void initState() {
    super.initState();
    if (widget.initialRecommendations != null) {
      _recommendations = widget.initialRecommendations!;
    } else {
      _loadRecommendations();
    }
  }

  Future<void> _loadRecommendations() async {
    final engine = widget.recommendationEngine;
    if (engine == null) return;
    try {
      final activeProfileId = StorageService.activeProfileId;
      final isKids = StorageService.activeProfileIsKids;

      final allCatalog = [...widget.movies, ...widget.series];
      final recs = await engine.getRecommendations(
        profileId: activeProfileId,
        isKids: isKids,
        catalog: allCatalog,
      );
      if (mounted) {
        setState(() {
          _recommendations = recs;
        });
      }
    } catch (_) {}
  }

  // Tendencias de verdad: las marca el panel de administracion con
  // "Sincronizar tendencias", que lee el ranking semanal de TMDB. Si no hay
  // nada marcado la fila no se pinta; antes se rellenaba invirtiendo el
  // catalogo, que no era ninguna tendencia.
  List<Channel> get _trending => [
    for (final item in [...widget.movies, ...widget.series])
      if (item.categories.any((c) => c.toLowerCase() == 'tendencias')) item,
  ].take(12).toList();

  @override
  Widget build(BuildContext context) {
    final featured = widget.movies.isNotEmpty
        ? widget.movies.first
        : (widget.series.isNotEmpty ? widget.series.first : null);
    final trending = _trending;
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: _TopBar(phone: widget.phone, onSearch: widget.onSearch),
        ),
        if (widget.preview && widget.store.error != null)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.phone ? 16 : (widget.tv ? 34 : 28),
              0,
              widget.phone ? 16 : (widget.tv ? 34 : 28),
              12,
            ),
            sliver: const SliverToBoxAdapter(child: _LoadErrorBanner()),
          ),
        if (featured != null)
          SliverToBoxAdapter(
            child: _Hero(
              channel: featured,
              store: widget.store,
              preview: widget.preview,
              phone: widget.phone,
              tablet: widget.tablet,
              tv: widget.tv,
              catalogRepository: widget.catalogRepository,
            ),
          ),
        if (_recommendations.isNotEmpty)
          SliverToBoxAdapter(
            child: _MediaRow(
              title: 'Recomendado para ti',
              subtitle: _recommendations.first.reason,
              items: _recommendations.map((r) => r.channel).toList(),
              store: widget.store,
              preview: widget.preview,
              phone: widget.phone,
              tablet: widget.tablet,
              tv: widget.tv,
              catalogRepository: widget.catalogRepository,
            ),
          ),
        SliverToBoxAdapter(
          child: _MediaRow(
            title: 'HourTV Originals',
            items: widget.movies.take(10).toList(),
            store: widget.store,
            preview: widget.preview,
            phone: widget.phone,
            tablet: widget.tablet,
            tv: widget.tv,
            catalogRepository: widget.catalogRepository,
          ),
        ),
        if (trending.isNotEmpty)
          SliverToBoxAdapter(
            child: _MediaRow(
              title: 'Tendencias ahora',
              items: trending,
              store: widget.store,
              preview: widget.preview,
              phone: widget.phone,
              tablet: widget.tablet,
              tv: widget.tv,
              catalogRepository: widget.catalogRepository,
            ),
          ),
        SliverToBoxAdapter(
          child: _MediaRow(
            title: 'Series para ti',
            items: widget.series.take(10).toList(),
            store: widget.store,
            preview: false,
            phone: widget.phone,
            tablet: widget.tablet,
            tv: widget.tv,
            catalogRepository: widget.catalogRepository,
          ),
        ),
        if (widget.store.anime.isNotEmpty)
          SliverToBoxAdapter(
            child: _MediaRow(
              title: 'Animes',
              items: widget.store.anime.take(20).toList(),
              store: widget.store,
              preview: false,
              phone: widget.phone,
              tablet: widget.tablet,
              tv: widget.tv,
              catalogRepository: widget.catalogRepository,
            ),
          ),
        // Regla de oro HourTV: Inicio es SOLO VOD. Los canales en vivo viven
        // exclusivamente en la seccion "TV en vivo", nunca en Home.
        const SliverToBoxAdapter(child: SizedBox(height: 48)),
      ],
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.phone, required this.onSearch});
  final bool phone;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    if (!phone) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          const HourTvLogo(height: 42),
          const Spacer(),
          _RoundButton(
            icon: Icons.search_rounded,
            onTap: onSearch,
            label: 'Buscar',
          ),
        ],
      ),
    );
  }
}

/// Se muestra cuando el catalogo real no pudo cargar y la pantalla cae al
/// contenido de muestra: antes eso pasaba en silencio, sin forma de saber si
/// la fuente esta rota o si la app no tiene ninguna configurada.
class _LoadErrorBanner extends StatelessWidget {
  const _LoadErrorBanner();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFFFF4D4F).withValues(alpha: .12),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: const Color(0xFFFF4D4F).withValues(alpha: .4)),
    ),
    child: Row(
      children: [
        const Icon(Icons.wifi_off_rounded, color: Color(0xFFFF4D4F)),
        const SizedBox(width: 12),
        const Expanded(
          child: Text(
            'No pudimos cargar el catálogo real. Mostrando contenido de '
            'muestra: revisá tu conexión o tus fuentes en Ajustes.',
            style: TextStyle(color: Colors.white, fontSize: 12.5, height: 1.3),
          ),
        ),
        const SizedBox(width: 8),
        TextButton(
          onPressed: () => unawaited(ContentStore.instance.reload()),
          child: const Text('Reintentar'),
        ),
      ],
    ),
  );
}

class _Hero extends StatelessWidget {
  const _Hero({
    required this.channel,
    required this.store,
    required this.preview,
    required this.phone,
    required this.tablet,
    required this.tv,
    this.catalogRepository,
  });
  final Channel channel;
  final ContentStore store;
  final bool preview;
  final bool phone;
  final bool tablet;
  final bool tv;
  final CatalogRepository? catalogRepository;

  @override
  Widget build(BuildContext context) {
    final side = phone ? 16.0 : (tv ? 48.0 : 28.0);
    final height = phone ? 380.0 : (tablet ? 280.0 : (tv ? 440.0 : 360.0));
    return Container(
      height: height,
      margin: EdgeInsets.fromLTRB(side, phone ? 2 : 12, side, phone ? 14 : 14),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(phone ? 18 : 22),
        border: Border.all(color: _line),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          _Artwork(
            url: channel.backdrop ?? channel.logo,
            fit: BoxFit.cover,
            cacheWidth: 900,
            // Alinea arriba: en banners anchos y bajos, centrar recortaba la
            // cara/parte superior del contenido (se veia solo el torso).
            alignment: Alignment.topCenter,
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  Color(0x33000000),
                  Color(0xF9000000),
                ],
                stops: [0.2, 0.55, 1],
              ),
            ),
          ),
          if (!phone)
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    Color(0xE6000000),
                    Color(0x33000000),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          Positioned(
            left: phone ? 18 : (tv ? 56 : 34),
            right: phone ? 18 : 34,
            bottom: phone ? 18 : (tv ? 56 : 34),
            child: Align(
              alignment: phone ? Alignment.bottomCenter : Alignment.bottomLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: phone ? 420 : 520),
                child: Column(
                  crossAxisAlignment: phone
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      channel.displayName,
                      textAlign: phone ? TextAlign.center : TextAlign.left,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.robotoSerif(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: phone ? 30 : (tv ? 46 : 40),
                        height: .98,
                        letterSpacing: -1.3,
                      ),
                    ),
                    if (_heroMeta(channel).isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        _heroMeta(channel).join('   •   '),
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: .82),
                          fontSize: phone ? 11 : 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      mainAxisSize: phone ? MainAxisSize.max : MainAxisSize.min,
                      children: [
                        Expanded(
                          flex: phone ? 1 : 0,
                          child: _PrimaryButton(
                            label: 'Reproducir',
                            icon: Icons.play_arrow_rounded,
                            onTap: () => _open(
                              context,
                              channel,
                              store,
                              preview,
                              repository: catalogRepository,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        _OutlineButton(
                          label: phone ? '' : 'Favorito',
                          icon: channel.isFavorite
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          onTap: preview
                              ? null
                              : () => store.toggleFavorite(channel),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Año y duracion reales del canal, solo los que existan. Antes se
  /// completaba con valores inventados ('2026', '2h 15m') cuando faltaban.
  static List<String> _heroMeta(Channel channel) => [
    if ((channel.year ?? '').trim().isNotEmpty) channel.year!.trim(),
    if ((channel.duration ?? '').trim().isNotEmpty) channel.duration!.trim(),
  ];
}

class _MediaRow extends StatelessWidget {
  const _MediaRow({
    required this.title,
    this.subtitle,
    required this.items,
    required this.store,
    required this.preview,
    required this.phone,
    required this.tablet,
    required this.tv,
    this.catalogRepository,
  });
  final String title;
  final String? subtitle;
  final List<Channel> items;
  final ContentStore store;
  final bool preview;
  final bool phone;
  final bool tablet;
  final bool tv;
  final CatalogRepository? catalogRepository;

  @override
  Widget build(BuildContext context) {
    final portrait = phone || tablet || tv;
    final width = phone ? 104.0 : (tablet ? 118.0 : (tv ? 185.0 : 180.0));
    final imageHeight = portrait ? width * 1.5 : width * .56;
    final side = phone ? 12.0 : (tv ? 48.0 : 28.0);
    return Padding(
      padding: EdgeInsets.only(bottom: phone ? 14 : (tv ? 28 : 18)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(side, 0, side, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: phone ? 17 : (tv ? 24 : 20),
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          subtitle!,
                          style: TextStyle(
                            color: _red,
                            fontSize: phone ? 12 : (tv ? 14 : 13),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: Colors.white54,
                  size: phone ? 22 : 28,
                ),
              ],
            ),
          ),
          SizedBox(
            height: imageHeight + (phone ? 31 : 38),
            child: ListView.separated(
              padding: EdgeInsets.symmetric(horizontal: side),
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) =>
                  SizedBox(width: phone ? 8 : (tv ? 18 : 12)),
              itemBuilder: (context, index) {
                final item = items[index];
                return _MediaCard(
                  channel: item,
                  width: width,
                  imageHeight: imageHeight,
                  landscape: !portrait,
                  onTap: () => _open(
                    context,
                    item,
                    store,
                    preview,
                    repository: catalogRepository,
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _MediaCard extends StatefulWidget {
  const _MediaCard({
    required this.channel,
    required this.width,
    required this.imageHeight,
    required this.landscape,
    required this.onTap,
  });
  final Channel channel;
  final double width;
  final double imageHeight;
  final bool landscape;
  final VoidCallback onTap;

  @override
  State<_MediaCard> createState() => _MediaCardState();
}

class _MediaCardState extends State<_MediaCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    // El resalte de foco va SOLO en la caratula (borde rojo limpio), nunca
    // alrededor del titulo. La tarjeta no escala: en TV, 1.04 convertia una
    // celda de 220x386 en 229x401 y rompia la uniformidad de la grilla.
    // RepaintBoundary aisla el repintado por tarjeta (menos jank al desplazar).
    return RepaintBoundary(
      child: SizedBox(
        width: widget.width,
        child: TvFocusable(
          onTap: widget.onTap,
          decorated: false,
          scale: 1,
          borderRadius: BorderRadius.circular(9),
          onFocusChange: (value) => setState(() => _focused = value),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: widget.width,
                height: widget.imageHeight,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: _surface,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: _focused ? _red : _line,
                    width: _focused
                        ? (DeviceProfile.isTv(context) ? 3.5 : 2.5)
                        : 1,
                  ),
                ),
                child: _Artwork(
                  url: widget.landscape
                      ? (widget.channel.backdrop ?? widget.channel.logo)
                      : widget.channel.logo,
                  // TV: cover siempre para evitar bandas negras visibles a
                  // distancia. Movil: contain para posters completos.
                  fit: widget.landscape || DeviceProfile.isTv(context)
                      ? BoxFit.cover
                      : BoxFit.contain,
                  adaptive: !widget.landscape && !DeviceProfile.isTv(context),
                ),
              ),
              const SizedBox(height: 7),
              Text(
                widget.channel.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _focused ? Colors.white : const Color(0xFFD6D6DB),
                  fontSize: DeviceProfile.isTv(context) ? 15 : 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CatalogPage extends StatefulWidget {
  const _CatalogPage({
    required this.title,
    required this.items,
    required this.store,
    required this.preview,
    required this.phone,
    required this.tablet,
    required this.tv,
    this.subtitle,
    this.emptyMessage = 'No hay contenido disponible.',
    this.searchAutofocus = false,
    this.catalogRepository,
  });
  final String title;
  final String? subtitle;
  final List<Channel> items;
  final ContentStore store;
  final bool preview;
  final bool phone;
  final bool tablet;
  final bool tv;
  final String emptyMessage;
  final bool searchAutofocus;
  final CatalogRepository? catalogRepository;

  @override
  State<_CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<_CatalogPage> {
  String query = '';
  final FocusNode _searchFocus = FocusNode();
  Timer? _animeDebounce;
  int _animeTicket = 0;
  String _liveAnimeQuery = '';
  List<Channel> _liveAnimeResults = const [];

  @override
  void initState() {
    super.initState();
    // El teclado de Android se abria en el MISMO frame que el layout
    // inicial de la grilla de resultados (potencialmente cientos de
    // celdas) porque `autofocus` pide el foco de forma sincrona durante el
    // build. Pedirlo un frame despues, con la UI ya asentada, evita ese
    // choque y el lag al abrir el buscador.
    if (widget.searchAutofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _animeDebounce?.cancel();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value, {bool immediate = false}) {
    setState(() => query = value);
    if (widget.title != 'Buscar') return;
    _animeDebounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.length < 2) {
      if (_liveAnimeQuery.isNotEmpty || _liveAnimeResults.isNotEmpty) {
        setState(() {
          _animeTicket++;
          _liveAnimeQuery = '';
          _liveAnimeResults = const [];
        });
      }
      return;
    }
    final normalized = trimmed.toLowerCase();
    if (_liveAnimeQuery == normalized) return;
    final ticket = ++_animeTicket;
    Future<void> run() async {
      try {
        final raw = await Anime1vService.instance.searchAnime(trimmed);
        final allowed = ParentalControlService.filterSeries(raw);
        for (final item in allowed) {
          widget.store.rememberAnimeApiSeries(item);
        }
        final channels = [for (final s in allowed) hourTvSeriesChannel(s)];
        if (!mounted || ticket != _animeTicket) return;
        setState(() {
          _liveAnimeQuery = normalized;
          _liveAnimeResults = channels;
        });
      } catch (_) {}
    }

    if (immediate) {
      unawaited(run());
    } else {
      _animeDebounce = Timer(const Duration(milliseconds: 280), run);
    }
  }

  /// Layout de búsqueda para TV: teclado a la izquierda y resultados a la
  /// derecha, ambos visibles a la vez (como Netflix).
  Widget _buildTvSearch(List<Channel> filtered) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Izquierda: título + teclado en pantalla.
        SizedBox(
          width: 424,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(30, 34, 24, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.title,
                  style: GoogleFonts.robotoSerif(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 34,
                    letterSpacing: -1,
                  ),
                ),
                if (widget.subtitle != null) ...[
                  const SizedBox(height: 5),
                  Text(widget.subtitle!, style: const TextStyle(color: _muted)),
                ],
                const SizedBox(height: 16),
                TvSearchKeyboard(
                  query: query,
                  onChanged: (value) => _onQueryChanged(value),
                ),
              ],
            ),
          ),
        ),
        // Derecha: grid de resultados con su propio scroll.
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 34, 30, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Resultados · ${filtered.length} ${filtered.length == 1 ? 'título' : 'títulos'}',
                  style: GoogleFonts.robotoSerif(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 14),
                Expanded(
                  child: filtered.isEmpty
                      ? _EmptyState(message: widget.emptyMessage)
                      : LayoutBuilder(
                          builder: (context, constraints) {
                            const columns = 4;
                            const gap = 14.0;
                            final cardWidth =
                                (constraints.maxWidth - gap * (columns - 1)) /
                                columns;
                            final imageHeight = cardWidth * 1.5;
                            final aspect = cardWidth / (imageHeight + 27);
                            return GridView.builder(
                              padding: EdgeInsets.zero,
                              itemCount: filtered.length,
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: columns,
                                    crossAxisSpacing: gap,
                                    mainAxisSpacing: 20,
                                    childAspectRatio: aspect,
                                  ),
                              itemBuilder: (context, index) {
                                final item = filtered[index];
                                return _MediaCard(
                                  channel: item,
                                  width: double.infinity,
                                  imageHeight: imageHeight,
                                  landscape: false,
                                  onTap: () => _open(
                                    context,
                                    item,
                                    widget.store,
                                    widget.preview,
                                    repository: widget.catalogRepository,
                                  ),
                                );
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final trimmedLower = query.trim().toLowerCase();
    final filteredBase = widget.items
        .where((item) => matchesTvSearch(item.displayName, query))
        .toList();
    final List<Channel> filtered;
    if (widget.title == 'Buscar' &&
        trimmedLower.length >= 2 &&
        _liveAnimeQuery == trimmedLower &&
        _liveAnimeResults.isNotEmpty) {
      final seen = {
        for (final c in filteredBase) c.displayName.trim().toLowerCase(),
      };
      filtered = [
        ...filteredBase,
        ..._liveAnimeResults.where(
          (a) => seen.add(a.displayName.trim().toLowerCase()),
        ),
      ];
    } else {
      filtered = filteredBase;
    }
    // Búsqueda en TV: teclado a la izquierda + pósters a la derecha (estilo
    // Netflix), ambos visibles sin tener que bajar.
    if (widget.title == 'Buscar' && widget.tv) {
      return _buildTvSearch(filtered);
    }
    // El ancho real disponible sale de LayoutBuilder. Antes se restaba un
    // ancho de rail inventado (180) del ancho de PANTALLA, pero el rail mide
    // 88 colapsado y 208 expandido: al expandirse las celdas quedaban mas
    // cortas que su contenido y recortaban el titulo.
    return LayoutBuilder(
      builder: (context, constraints) =>
          _buildGrid(filtered, constraints.maxWidth),
    );
  }

  Widget _buildGrid(List<Channel> filtered, double availableWidth) {
    final columns = widget.phone
        ? 3
        : (widget.tablet ? 4 : (widget.tv ? 5 : 5));
    final portrait = widget.phone || widget.tablet || widget.tv;
    final padding = widget.phone ? 14.0 : 30.0;
    final gap = widget.phone ? 8.0 : 14.0;
    final gridWidth = availableWidth - (padding * 2);
    final cardWidth = (gridWidth - (gap * (columns - 1))) / columns;
    final cardImageHeight = portrait ? cardWidth * 1.5 : cardWidth * .56;
    final cardAspectRatio = cardWidth / (cardImageHeight + 27);
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              padding,
              widget.phone ? 16 : 34,
              padding,
              20,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.phone) const HourTvLogo(height: 42),
                if (widget.phone) const SizedBox(height: 22),
                Text(
                  widget.title,
                  style: GoogleFonts.robotoSerif(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: widget.phone ? 28 : (widget.tv ? 38 : 34),
                    letterSpacing: -1,
                  ),
                ),
                if (widget.subtitle != null) ...[
                  const SizedBox(height: 5),
                  Text(widget.subtitle!, style: const TextStyle(color: _muted)),
                ],
                // El buscador vive UNICAMENTE en la seccion "Buscar" (con su
                // teclado en TV). Peliculas, Series y Mi lista no lo tienen.
                if (widget.title == 'Buscar') ...[
                  const SizedBox(height: 18),
                  SizedBox(
                    width: widget.phone ? double.infinity : 420,
                    child: TextField(
                      focusNode: _searchFocus,
                      textInputAction: TextInputAction.search,
                      onChanged: (value) => _onQueryChanged(value),
                      onSubmitted: (value) =>
                          _onQueryChanged(value, immediate: true),
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Títulos, géneros o categorías…',
                        hintStyle: const TextStyle(color: _muted),
                        prefixIcon: const Icon(
                          Icons.search_rounded,
                          color: _muted,
                        ),
                        filled: true,
                        fillColor: _surface,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: _line),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(color: _line),
                        ),
                      ),
                    ),
                  ),
                ] else
                  const SizedBox(height: 18),
              ],
            ),
          ),
        ),
        if (filtered.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: _EmptyState(message: widget.emptyMessage),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(padding, 0, padding, 40),
            sliver: SliverGrid.builder(
              itemCount: filtered.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: gap,
                mainAxisSpacing: widget.phone ? 14 : 20,
                childAspectRatio: cardAspectRatio,
              ),
              itemBuilder: (context, index) {
                final item = filtered[index];
                return _MediaCard(
                  channel: item,
                  width: double.infinity,
                  imageHeight: cardImageHeight,
                  landscape: !portrait,
                  onTap: () => _open(
                    context,
                    item,
                    widget.store,
                    widget.preview,
                    repository: widget.catalogRepository,
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(30),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.favorite_border_rounded, color: _muted, size: 48),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: _muted),
            ),
          ],
        ),
      ),
    );
  }
}

class HourTvLogo extends StatelessWidget {
  const HourTvLogo({super.key, this.height = 48, this.compact = false});
  final double height;
  // El rail colapsado (~60px de ancho) no tiene espacio para "Hour" + la
  // pastilla: en ese caso se muestra solo la pastilla "TV".
  final bool compact;

  @override
  Widget build(BuildContext context) {
    // Mismo tratamiento que en movil: "TV" va dentro de una pastilla verde
    // solida. En texto plano la marca se confundia con cualquier titulo.
    final size = height * 0.42;
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (!compact) ...[
            Text(
              'Hour',
              style: GoogleFonts.robotoSerif(
                color: Colors.white,
                fontSize: size,
                height: 1,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.8,
              ),
            ),
            SizedBox(width: size * 0.14),
          ],
          DecoratedBox(
            decoration: BoxDecoration(
              color: _red,
              borderRadius: BorderRadius.circular(size * 0.3),
              boxShadow: [
                BoxShadow(
                  color: _red.withValues(alpha: .45),
                  blurRadius: size * 0.5,
                ),
              ],
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: size * 0.22,
                vertical: size * 0.1,
              ),
              child: Text(
                'TV',
                style: GoogleFonts.robotoSerif(
                  color: const Color(0xFF050505),
                  fontSize: size * 0.82,
                  height: 1,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.4,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Artwork extends StatelessWidget {
  const _Artwork({
    required this.url,
    required this.fit,
    this.cacheWidth = 260,
    this.alignment = Alignment.center,
    this.adaptive = false,
  });
  final String? url;
  final BoxFit fit;
  final Alignment alignment;
  final int cacheWidth;
  final bool adaptive;

  @override
  Widget build(BuildContext context) => AdaptiveArtwork(
    url: url,
    fit: fit,
    alignment: alignment,
    cacheWidth: cacheWidth,
    adaptive: adaptive,
    fallback: const _ArtworkFallback(),
  );
}

class _ArtworkFallback extends StatelessWidget {
  const _ArtworkFallback();
  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF341018), Color(0xFF12080C), Color(0xFF13002B)],
        ),
      ),
      child: const Center(
        child: Icon(
          Icons.play_arrow_rounded,
          color: Color(0x55FFFFFF),
          size: 46,
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    required this.label,
    required this.icon,
    required this.onTap,
  });
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) =>
      _HeroButton(label: label, icon: icon, onTap: onTap, primary: true);
}

class _OutlineButton extends StatelessWidget {
  const _OutlineButton({
    required this.label,
    required this.icon,
    required this.onTap,
  });
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) =>
      _HeroButton(label: label, icon: icon, onTap: onTap, primary: false);
}

/// Boton del hero operable con control remoto: al enfocar muestra un anillo
/// blanco + escala y auto-desplaza para que el hero entre completo a la vista.
class _HeroButton extends StatefulWidget {
  const _HeroButton({
    required this.label,
    required this.icon,
    required this.onTap,
    required this.primary,
  });
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool primary;

  @override
  State<_HeroButton> createState() => _HeroButtonState();
}

class _HeroButtonState extends State<_HeroButton> {
  final _node = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  void _onFocusChange(bool value) {
    if (mounted) setState(() => _focused = value);
    if (!value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_node.hasFocus) return;
      Scrollable.ensureVisible(
        context,
        alignment: .5,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    });
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keys = {
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.gameButtonA,
    };
    if (!keys.contains(event.logicalKey) || widget.onTap == null) {
      return KeyEventResult.ignored;
    }
    widget.onTap!();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final iconOnly = widget.label.isEmpty;
    final bg = widget.primary ? _red : const Color(0x2EFFFFFF);
    final border = _focused
        ? Colors.white
        : (widget.primary ? Colors.transparent : const Color(0x66FFFFFF));
    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      onFocusChange: _onFocusChange,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _focused ? 1.05 : 1,
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            height: 48,
            padding: EdgeInsets.symmetric(horizontal: iconOnly ? 12 : 20),
            constraints: BoxConstraints(minWidth: iconOnly ? 50 : 132),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: border, width: _focused ? 2.5 : 1.4),
              boxShadow: _focused
                  ? const [BoxShadow(color: Color(0x66000000), blurRadius: 14)]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(widget.icon, size: 21, color: Colors.white),
                if (!iconOnly) ...[
                  const SizedBox(width: 9),
                  Text(
                    widget.label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.onTap,
    required this.label,
  });
  final IconData icon;
  final VoidCallback onTap;
  final String label;
  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xAA17171A),
      shape: const CircleBorder(side: BorderSide(color: _line)),
      child: IconButton(
        onPressed: onTap,
        icon: Icon(icon, color: Colors.white),
        tooltip: label,
      ),
    );
  }
}

void _open(
  BuildContext context,
  Channel channel,
  ContentStore store,
  bool preview, {
  CatalogRepository? repository,
}) {
  CatalogDetailNavigator.openDetails(
    context,
    channel,
    repository: repository,
    store: store,
    preview: preview,
  );
}
