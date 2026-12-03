import '../models/channel.dart';

/// Published editorial corrections keyed by provider IDs, independent of snapshots.
class XuperMetadataOverrides {
  static Map<String, dynamic> read(dynamic raw) =>
      raw is Map ? Map<String, dynamic>.from(raw) : const {};

  static Channel applyTitle(Channel item, Map<String, dynamic> overrides) {
    final patch = read(read(overrides[item.tvgId])['title']);
    if (patch.isEmpty) return item;
    String? value(String key, String? fallback) =>
        patch.containsKey(key) ? patch[key]?.toString() : fallback;
    // fromJson permits explicit empty image/synopsis values (copyWith cannot clear).
    return Channel.fromJson({
      ...item.toJson(),
      'name': value('title', item.name),
      'logo': value('poster', item.logo),
      'backdrop': value('backdrop', item.backdrop),
      'plot': value('plot', item.plot),
      'duration': value('duration', item.duration),
      'year': value('year', item.year),
      'genre': value('genre', item.genre),
      if (patch.containsKey('genre'))
        'categories': value(
          'genre',
          '',
        )!.split(',').map((v) => v.trim()).where((v) => v.isNotEmpty).toList(),
    });
  }

  static Channel applyEpisode(Channel item, Map<String, dynamic> overrides) {
    final patch = read(overrides[item.tvgId]);
    if (patch.isEmpty) return item;
    final number = int.tryParse('${patch['number']}');
    final season = int.tryParse('${patch['season']}');
    return Channel.fromJson({
      ...item.toJson(),
      if (number != null && number > 0) 'episodeNumber': number,
      if (season != null && season > 0) 'group': 'T$season',
      for (final entry in const {
        'title': 'name',
        'poster': 'logo',
        'plot': 'plot',
        'duration': 'duration',
      }.entries)
        if (patch.containsKey(entry.key))
          entry.value: patch[entry.key]?.toString(),
    });
  }
}
