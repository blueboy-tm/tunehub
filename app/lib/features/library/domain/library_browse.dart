import 'package:tunehub_core/tunehub_core.dart';

import '../../../shared/domain/catalog_sort.dart';
import 'library_entry.dart';

enum LibrarySort {
  addedNewest, addedOldest, titleAsc, titleDesc, artistAsc, artistDesc,
  playedNewest, playedOldest,
}

class LibraryBrowseRow {
  const LibraryBrowseRow(this.entry, this.lastPlayed);
  final LibraryEntry entry;
  final DateTime? lastPlayed;
}

/// Local-only projection. Missing listening dates sort last in either direction.
/// Match actual event reference keys, never title or arbitrary provider aliases.
List<LibraryBrowseRow> browseLibrary(LibrarySnapshot snapshot, {
    MusicKind? kind, String query = '', LibrarySort sort = LibrarySort.addedNewest,
    Map<String, DateTime> played = const {},
}) {
  final terms = sortText(query).split(RegExp(r'\s+')).where((s) => s.isNotEmpty);
  final rows = <LibraryBrowseRow>[];
  for (final entry in snapshot.entries) {
    if (kind != null && entry.reference.kind != kind) continue;
    final searchable = sortText([entry.name, ...entry.artists].join(' '));
    if (!terms.every(searchable.contains)) continue;
    DateTime? latest;
    if (!entry.referenceUnavailable && entry.reference.kind == MusicKind.track) {
      for (final key in entry.referenceKeys) {
        final next = played[key];
        if (next != null && (latest == null || next.isAfter(latest))) latest = next;
      }
    }
    rows.add(LibraryBrowseRow(entry, latest));
  }
  Comparable? value(LibraryBrowseRow row) => switch (sort) {
    LibrarySort.addedNewest || LibrarySort.addedOldest => row.entry.addedAt,
    LibrarySort.titleAsc || LibrarySort.titleDesc => sortText(row.entry.name),
    LibrarySort.artistAsc || LibrarySort.artistDesc =>
      row.entry.reference.kind == MusicKind.artist || row.entry.artists.isEmpty
          ? null : sortText(row.entry.artists.join(' · ')),
    LibrarySort.playedNewest || LibrarySort.playedOldest => row.lastPlayed,
  };
  final descending = const {LibrarySort.addedNewest, LibrarySort.titleDesc,
    LibrarySort.artistDesc, LibrarySort.playedNewest}.contains(sort);
  final values = {for (final row in rows) row: value(row)};
  return rows..sort((a, b) {
    final first = values[a], second = values[b];
    if (first == null && second != null) return 1;
    if (second == null && first != null) return -1;
    if (first != null && second != null) {
      final comparison = first.compareTo(second);
      if (comparison != 0) return descending ? -comparison : comparison;
    }
    return a.entry.id.compareTo(b.entry.id);
  });
}

/// Preserve visible row order during touch/keyboard/scroll activity, but drop
/// no-longer-present rows and update the contents of every retained slot.
List<LibraryBrowseRow> deferLibraryOrder(List<LibraryBrowseRow> previous,
    List<LibraryBrowseRow> current) {
  final remaining = {for (final row in current) row.entry.id: row};
  return [
    for (final row in previous)
      if (remaining.remove(row.entry.id) case final LibraryBrowseRow retained) retained,
    ...remaining.values,
  ];
}
