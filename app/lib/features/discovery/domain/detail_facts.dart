import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';

/// Only exact, currently enabled root facts. A related album or alternate
/// recording is not a metadata donor for the selected entity.
Iterable<Map> detailFacts(MusicItem item, Map? sources, List<String> priority,
    Set<String> enabled) sync* {
  for (final provider in priority.where(enabled.contains)) {
    final url = item.links[provider];
    if (url == null) continue;
    for (final entry in (sources ?? {}).entries) {
      final row = entry.value;
      if (entry.key.toString().startsWith('$provider:') &&
          row is Map && row['url'] == url) {
        yield row;
      }
    }
    final facts = item.source['source_rows'];
    if (facts is Map && facts[url] is Map) yield facts[url] as Map;
  }
}

class DetailFacts {
  const DetailFacts({this.date, this.durationMs, this.trackCount, this.isrc, this.album});
  final String? date, isrc, album;
  final int? durationMs, trackCount;

  factory DetailFacts.read(MusicItem item, Map? sources, List<String> priority,
      Set<String> enabled) {
    String? date, isrc, album;
    int? duration, count;
    int? positive(Object? v) => v is int && v > 0 ? v : null;
    for (final row in detailFacts(item, sources, priority, enabled)) {
      final metadata = row['metadata'];
      final meta = metadata is Map ? metadata : const {};
      if (item.kind != MusicKind.artist) {
        date ??= releaseSortDate(row['release_date']) ?? releaseSortDate(row['year']);
        duration ??= positive(row['duration_ms']);
      }
      if (item.kind == MusicKind.album) {
        count ??= positive(row['trackCount']) ?? positive(row['track_count']) ??
            positive(row['totalTracks']) ?? positive(meta['totalTracks']) ??
            positive(meta['trackCount']) ?? positive(meta['track_count']);
      }
      if (item.kind == MusicKind.track) {
        for (final key in ['album_name', 'album_title']) {
          if (row[key] case final String text when text.trim().isNotEmpty) {
            album ??= text;
          }
        }
      }
      if (item.kind == MusicKind.track && row['isrc'] is String &&
          (row['isrc'] as String).trim().isNotEmpty) {
        final code = row['isrc'] as String;
        isrc ??= code;
      }
    }
    return DetailFacts(date: date, durationMs: duration, trackCount: count, isrc: isrc, album: album);
  }
}

/// Use the existing core normalization for browsing only, never identity.
bool matchesLoadedCatalog(MusicItem item, String query, Set<String> enabled) {
  final needle = norm(query);
  if (needle.isEmpty) return true;
  final words = <String>[item.name, ...item.artists];
  for (final row in detailFacts(item, null, item.links.keys.toList(), enabled)) {
    for (final key in ['album_name', 'album_title']) {
      if (row[key] case final String text) words.add(text);
    }
  }
  if (item.links.length == 1 && item.links.keys.every(enabled.contains) &&
      item.source['source_rows'] == null) {
    for (final key in ['album_name', 'album_title']) {
      if (item.source[key] case final String text) words.add(text);
    }
  }
  final haystack = norm(words.join(' '));
  return needle.split(' ').every(haystack.contains);
}
