import 'dart:convert';
import 'package:http/http.dart' as http;

class ChartTrack {
  const ChartTrack(this.rank, this.id, this.title, this.artist, this.page);
  final int rank;
  final String id, title, artist;
  final Uri? page;
}

enum ChartSource { appleMusic, listenBrainz }

class MusicChart {
  MusicChart(this.region, this.source, this.updated, Iterable<ChartTrack> items)
    : items = List.unmodifiable(items);
  final String region;
  final ChartSource source;
  final String updated;
  final List<ChartTrack> items;
}

/// User-requested public chart feeds, not personalized listening history.
/// No keys, redirects, tokens, device location or IP lookup.
class PublicMusicCharts {
  PublicMusicCharts({
    http.Client Function()? clientFactory,
    this.timeout = const Duration(seconds: 10),
  }) : _clientFactory = clientFactory ?? http.Client.new;
  final http.Client Function() _clientFactory;
  final Duration timeout;
  final _cache = <String, (DateTime, MusicChart)>{};
  bool _busy = false;
  static const global = 'GLOBAL';
  static String? normalizeRegion(String value) {
    final region = value.trim().toUpperCase();
    return region == global || RegExp(r'^[A-Z]{2}$').hasMatch(region)
        ? region
        : null;
  }

  Future<MusicChart?> fetch(String requestedRegion) async {
    final region = normalizeRegion(requestedRegion);
    if (region == null) return null;
    final cached = _cache[region];
    if (cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(minutes: 30))
      return cached.$2;
    if (_busy) return null;
    _busy = true;
    http.Client? client;
    try {
      client = _clientFactory();
      final isGlobal = region == global;
      final uri =
          isGlobal
              ? Uri.https(
                'api.listenbrainz.org',
                '/1/stats/sitewide/recordings',
                {'range': 'week', 'count': '20'},
              )
              : Uri.https(
                'rss.marketingtools.apple.com',
                '/api/v2/${region.toLowerCase()}/music/most-played/25/songs.json',
              );
      final request =
          http.Request('GET', uri)
            ..followRedirects = false
            ..headers['User-Agent'] =
                'TuneHub/0.1 (https://github.com/blueboy-tm/tunehub)'
            ..headers['Accept'] = 'application/json';
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode != 200) return null;
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(timeout)) {
        if (bytes.length + chunk.length > 256 * 1024) return null;
        bytes.addAll(chunk);
      }
      final data = jsonDecode(utf8.decode(bytes));
      if (data is! Map) return null;
      final feed = isGlobal ? data['payload'] : data['feed'];
      if (feed is! Map) return null;
      if (!isGlobal &&
          (feed['country'] is! String ||
              (feed['country'] as String).toUpperCase() != region))
        return null;
      if (isGlobal && feed['range'] != 'week') return null;
      final rows = isGlobal ? feed['recordings'] : feed['results'];
      if (rows is! List) return null;
      final items = <ChartTrack>[];
      final seen = <String>{};
      for (final (i, row) in rows.take(25).indexed) {
        if (row is! Map) continue;
        final id = isGlobal ? row['recording_mbid'] : row['id'];
        final title = isGlobal ? row['track_name'] : row['name'];
        final artist = isGlobal ? row['artist_name'] : row['artistName'];
        if (id is! String ||
            id.isEmpty ||
            id.length > 128 ||
            title is! String ||
            title.trim().isEmpty ||
            title.length > 250 ||
            artist is! String ||
            artist.trim().isEmpty ||
            artist.length > 250 ||
            !seen.add(id))
          continue;
        Uri? page;
        if (!isGlobal && row['url'] is String) {
          final u = Uri.tryParse(row['url'] as String);
          if (u != null &&
              u.scheme == 'https' &&
              u.host == 'music.apple.com' &&
              u.userInfo.isEmpty &&
              u.port == 443)
            page = u;
        }
        items.add(ChartTrack(i + 1, id, title, artist, page));
      }
      if (items.isEmpty) return null;
      final updated =
          isGlobal && feed['last_updated'] is int
              ? DateTime.fromMillisecondsSinceEpoch(
                (feed['last_updated'] as int) * 1000,
                isUtc: true,
              ).toIso8601String()
              : feed['updated'] is String &&
                  (feed['updated'] as String).length <= 100
              ? feed['updated'] as String
              : '';
      final result = MusicChart(
        region,
        isGlobal ? ChartSource.listenBrainz : ChartSource.appleMusic,
        updated,
        items,
      );
      if (_cache.length >= 16) _cache.remove(_cache.keys.first);
      _cache[region] = (DateTime.now(), result);
      return result;
    } catch (_) {
      return null;
    } finally {
      client?.close();
      _busy = false;
    }
  }
}
