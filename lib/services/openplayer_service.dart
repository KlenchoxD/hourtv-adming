import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/channel.dart';
import 'xuper_metadata_overrides.dart';

class OpenPlayerService {
  static bool isEmbed(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'openplayer.sbs' &&
        uri.userInfo.isEmpty &&
        RegExp(
          r'^/e/(movie|tv|anime|novel|channel)/[A-Za-z0-9_-]+(?:/\d+/\d+)?$',
        ).hasMatch(uri.path);
  }

  static String? seriesSource(Channel channel) {
    for (final value in [channel.url, ...channel.servers.map((s) => s.url)]) {
      if (RegExp(
        r'^openplayer://series/(tv|anime|novel)/\d+$',
      ).hasMatch(value)) {
        return value;
      }
    }
    return null;
  }

  static Future<List<Channel>> episodes(
    String source, {
    http.Client? client,
    Map<String, dynamic> overrides = const {},
  }) async {
    final match = RegExp(
      r'^openplayer://series/(tv|anime|novel)/(\d+)$',
    ).firstMatch(source);
    if (match == null) {
      throw const FormatException('Serie OpenPlayer no válida');
    }
    final kind = match.group(1)!, id = match.group(2)!;
    final owned = client == null, active = client ?? http.Client();
    try {
      final response = await active
          .get(Uri.parse('https://openplayer.sbs/api/$kind/$id'))
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200 ||
          response.bodyBytes.length > 8 * 1024 * 1024) {
        throw const FormatException('OpenPlayer no disponible');
      }
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is! Map || '${body['id']}' != id || body['episodes'] is! List) {
        throw const FormatException('Respuesta OpenPlayer inválida');
      }
      final result = <Channel>[], seen = <String>{};
      for (final raw in body['episodes']) {
        if (raw is! Map) continue;
        final season = int.tryParse('${raw['season']}'),
            number = int.tryParse('${raw['episode']}');
        final url = '${raw['embed'] ?? ''}';
        if (season == null ||
            number == null ||
            season < 1 ||
            number < 1 ||
            !isEmbed(url) ||
            Uri.parse(url).path != '/e/$kind/$id/$season/$number') {
          continue;
        }
        final episodeId = 'openplayer:episode:$kind:$id:$season:$number';
        if (!seen.add(episodeId)) continue;
        result.add(
          XuperMetadataOverrides.applyEpisode(
            Channel(
              name: '${raw['name'] ?? 'Episodio $number'}',
              url: url,
              logo: raw['img']?.toString(),
              tvgId: episodeId,
              tmdbId: int.tryParse(id),
              episodeNumber: number,
              group: 'T$season',
              forcedType: 'series',
              servers: [ChannelServer(name: 'OpenPlayer', url: url)],
            ),
            overrides,
          ),
        );
      }
      return result;
    } finally {
      if (owned) active.close();
    }
  }

  static List<Channel> attachEpisodes(
    List<Channel> primary,
    List<Channel> backup,
  ) {
    String key(Channel ep) =>
        '${RegExp(r'\d+').firstMatch(ep.group ?? 'T1')?.group(0) ?? '1'}:${ep.episodeNumberOr(0)}';
    final index = {for (final ep in backup) key(ep): ep};
    return primary.map((ep) {
      final match = index[key(ep)];
      if (match == null) return ep;
      final urls = {ep.url, ...ep.servers.map((s) => s.url)};
      return ep.copyWith(
        servers: [
          ...ep.servers,
          ...match.servers.where((s) => !urls.contains(s.url)),
        ],
      );
    }).toList();
  }
}
