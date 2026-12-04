import 'epg_program.dart';
import '../services/subtitles/hourtv_subtitle_track.dart';

/// Tipo de contenido. En vivo = TV en directo; pelicula/serie = bajo demanda (VOD).
enum MediaType { live, movie, series }

/// Codigo ISO de pais -> nombre en español. Usado para agrupar EN VIVO por país.
const Map<String, String> kCountryNames = {
  'co': 'Colombia',
  'mx': 'México',
  'ar': 'Argentina',
  'cl': 'Chile',
  'pe': 'Perú',
  've': 'Venezuela',
  'es': 'España',
  'us': 'Estados Unidos',
  'ec': 'Ecuador',
  'uy': 'Uruguay',
  'py': 'Paraguay',
  'bo': 'Bolivia',
  'cr': 'Costa Rica',
  'pa': 'Panamá',
  'do': 'Rep. Dominicana',
  'gt': 'Guatemala',
  'hn': 'Honduras',
  'sv': 'El Salvador',
  'ni': 'Nicaragua',
  'pr': 'Puerto Rico',
  'cu': 'Cuba',
  'br': 'Brasil',
  'pt': 'Portugal',
  'ca': 'Canadá',
  'gb': 'Reino Unido',
  'uk': 'Reino Unido',
  'fr': 'Francia',
  'it': 'Italia',
  'de': 'Alemania',
  'gq': 'Guinea Ecuatorial',
};

/// Nombre de pais (ingles/español, como llega en group-title de algunas listas)
/// -> codigo ISO, para deducir el pais cuando no hay sufijo en el tvg-id.
const Map<String, String> kCountryNameToCode = {
  'colombia': 'co',
  'argentina': 'ar',
  'mexico': 'mx',
  'méxico': 'mx',
  'chile': 'cl',
  'peru': 'pe',
  'perú': 'pe',
  'venezuela': 've',
  'spain': 'es',
  'españa': 'es',
  'ecuador': 'ec',
  'uruguay': 'uy',
  'paraguay': 'py',
  'bolivia': 'bo',
  'costa rica': 'cr',
  'panama': 'pa',
  'panamá': 'pa',
  'dominican republic': 'do',
  'república dominicana': 'do',
  'guatemala': 'gt',
  'honduras': 'hn',
  'el salvador': 'sv',
  'nicaragua': 'ni',
  'puerto rico': 'pr',
  'cuba': 'cu',
  'brazil': 'br',
  'brasil': 'br',
  'portugal': 'pt',
  'united states': 'us',
  'usa': 'us',
  'estados unidos': 'us',
  'canada': 'ca',
  'canadá': 'ca',
  'united kingdom': 'gb',
  'uk': 'gb',
};

/// Emoji de bandera a partir del codigo ISO de 2 letras.
String countryFlag(String? code) {
  if (code == null || code.length != 2) return '🌎';
  final cc = code.toUpperCase();
  final a = cc.codeUnitAt(0), b = cc.codeUnitAt(1);
  if (a < 65 || a > 90 || b < 65 || b > 90) return '🌎';
  return String.fromCharCode(0x1F1E6 + a - 65) +
      String.fromCharCode(0x1F1E6 + b - 65);
}

class CatalogServerHealth {
  final String status;
  final String? lastError;
  final int? httpCode;
  final int consecutiveFailures;
  final String? firstFailureAt;
  final String? lastSuccessAt;
  final String? lastCheck;
  final String? lastCheckRunId;
  final String? recheckRequestedAt;

  const CatalogServerHealth({
    required this.status,
    this.lastError,
    this.httpCode,
    required this.consecutiveFailures,
    this.firstFailureAt,
    this.lastSuccessAt,
    this.lastCheck,
    this.lastCheckRunId,
    this.recheckRequestedAt,
  });

  factory CatalogServerHealth.fromJson(Map<String, dynamic> json) {
    final status = json['status']?.toString() ?? 'pending';
    if (![
      'pending',
      'active',
      'degraded',
      'down',
      'recovered',
    ].contains(status)) {
      throw FormatException('Invalid health status: $status');
    }

    final rawHttpCode = json['httpCode'];
    if (rawHttpCode != null && rawHttpCode is! int) {
      throw const FormatException('health.httpCode must be an integer');
    }
    final httpCode = rawHttpCode as int?;
    if (httpCode != null && (httpCode < 100 || httpCode > 599)) {
      throw FormatException('Invalid httpCode: $httpCode');
    }

    final rawFailures = json['consecutiveFailures'];
    if (rawFailures != null && rawFailures is! int) {
      throw const FormatException(
        'health.consecutiveFailures must be an integer',
      );
    }
    final consecutiveFailures = rawFailures as int? ?? 0;
    if (consecutiveFailures < 0) {
      throw FormatException(
        'Invalid consecutiveFailures: $consecutiveFailures',
      );
    }

    return CatalogServerHealth(
      status: status,
      lastError: json['lastError']?.toString(),
      httpCode: httpCode,
      consecutiveFailures: consecutiveFailures,
      firstFailureAt: json['firstFailureAt']?.toString(),
      lastSuccessAt: json['lastSuccessAt']?.toString(),
      lastCheck: json['lastCheck']?.toString(),
      lastCheckRunId: json['lastCheckRunId']?.toString(),
      recheckRequestedAt: json['recheckRequestedAt']?.toString(),
    );
  }

  Map<String, dynamic> toJson() {
    final m = <String, dynamic>{
      'status': status,
      'consecutiveFailures': consecutiveFailures,
    };
    if (lastError != null) m['lastError'] = lastError;
    if (httpCode != null) m['httpCode'] = httpCode;
    if (firstFailureAt != null) m['firstFailureAt'] = firstFailureAt;
    if (lastSuccessAt != null) m['lastSuccessAt'] = lastSuccessAt;
    if (lastCheck != null) m['lastCheck'] = lastCheck;
    if (lastCheckRunId != null) m['lastCheckRunId'] = lastCheckRunId;
    if (recheckRequestedAt != null) {
      m['recheckRequestedAt'] = recheckRequestedAt;
    }
    return m;
  }
}

class ChannelServer {
  final String? id;
  final String name;
  final String url;
  final String? language;
  final CatalogServerHealth? health;
  final String? replacementForId;
  final String? replacedById;
  final List<HourTvSubtitleTrack> subtitleTracks;

  const ChannelServer({
    this.id,
    required this.name,
    required this.url,
    this.language,
    this.health,
    this.replacementForId,
    this.replacedById,
    this.subtitleTracks = const [],
  });

  String get effectiveHealthStatus => health?.status ?? 'pending';

  Map<String, dynamic> toJson() {
    final m = <String, dynamic>{
      'name': name,
      'url': url,
      'language': language,
      'subtitles': subtitleTracks.map((track) => track.toJson()).toList(),
    };
    if (id != null) m['id'] = id;
    if (health != null) m['health'] = health!.toJson();
    if (replacementForId != null) m['replacementForId'] = replacementForId;
    if (replacedById != null) m['replacedById'] = replacedById;
    return m;
  }

  factory ChannelServer.fromJson(Map<String, dynamic> json) {
    final rawHealth = json['health'];
    if (rawHealth != null && rawHealth is! Map) {
      throw const FormatException('health must be a JSON object');
    }
    return ChannelServer(
      id: json['id']?.toString(),
      name: json['name']?.toString() ?? '',
      url: json['url']?.toString() ?? '',
      language: json['language']?.toString(),
      health: rawHealth == null
          ? null
          : CatalogServerHealth.fromJson(Map<String, dynamic>.from(rawHealth)),
      replacementForId: json['replacementForId']?.toString(),
      replacedById: json['replacedById']?.toString(),
      subtitleTracks: _subtitleTracksFromJson(
        json['subtitles'] ?? json['subtitleTracks'] ?? json['subtitle_tracks'],
      ),
    );
  }
}

List<HourTvSubtitleTrack> _subtitleTracksFromJson(dynamic value) =>
    (value as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map(
          (item) =>
              HourTvSubtitleTrack.fromJson(Map<String, dynamic>.from(item)),
        )
        .where(
          (track) => track.id.isNotEmpty && (track.url?.isNotEmpty ?? false),
        )
        .toList(growable: false);

class Channel {
  final String name;
  final String url;
  final String? logo;
  final String? group;
  final String? tvgId;
  final String? tvgName;
  String? countryCode; // codigo ISO del pais (para agrupar EN VIVO)
  String? category; // categoria de origen (ej: 'peliculas')
  String? genre; // genero asignado por la lista (deportes, anime...)
  String? forcedType; // 'movie' | 'series' para VOD que no se detecta por URL
  bool isFavorite;
  DateTime? lastWatched;
  // Fraccion 0..1 reproducida la ultima vez (VOD). Null = nunca empezado.
  // Alimenta "Continuar viendo"; no aplica a En Vivo.
  double? progressFraction;
  EpgProgram? currentProgram;
  EpgProgram? nextProgram;
  String? plot;
  String? year;
  String? rating;
  String? duration;
  String? cast; // actores principales, separados por coma (TMDB/Xtream)
  final Map<String, String> castPhotos;
  String? director;
  String? writer;
  String? releaseDate;
  String? backdrop; // imagen horizontal 16:9 para cabeceras (TMDB)
  // User-Agent de la fuente (streams que rechazan el UA por defecto).
  String? userAgent;
  bool hasCatchup; // El canal Xtream permite reproducir programas ya emitidos.
  final List<ChannelServer> servers;
  final List<HourTvSubtitleTrack> subtitleTracks;
  final List<String> categories;
  final bool isFeatured;
  final bool isKidsSafe;
  final String? catalogTitleId;
  final int? episodeNumber;

  int episodeNumberOr(int fallback) {
    if (episodeNumber != null && episodeNumber! > 0) return episodeNumber!;
    if ((tvgId ?? "").startsWith("xuper:") ||
        (tvgId ?? "").startsWith("openplayer:"))
      return fallback;
    final match = RegExp(r"E(\d+)$|:(\d+)$").firstMatch(tvgId ?? "");
    return int.tryParse(match?.group(1) ?? match?.group(2) ?? "") ?? fallback;
  }

  /// TMDB id de la película, o de la serie si es un episodio. Clave de los
  /// subtítulos del repositorio hourtv-subtitles.
  final int? tmdbId;

  bool get isDriftCatalog =>
      (catalogTitleId != null && catalogTitleId!.isNotEmpty) ||
      url.startsWith('catalog://');

  String? get stableTitleId =>
      (catalogTitleId != null && catalogTitleId!.isNotEmpty)
      ? catalogTitleId
      : (url.startsWith('catalog://')
            ? url.replaceFirst('catalog://', '')
            : (tvgId != null && tvgId!.isNotEmpty ? tvgId : null));

  Channel({
    required this.name,
    required this.url,
    this.logo,
    this.group,
    this.tvgId,
    this.tvgName,
    this.countryCode,
    this.category,
    this.genre,
    this.forcedType,
    this.isFavorite = false,
    this.lastWatched,
    this.progressFraction,
    this.currentProgram,
    this.nextProgram,
    this.plot,
    this.year,
    this.rating,
    this.duration,
    this.cast,
    this.castPhotos = const {},
    this.director,
    this.writer,
    this.releaseDate,
    this.backdrop,
    this.userAgent,
    this.hasCatchup = false,
    this.servers = const [],
    this.subtitleTracks = const [],
    this.categories = const [],
    this.isFeatured = false,
    this.isKidsSafe = false,
    this.catalogTitleId,
    this.episodeNumber,
    this.tmdbId,
  });

  factory Channel.fromM3U(
    String name,
    String url,
    Map<String, String> attributes,
  ) {
    return Channel(
      name: name,
      url: url,
      logo: attributes['tvg-logo'],
      group: attributes['group-title'],
      tvgId: attributes['tvg-id'],
      tvgName: attributes['tvg-name'],
      countryCode: _deduceCountry(attributes),
    );
  }

  /// Deduce el pais: primero el sufijo del tvg-id (ej "CaracolTV.co" -> co),
  /// luego el group-title si coincide con un nombre de pais conocido.
  static String? _deduceCountry(Map<String, String> a) {
    final id = a['tvg-id'] ?? '';
    // Formato real de iptv-org: "NombreCanal.<pais>@<calidad>" (ej "12tv.es@SD",
    // "NatureTime.ca@ES"). El código de país va tras el ÚLTIMO punto y antes de @.
    if (id.contains('.')) {
      var suffix = id.split('.').last.toLowerCase();
      final at = suffix.indexOf('@');
      if (at >= 0) suffix = suffix.substring(0, at);
      suffix = suffix.trim();
      if (suffix.length == 2 &&
          RegExp(r'^[a-z]{2}$').hasMatch(suffix) &&
          kCountryNames.containsKey(suffix)) {
        return suffix;
      }
    }
    final g = (a['group-title'] ?? '').toLowerCase().trim();
    if (kCountryNameToCode.containsKey(g)) return kCountryNameToCode[g];
    final country = (a['country'] ?? '').toLowerCase().trim();
    if (country.length == 2 && kCountryNames.containsKey(country)) {
      return country;
    }
    if (kCountryNameToCode.containsKey(country)) {
      return kCountryNameToCode[country];
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'url': url,
    'logo': logo,
    'group': group,
    'tvgId': tvgId,
    'tvgName': tvgName,
    'countryCode': countryCode,
    'category': category,
    'genre': genre,
    'forcedType': forcedType,
    'isFavorite': isFavorite,
    'lastWatched': lastWatched?.toIso8601String(),
    'progressFraction': progressFraction,
    'plot': plot,
    'year': year,
    'rating': rating,
    'duration': duration,
    'cast': cast,
    'castPhotos': castPhotos,
    'director': director,
    'writer': writer,
    'releaseDate': releaseDate,
    'backdrop': backdrop,
    'userAgent': userAgent,
    'hasCatchup': hasCatchup,
    'servers': servers.map((server) => server.toJson()).toList(),
    'subtitles': subtitleTracks.map((track) => track.toJson()).toList(),
    'categories': categories,
    'isFeatured': isFeatured,
    'isKidsSafe': isKidsSafe,
    'catalogTitleId': catalogTitleId,
    'episodeNumber': episodeNumber,
    'tmdbId': tmdbId,
  };

  factory Channel.fromJson(Map<String, dynamic> json) => Channel(
    name: json['name'] ?? '',
    url: json['url'] ?? '',
    logo: json['logo'],
    group: json['group'],
    tvgId: json['tvgId'],
    tvgName: json['tvgName'],
    countryCode: json['countryCode'],
    category: json['category'],
    genre: json['genre'],
    forcedType: json['forcedType'],
    isFavorite: json['isFavorite'] ?? false,
    lastWatched: json['lastWatched'] != null
        ? DateTime.tryParse(json['lastWatched'])
        : null,
    progressFraction: (json['progressFraction'] as num?)?.toDouble(),
    plot: json['plot']?.toString(),
    year: json['year']?.toString(),
    rating: json['rating']?.toString(),
    duration: json['duration']?.toString(),
    cast: json['cast']?.toString(),
    castPhotos:
        (json['castPhotos'] as Map?)?.map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        ) ??
        const {},
    director: json['director']?.toString(),
    writer: json['writer']?.toString(),
    releaseDate: (json['releaseDate'] ?? json['release_date'])?.toString(),
    backdrop: json['backdrop']?.toString(),
    userAgent: json['userAgent']?.toString(),
    hasCatchup: json['hasCatchup'] == true,
    servers: (json['servers'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map(
          (server) => ChannelServer.fromJson(Map<String, dynamic>.from(server)),
        )
        .where((server) => server.url.isNotEmpty)
        .toList(),
    subtitleTracks: _subtitleTracksFromJson(
      json['subtitles'] ?? json['subtitleTracks'] ?? json['subtitle_tracks'],
    ),
    categories: (json['categories'] as List<dynamic>? ?? const [])
        .map((category) => category.toString())
        .where((category) => category.isNotEmpty)
        .toList(),
    isFeatured: json['isFeatured'] == true || json['featured'] == true,
    isKidsSafe: json['isKidsSafe'] == true || json['is_kids_safe'] == true,
    catalogTitleId: json['catalogTitleId']?.toString(),
    episodeNumber: int.tryParse('${json['episodeNumber'] ?? ''}'),
    tmdbId: int.tryParse('${json['tmdbId'] ?? ''}'),
  );

  Channel copyWith({
    String? name,
    String? url,
    String? logo,
    String? group,
    String? tvgId,
    String? tvgName,
    String? countryCode,
    String? category,
    String? genre,
    String? forcedType,
    bool? isFavorite,
    DateTime? lastWatched,
    double? progressFraction,
    EpgProgram? currentProgram,
    EpgProgram? nextProgram,
    String? plot,
    String? year,
    String? rating,
    String? duration,
    String? cast,
    String? director,
    String? writer,
    String? releaseDate,
    String? backdrop,
    String? userAgent,
    bool? hasCatchup,
    List<ChannelServer>? servers,
    List<HourTvSubtitleTrack>? subtitleTracks,
    List<String>? categories,
    bool? isFeatured,
    bool? isKidsSafe,
    String? catalogTitleId,
    int? episodeNumber,
    int? tmdbId,
  }) {
    return Channel(
      name: name ?? this.name,
      url: url ?? this.url,
      logo: logo ?? this.logo,
      group: group ?? this.group,
      tvgId: tvgId ?? this.tvgId,
      tvgName: tvgName ?? this.tvgName,
      countryCode: countryCode ?? this.countryCode,
      category: category ?? this.category,
      genre: genre ?? this.genre,
      forcedType: forcedType ?? this.forcedType,
      isFavorite: isFavorite ?? this.isFavorite,
      lastWatched: lastWatched ?? this.lastWatched,
      progressFraction: progressFraction ?? this.progressFraction,
      currentProgram: currentProgram ?? this.currentProgram,
      nextProgram: nextProgram ?? this.nextProgram,
      plot: plot ?? this.plot,
      year: year ?? this.year,
      rating: rating ?? this.rating,
      duration: duration ?? this.duration,
      cast: cast ?? this.cast,
      castPhotos: castPhotos,
      director: director ?? this.director,
      writer: writer ?? this.writer,
      releaseDate: releaseDate ?? this.releaseDate,
      backdrop: backdrop ?? this.backdrop,
      userAgent: userAgent ?? this.userAgent,
      hasCatchup: hasCatchup ?? this.hasCatchup,
      servers: servers ?? this.servers,
      subtitleTracks: subtitleTracks ?? this.subtitleTracks,
      categories: categories ?? this.categories,
      isFeatured: isFeatured ?? this.isFeatured,
      isKidsSafe: isKidsSafe ?? this.isKidsSafe,
      catalogTitleId: catalogTitleId ?? this.catalogTitleId,
      episodeNumber: episodeNumber ?? this.episodeNumber,
      tmdbId: tmdbId ?? this.tmdbId,
    );
  }

  String? get countryName =>
      countryCode == null ? null : kCountryNames[countryCode];
  String get countryFlagEmoji => countryFlag(countryCode);
  String? get nowTitle => currentProgram?.title;
  String? get nextTitle => nextProgram?.title;
  String? get epgLine {
    final current = currentProgram;
    if (current != null) return '${current.timeRange}  ${current.title}';
    final next = nextProgram;
    if (next != null) return 'Luego ${next.timeRange}  ${next.title}';
    return null;
  }

  /// Nombre limpio para mostrar: sin URLs, sin etiquetas de calidad/estado
  /// entre corchetes [..] ni paréntesis (..). Asi EN VIVO muestra solo el
  /// nombre del canal, como MagisTV/Netflix.
  // Se lee en cada tarjeta, dedupe, orden y recomendación; name/tvgName son
  // finales, así que las 6 regex se ejecutan una sola vez por Channel.
  late final String displayName = _computeDisplayName();

  /// Calcula ya los campos derivados. Llamarlo en el isolate que crea los
  /// Channel: los `late final` viajan calculados al hilo principal y el
  /// primer frame con catálogo no los recalcula para miles de títulos.
  void warmDerivedFields() {
    displayName;
    _urlType;
  }

  static final _bracketsRe = RegExp(r'\s*\[[^\]]*\]');
  static final _parensRe = RegExp(r'\s*\([^)]*\)');
  static final _qualityRe = RegExp(
    r'\b(FHD|UHD|HD|SD|4K|H\.?265|H\.?264|1080p?|720p?|480p?)\b',
    caseSensitive: false,
  );
  static final _separatorsRe = RegExp(r'[•|]+');
  static final _spacesRe = RegExp(r'\s+');
  static final _edgeDashesRe = RegExp(r'^[-–·\s]+|[-–·\s]+$');

  String _computeDisplayName() {
    var n = (tvgName != null && tvgName!.trim().isNotEmpty)
        ? tvgName!.trim()
        : name.trim();
    if (n.startsWith('http://') || n.startsWith('https://')) n = '';
    // Quitar [corchetes] y (paréntesis) completos (calidad, estado, idioma...)
    n = n.replaceAll(_bracketsRe, '');
    n = n.replaceAll(_parensRe, '');
    // Marcadores sueltos de calidad
    n = n.replaceAll(_qualityRe, '');
    n = n.replaceAll(_separatorsRe, ' ');
    n = n.replaceAll(_spacesRe, ' ').trim();
    n = n.replaceAll(_edgeDashesRe, '').trim();
    if (n.isEmpty) {
      final base = name.trim();
      return (base.isEmpty || base.startsWith('http')) ? 'Canal' : base;
    }
    return n;
  }

  String get displayGroup => group ?? 'Sin categoría';

  /// Detecta si es TV en vivo, pelicula o serie SOLO por la ruta del stream.
  MediaType get type {
    if (forcedType == 'movie') return MediaType.movie;
    if (forcedType == 'series') return MediaType.series;
    return _urlType;
  }

  // `type` se consulta miles de veces por frame; url es final, así que su
  // clasificación (toLowerCase + contains) se hace una sola vez.
  late final MediaType _urlType = () {
    if (url.startsWith('hourtv-series:')) return MediaType.series;
    final u = url.toLowerCase();
    if (u.contains('/movie/') || u.contains('/movies/')) return MediaType.movie;
    if (u.contains('/series/')) return MediaType.series;
    return MediaType.live;
  }();

  /// Nombre base de la serie sin el sufijo de temporada/episodio.
  String get seriesTitle {
    var n = displayName;
    n = n.replaceAll(
      RegExp(r'\s*[\(\[]?S\d{1,2}\s*E\d{1,3}[\)\]]?', caseSensitive: false),
      '',
    );
    n = n.replaceAll(RegExp(r'\s*\d{1,2}x\d{1,3}', caseSensitive: false), '');
    n = n.replaceAll(RegExp(r'\s*-\s*$'), '');
    return n.trim().isEmpty ? displayName : n.trim();
  }
}
