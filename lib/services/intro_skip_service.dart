import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// A skip interval for an opening or ending in an episode.
class SkipInterval {
  final double startTime;
  final double endTime;
  final String type; // "op" or "ed"

  const SkipInterval({
    required this.startTime,
    required this.endTime,
    required this.type,
  });

  Duration get startDuration =>
      Duration(milliseconds: (startTime * 1000).round());
  Duration get endDuration => Duration(milliseconds: (endTime * 1000).round());
  double get lengthSeconds => endTime - startTime;
}

/// Queries AniSkip for anime intro/outro timestamps and falls back to
/// learned skip positions for non-anime series.
class IntroSkipService {
  IntroSkipService._();
  static final instance = IntroSkipService._();

  static const _aniskipBase = 'https://api.aniskip.com/v2';
  static const _anilistApi = 'https://graphql.anilist.co';
  static const _prefsPrefix = 'hourtv.intro_skip.';
  static const _timeout = Duration(seconds: 8);

  final _malIdCache = <int, int?>{};
  final _skipCache = <String, List<SkipInterval>>{};

  /// Fetch skip intervals for an anime episode using AniList ID.
  Future<List<SkipInterval>> getAnimeSkips({
    required int anilistId,
    required int episode,
    double episodeLength = 0,
  }) async {
    final key = 'al:$anilistId:$episode';
    final cached = _skipCache[key];
    if (cached != null) return cached;

    try {
      final malId = await _getMalId(anilistId);
      if (malId == null) return const [];

      final url = '$_aniskipBase/skip-times/$malId/$episode'
          '?types=op&types=ed&episodeLength=$episodeLength';

      final response = await http
          .get(Uri.parse(url), headers: const {'Accept': 'application/json'})
          .timeout(_timeout);
      if (response.statusCode != 200) return const [];

      final json = jsonDecode(response.body) as Map<String, dynamic>;
      if (json['found'] != true) return const [];

      final results = (json['results'] as List?) ?? const [];
      final intervals = <SkipInterval>[
        for (final r in results.whereType<Map>())
          if (r['interval'] is Map)
            SkipInterval(
              startTime:
                  (r['interval']['startTime'] as num?)?.toDouble() ?? 0,
              endTime:
                  (r['interval']['endTime'] as num?)?.toDouble() ?? 0,
              type: (r['skipType'] as String?) ?? '',
            ),
      ];
      _skipCache[key] = intervals;
      return intervals;
    } catch (e) {
      debugPrint('[IntroSkip] aniskip_failed: $e');
      return const [];
    }
  }

  /// Map AniList ID → MAL ID via AniList's GraphQL API.
  Future<int?> _getMalId(int anilistId) async {
    if (_malIdCache.containsKey(anilistId)) return _malIdCache[anilistId];
    try {
      final response = await http
          .post(
            Uri.parse(_anilistApi),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({
              'query': 'query(\$id:Int){Media(id:\$id,type:ANIME){idMal}}',
              'variables': {'id': anilistId},
            }),
          )
          .timeout(_timeout);
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final malId =
          ((data['data'] as Map?)?['Media'] as Map?)?['idMal'] as int?;
      _malIdCache[anilistId] = malId;
      return malId;
    } catch (e) {
      debugPrint('[IntroSkip] mal_id_lookup_failed: $e');
      return null;
    }
  }

  // ── Learned skips for non-anime series ──

  /// Record where the user skipped to, to learn the intro end for a series.
  Future<void> recordSkip({
    required String seriesKey,
    required double skipToSeconds,
  }) async {
    if (skipToSeconds < 20 || skipToSeconds > 300) return;
    final prefs = await SharedPreferences.getInstance();
    final key = '${_prefsPrefix}learned.$seriesKey';
    final raw = prefs.getStringList(key) ?? [];
    raw.add(skipToSeconds.toStringAsFixed(1));
    // Keep last 5 data points.
    while (raw.length > 5) {
      raw.removeAt(0);
    }
    await prefs.setStringList(key, raw);
  }

  /// Get the learned intro end time for a non-anime series.
  /// Returns a position only after 2+ consistent skip data points.
  Future<double?> getLearnedIntroEnd(String seriesKey) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '${_prefsPrefix}learned.$seriesKey';
    final raw = prefs.getStringList(key) ?? [];
    if (raw.length < 2) return null;
    final values = raw
        .map((s) => double.tryParse(s))
        .whereType<double>()
        .toList()
      ..sort();
    if (values.length < 2) return null;
    // Use median.
    return values[values.length ~/ 2];
  }
}
