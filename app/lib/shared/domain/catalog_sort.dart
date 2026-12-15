import 'package:tunehub_core/tunehub_core.dart';

enum SortField { title, artist, releaseDate, duration, album, trackCount }

enum MusicSort {
  original(null),
  titleAsc(SortField.title),
  titleDesc(SortField.title, descending: true),
  artistAsc(SortField.artist),
  artistDesc(SortField.artist, descending: true),
  dateAsc(SortField.releaseDate),
  dateDesc(SortField.releaseDate, descending: true),
  durationAsc(SortField.duration),
  durationDesc(SortField.duration, descending: true),
  albumAsc(SortField.album),
  albumDesc(SortField.album, descending: true),
  countAsc(SortField.trackCount),
  countDesc(SortField.trackCount, descending: true);

  const MusicSort(this.field, {this.descending = false});
  final SortField? field;
  final bool descending;
}

/// Deterministic Unicode ordering, not locale collation or identity matching.
/// Case-fold and normalize Persian/Arabic variants for local browsing only.
String sortText(String value) => value.trim().toLowerCase()
    .replaceAll('\u064a', '\u06cc').replaceAll('\u0643', '\u06a9');

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? sortText(value) : null;

int? _positive(Object? value) => value is int && value > 0 ? value : null;

/// Keep the precision that is actually known. Prefix ordering within a
/// shared year/month is deterministic; no invented January 1 date.
String? releaseSortDate(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  if (!RegExp(r'^\d{4}(-\d{2}(-\d{2})?)?$').hasMatch(text)) return null;
  final parts = text.split('-').map(int.parse).toList();
  final year = parts[0];
  if (year < 1) return null;
  if (parts.length > 1 && (parts[1] < 1 || parts[1] > 12)) return null;
  if (parts.length == 3 &&
      (parts[2] < 1 || DateTime.utc(year, parts[1], parts[2]).month != parts[1])) {
    return null;
  }
  return text;
}

/// Read exact active provider facts in projected priority order. When a
/// source map exists, never fall back to facts from a disabled provider or
/// a different recording. Legacy single-source rows may have top-level facts.
Iterable<Map> _facts(MusicItem item) sync* {
  final sources = item.source['source_rows'];
  if (sources is Map) {
    for (final url in item.links.values) {
      final fact = sources[url];
      if (fact is Map) yield fact;
    }
  } else if (item.links.length == 1) {
    yield item.source;
  }
}

Comparable? musicSortValue(MusicItem item, SortField field) {
  if (field == SortField.title) return _text(item.name);
  if (field == SortField.artist) {
    if (item.kind == MusicKind.artist || item.artists.isEmpty) return null;
    return _text(item.artists.join(' · '));
  }
  if (item.kind == MusicKind.artist ||
      (field == SortField.duration && item.kind != MusicKind.track) ||
      (field == SortField.album && item.kind != MusicKind.track) ||
      (field == SortField.trackCount && item.kind != MusicKind.album)) {
    return null;
  }
  for (final fact in _facts(item)) {
    final Comparable? value = switch (field) {
      SortField.releaseDate => releaseSortDate(fact['release_date']) ??
          releaseSortDate(fact['year']),
      SortField.duration => _positive(fact['duration_ms']),
      SortField.album => _text(fact['album_name']) ?? _text(fact['album_title']),
      SortField.trackCount => _positive(fact['track_count']) ??
          _positive(fact['trackCount']) ?? _positive(fact['totalTracks']),
      _ => null,
    };
    if (value != null) return value;
  }
  return null;
}

List<MusicSort> availableMusicSorts(List<MusicItem> items, Set<SortField> fields) {
  final available = {
    for (final field in fields)
      if (items.any((item) => musicSortValue(item, field) != null)) field,
  };
  return [
    MusicSort.original,
    for (final sort in MusicSort.values)
      if (available.contains(sort.field)) sort,
  ];
}

/// Native ordinal remains attached to a row after sorting. Repeated album
/// occurrences use an occurrence counter, not the sorted index.
class CatalogSortRow {
  const CatalogSortRow(this.item, this.id, this.nativeIndex);
  final MusicItem item;
  final Object id;
  final int nativeIndex;
}

List<CatalogSortRow> catalogSortRows(
    List<MusicItem> rows, Object Function(MusicItem) identity) {
  final occurrences = <Object, int>{};
  final result = <CatalogSortRow>[];
  for (final (index, item) in rows.indexed) {
    final key = (item.kind, identity(item));
    final occurrence = occurrences.update(key, (n) => n + 1, ifAbsent: () => 0);
    result.add(CatalogSortRow(item, (key, occurrence), index));
  }
  return result;
}

List<CatalogSortRow> sortCatalog(List<CatalogSortRow> rows, MusicSort sort) {
  final field = sort.field;
  if (field == null) return List<CatalogSortRow>.of(rows);
  // Decorate once; comparison never performs I/O or artwork work.
  final values = {for (final row in rows) row: musicSortValue(row.item, field)};
  return List<CatalogSortRow>.of(rows)..sort((a, b) {
    final x = values[a], y = values[b];
    if (x == null && y != null) return 1;
    if (y == null && x != null) return -1;
    if (x != null && y != null) {
      final cmp = x.compareTo(y);
      if (cmp != 0) return sort.descending ? -cmp : cmp;
    }
    return a.nativeIndex.compareTo(b.nativeIndex);
  });
}

/// Keep the published slots during a gesture. Policy removal is immediate;
/// new valid items append until the idle frame can apply the selected sort.
List<CatalogSortRow> deferCatalogOrder(
    List<CatalogSortRow> previous, List<CatalogSortRow> current) {
  final remaining = {for (final row in current) row.id: row};
  return [
    for (final row in previous)
      if (remaining.remove(row.id) case final CatalogSortRow kept) kept,
    ...remaining.values,
  ];
}

List<String> sortHistoryQueries(List<String> queries, MusicSort sort) {
  if (sort != MusicSort.titleAsc && sort != MusicSort.titleDesc) {
    return List.of(queries);
  }
  final indices = List.generate(queries.length, (i) => i);
  indices.sort((a, b) {
    final cmp = sortText(queries[a]).compareTo(sortText(queries[b]));
    return cmp == 0 ? a.compareTo(b) : sort.descending ? -cmp : cmp;
  });
  return [for (final i in indices) queries[i]];
}
