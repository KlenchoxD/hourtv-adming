import '../models/channel.dart';

class ProviderChannelMerge {
  static String title(String value) {
    var text = value.toLowerCase().replaceAll(RegExp(r'\s*\(\d{4}\)\s*$'), '');
    const accents = {
      'á': 'a',
      'é': 'e',
      'í': 'i',
      'ó': 'o',
      'ú': 'u',
      'ü': 'u',
      'ñ': 'n',
    };
    accents.forEach((key, value) => text = text.replaceAll(key, value));
    return text.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
  }

  static String? key(Channel ch) {
    if (ch.type == MediaType.live) return 'live|${title(ch.name)}';
    if (!RegExp(r'^\d{4}$').hasMatch(ch.year ?? '')) return null;
    return '${ch.type}|${ch.year}|${title(ch.name)}';
  }

  static List<Channel> merge(List<Channel> base, List<Channel> incoming) {
    final output = List<Channel>.from(base), index = <String, Set<int>>{};
    List<String> keys(Channel ch) => [
      if (ch.tmdbId != null && ch.type != MediaType.live)
        '${ch.type}|tmdb:${ch.tmdbId}',
      if (key(ch) != null) key(ch)!,
    ];
    void indexItem(Channel item, int i) {
      for (final k in keys(item)) {
        (index[k] ??= {}).add(i);
      }
    }

    for (var i = 0; i < output.length; i++) {
      indexItem(output[i], i);
    }
    for (final item in incoming) {
      final matches = <int>{for (final k in keys(item)) ...?index[k]};
      if (matches.length == 1) {
        final i = matches.single,
            old = output[i],
            urls = {old.url, ...old.servers.map((s) => s.url)};
        final extras = [
          if (item.url.startsWith('xuper://') ||
              item.url.startsWith('https://openplayer.sbs/e/'))
            ChannelServer(
              name: item.url.startsWith('xuper:') ? 'MovieZone' : 'OpenPlayer',
              url: item.url,
            ),
          ...item.servers,
        ];
        output[i] = old.copyWith(
          servers: [...old.servers, ...extras.where((s) => urls.add(s.url))],
        );
      } else {
        final i = output.length;
        output.add(item);
        indexItem(item, i);
      }
    }
    return output;
  }

  static List<Channel> coalesceLive(List<Channel> values) {
    final extra = values
        .where(
          (ch) =>
              ch.type == MediaType.live &&
              ch.url.startsWith('https://openplayer.sbs/e/'),
        )
        .toList();
    return merge(values.where((ch) => !extra.contains(ch)).toList(), extra);
  }
}
