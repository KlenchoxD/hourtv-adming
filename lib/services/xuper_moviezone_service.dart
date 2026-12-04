import 'xuper_metadata_overrides.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../models/channel.dart';
import 'embed_resolver.dart';
import 'extraction_engine.dart';

typedef XuperEmbedResolver =
    Future<EmbedResolution> Function(
      String embedUrl, {
      http.Client? client,
      ExtractionRequest? request,
      Map<String, String> requestHeaders,
    });

class XuperEpisodeCatalog {
  final List<int> seasons;
  final List<Channel> episodes;

  const XuperEpisodeCatalog({required this.seasons, required this.episodes});
}

class XuperPlaybackException implements Exception {
  final String message;
  const XuperPlaybackException(this.message);

  @override
  String toString() => message;
}

/// MovieZone catalog and playback connector used by the XuperTV desktop app.
/// Credentials are not needed or persisted: only the public API's content IDs
/// are sent, and resolved URLs are held for the current playback session.
class XuperMovieZoneService {
  XuperMovieZoneService._();

  static const apiOrigin = 'https://lamovie.org';
  static const _apiRoot = '$apiOrigin/wp-api/v1';
  static const _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';
  static const _maxResponseBytes = 8 * 1024 * 1024;
  static const _apiTimeout = Duration(seconds: 15);

  static bool isInternalUrl(String value) =>
      Uri.tryParse(value)?.scheme == 'xuper';

  static String? contentIdFromInternalUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'xuper' || uri.host != 'title') {
      return null;
    }
    if (uri.pathSegments.length != 1) return null;
    return Uri.decodeComponent(uri.pathSegments.single);
  }

  static String internalUrlForContentId(String contentId) =>
      'xuper://title/${Uri.encodeComponent(contentId)}';

  static String? _postId(String contentId) {
    final parts = contentId.split(':');
    if (parts.length != 3 || parts[0] != 'xuper') return null;
    if (!const {
      'movies',
      'tvshows',
      'animes',
      'novels',
      'episode',
    }.contains(parts[1])) {
      return null;
    }
    final id = parts[2].trim();
    return id.isEmpty ? null : id;
  }

  static String? seriesIdFromContentId(String contentId) {
    final parts = contentId.split(':');
    if (parts.length != 3 ||
        parts[0] != 'xuper' ||
        !const {'tvshows', 'animes', 'novels'}.contains(parts[1]) ||
        parts[2].trim().isEmpty) {
      return null;
    }
    return parts[2].trim();
  }

  static Future<XuperEpisodeCatalog> fetchEpisodes(
    String seriesContentId, {
    Map<String, dynamic> overrides = const {},
    http.Client? client,
  }) async {
    final seriesId = seriesIdFromContentId(seriesContentId);
    if (seriesId == null) {
      throw const XuperPlaybackException(
        'El identificador de serie no es válido.',
      );
    }
    final firstPage = await _fetchEpisodePage(seriesId, 1, client: client);
    final data = _map(firstPage['data']);
    final seasons = _readSeasons(data?['seasons']);
    final requestedSeasons = seasons.isEmpty ? const [1] : seasons;

    final ownedClient = client == null;
    final sharedClient = client ?? http.Client();
    try {
      final seasonResults = await Future.wait(
        requestedSeasons.map((season) async {
          final page = season == 1
              ? firstPage
              : await _fetchEpisodePage(
                  seriesId, season, client: sharedClient);
          final seasonData = _map(page['data']);
          final initialPosts = seasonData?['posts'];
          if (initialPosts is! List) return <Channel>[];
          final posts = List<dynamic>.from(initialPosts);
          final pagination = _map(seasonData?['pagination']);
          final pages = _int(pagination?['last_page']) ?? 1;
          if (pages > 100) {
            throw const XuperPlaybackException(
                'Demasiadas páginas de episodios.');
          }
          if (pages > 1) {
            final extraPages = await Future.wait([
              for (var p = 2; p <= pages; p++)
                _fetchEpisodePage(seriesId, season,
                    client: sharedClient, page: p),
            ]);
            for (final extra in extraPages) {
              final extraPosts = _map(extra['data'])?['posts'];
              if (extraPosts is! List) {
                throw const XuperPlaybackException(
                    'Página de episodios inválida.');
              }
              posts.addAll(extraPosts);
            }
          }
          final episodeOverrides = XuperMetadataOverrides.read(
            XuperMetadataOverrides.read(
              overrides[seriesContentId],
            )['episodes'],
          );
          return <Channel>[
            for (var index = 0; index < posts.length; index++)
              if (_map(posts[index]) case final episode?
                  when _text(episode['_id']) != null)
                XuperMetadataOverrides.applyEpisode(
                  Channel(
                    name: _text(episode['title']) ??
                        'Episodio ${_int(episode['episode_number']) ?? index + 1}',
                    url: internalUrlForContentId(
                        'xuper:episode:${_text(episode['_id'])}'),
                    logo: _imageUrl(
                          _map(
                            episode['images'] is List &&
                                    (episode['images'] as List).isNotEmpty
                                ? (episode['images'] as List).first
                                : episode['images'],
                          )?['still'],
                        ) ??
                        (_text(episode['still_path']) == null
                            ? null
                            : 'https://image.tmdb.org/t/p/w500${episode['still_path']}'),
                    group: 'T$season',
                    tvgId: 'xuper:episode:${_text(episode['_id'])}',
                    episodeNumber:
                        _int(episode['episode_number']) ?? index + 1,
                    tvgName: _text(episode['title']) ??
                        'Episodio ${_int(episode['episode_number']) ?? index + 1}',
                    category: 'xuper',
                    forcedType: 'series',
                    duration: _duration(episode['runtime']),
                    plot: _text(episode['overview'] ?? episode['synopsis']),
                    servers: [
                      ChannelServer(
                        name: 'MovieZone',
                        url: internalUrlForContentId(
                            'xuper:episode:${_text(episode['_id'])}'),
                      ),
                    ],
                  ),
                  episodeOverrides,
                ),
          ];
        }),
      );
      final allEpisodes = seasonResults.expand((e) => e).toList();
      return XuperEpisodeCatalog(
        seasons: requestedSeasons,
        episodes: List<Channel>.unmodifiable(
          allEpisodes..sort((a, b) {
            final sa = _int((a.group ?? '').replaceFirst('T', '')) ?? 1;
            final sb = _int((b.group ?? '').replaceFirst('T', '')) ?? 1;
            return sa != sb
                ? sa.compareTo(sb)
                : a.episodeNumberOr(1).compareTo(b.episodeNumberOr(1));
          }),
        ),
      );
    } finally {
      if (ownedClient) sharedClient.close();
    }
  }

  static Future<ResolvedStream> resolveInternalUrl(
    String internalUrl, {
    http.Client? client,
    ExtractionRequest? request,
    XuperEmbedResolver? embedResolver,
  }) async {
    final contentId = contentIdFromInternalUrl(internalUrl);
    if (contentId == null) {
      throw const XuperPlaybackException(
        'El identificador de reproducción no es válido.',
      );
    }
    return resolveContentId(
      contentId,
      client: client,
      request: request,
      embedResolver: embedResolver,
    );
  }

  static Future<ResolvedStream> resolveContentId(
    String contentId, {
    http.Client? client,
    ExtractionRequest? request,
    XuperEmbedResolver? embedResolver,
  }) async {
    final postId = _postId(contentId);
    if (postId == null) {
      throw const XuperPlaybackException(
        'El identificador de contenido no es válido.',
      );
    }
    final ownedClient = client == null;
    final activeClient = client ?? http.Client();
    try {
      final playerUri = Uri.parse(
        '$_apiRoot/player',
      ).replace(queryParameters: {'postId': postId, 'demo': '0'});
      final playerData = await _getJson(
        activeClient,
        playerUri,
        referer: '$apiOrigin/',
      );
      final embeds = _map(playerData['data'])?['embeds'];
      if (embeds is! List || embeds.isEmpty) {
        throw const XuperPlaybackException(
          'MovieZone no publicó servidores para este título.',
        );
      }

      final candidates = <Uri>[];
      for (final raw in embeds) {
        final embed = _map(raw);
        final uri = _safeHttpsUri(_text(embed?['url']));
        if (uri != null) candidates.add(uri);
      }
      candidates.sort((a, b) {
        int priority(Uri uri) =>
            _isHostOrSubdomain(uri.host, 'vimeos.net') ||
                _isHostOrSubdomain(uri.host, 'videoapp.zip')
            ? 0
            : 1;
        return priority(a).compareTo(priority(b));
      });
      if (candidates.isEmpty) {
        throw const XuperPlaybackException(
          'MovieZone devolvió servidores con direcciones no válidas.',
        );
      }

      final resolver = embedResolver ?? EmbedResolver.resolveForPlayback;
      for (final candidate in candidates) {
        if (request?.isCancelled == true) {
          throw const XuperPlaybackException(
            'Se canceló la resolución del vídeo.',
          );
        }
        final target = await _unwrapVideoApp(
          candidate,
          activeClient,
          request: request,
        );
        if (target == null) continue;
        final direct = _directStream(target);
        if (direct != null) {
          debugPrint('[XuperPlayback] direct_stream host=${direct.host}');
          return ResolvedStream(direct.toString(), {
            'User-Agent': _userAgent,
            'Referer': '$apiOrigin/',
          });
        }
        final result = await resolver(
          target.toString(),
          client: activeClient,
          request: request,
          requestHeaders: {'Referer': '$apiOrigin/'},
        );
        final stream = result.stream;
        if (stream == null || _safeHttpsUri(stream.url) == null) continue;
        debugPrint(
          '[XuperPlayback] embed_resolved host=${Uri.parse(stream.url).host}',
        );
        return stream;
      }
      throw const XuperPlaybackException(
        'No se pudo resolver una fuente reproducible para este título.',
      );
    } on XuperPlaybackException {
      rethrow;
    } catch (error) {
      debugPrint('[XuperPlayback] resolve_failed type=${error.runtimeType}');
      throw const XuperPlaybackException(
        'MovieZone no pudo resolver la reproducción. Inténtalo de nuevo.',
      );
    } finally {
      if (ownedClient) activeClient.close();
    }
  }

  static Future<Uri?> _unwrapVideoApp(
    Uri embed,
    http.Client client, {
    ExtractionRequest? request,
  }) async {
    if (!_isHostOrSubdomain(embed.host, 'videoapp.zip')) return embed;
    try {
      final response = await client
          .get(
            embed,
            headers: {
              'User-Agent': _userAgent,
              'Referer': '$apiOrigin/',
              'Accept': 'text/html,application/xhtml+xml,*/*',
            },
          )
          .timeout(_apiTimeout);
      final responseUri = response.request?.url ?? embed;
      if (request?.isCancelled == true ||
          response.statusCode != 200 ||
          response.bodyBytes.length > _maxResponseBytes ||
          responseUri.scheme != 'https' ||
          responseUri.userInfo.isNotEmpty) {
        return null;
      }
      final frame = html_parser
          .parse(response.body)
          .querySelector('iframe')
          ?.attributes['src'];
      final frameUri = frame == null ? null : responseUri.resolve(frame);
      return frameUri == null ? null : _safeHttpsUri(frameUri.toString());
    } catch (_) {
      return null;
    }
  }

  static Uri? _directStream(Uri uri) {
    final path = uri.path.toLowerCase();
    return path.endsWith('.m3u8') || path.endsWith('.mp4') ? uri : null;
  }

  static Future<Map<String, dynamic>> _fetchEpisodePage(
    String seriesId,
    int season, {
    int page = 1,
    http.Client? client,
  }) async {
    final ownedClient = client == null;
    final activeClient = client ?? http.Client();
    try {
      final uri = Uri.parse('$_apiRoot/single/episodes/list').replace(
        queryParameters: {
          '_id': seriesId,
          'season': '$season',
          'page': '$page',
          'postsPerPage': '100',
        },
      );
      return await _getJson(activeClient, uri, referer: '$apiOrigin/');
    } finally {
      if (ownedClient) activeClient.close();
    }
  }

  static Future<Map<String, dynamic>> _getJson(
    http.Client client,
    Uri uri, {
    required String referer,
  }) async {
    if (uri.scheme != 'https' || uri.host != 'lamovie.org') {
      throw const XuperPlaybackException(
        'La dirección MovieZone no es segura.',
      );
    }
    final response = await client
        .get(
          uri,
          headers: {
            'User-Agent': _userAgent,
            'Referer': referer,
            'Accept': 'application/json,text/plain,*/*',
            'Accept-Language': 'es-ES,es;q=0.9,en;q=0.8',
          },
        )
        .timeout(_apiTimeout);
    final finalUri = response.request?.url;
    if (finalUri != null && !_isMovieZoneApiUri(finalUri)) {
      throw const XuperPlaybackException(
        'MovieZone redirigió la solicitud a una dirección no permitida.',
      );
    }
    if (response.statusCode != 200 ||
        response.bodyBytes.length > _maxResponseBytes) {
      throw XuperPlaybackException(
        'MovieZone respondió HTTP ${response.statusCode} al cargar el contenido.',
      );
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final body = _map(decoded);
    if (body == null) {
      throw const XuperPlaybackException(
        'MovieZone devolvió una respuesta inválida.',
      );
    }
    return body;
  }

  static Uri? _safeHttpsUri(String? value) {
    if (value == null) return null;
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return uri;
  }

  static bool _isMovieZoneApiUri(Uri uri) =>
      uri.scheme == 'https' &&
      const {
        'lamovie.org',
        'www.lamovie.org',
      }.contains(uri.host.toLowerCase()) &&
      uri.userInfo.isEmpty;

  static bool _isHostOrSubdomain(String host, String domain) {
    final normalized = host.toLowerCase();
    return normalized == domain || normalized.endsWith('.$domain');
  }

  static List<int> _readSeasons(dynamic raw) {
    if (raw is! List) return const [];
    final values = <int>{};
    for (final item in raw) {
      final season = int.tryParse(item.toString());
      if (season != null && season > 0 && season <= 100) values.add(season);
    }
    final result = values.toList()..sort();
    return result;
  }

  static Map<String, dynamic>? _map(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : null;

  static String? _text(dynamic value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static int? _int(dynamic value) => int.tryParse(value?.toString() ?? '');

  static String? _duration(dynamic value) {
    final minutes = _int(value);
    return minutes == null || minutes <= 0 ? null : '$minutes min';
  }

  static String? _imageUrl(dynamic value) {
    final text = _text(value);
    if (text == null) return null;
    final uri = Uri.tryParse(text);
    if (uri?.hasAuthority == true) return uri.toString();
    final path = text.startsWith('/') ? text : '/$text';
    return 'https://lamovie.org/wp-content/uploads$path';
  }
}
