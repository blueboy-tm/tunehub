import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/library/application/library_editor.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/domain/custom_cover.dart';
import 'package:tunehub_app/features/library/domain/library_browse.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_core/tunehub_core.dart';

const sc = 'https://soundcloud.com/artist/track';
const ym = 'https://music.youtube.com/watch?v=abcdefghijk';
const album = 'https://soundcloud.com/artist/sets/album';
const artist = 'https://soundcloud.com/artist';
final scRef = LibraryReference(MusicKind.track, 'SC', sc);
final ymRef = LibraryReference(MusicKind.track, 'YM', ym);
final proof = LibraryIdentity([
  LibraryIdentityMember(scRef, '123', 'selected_page'),
  LibraryIdentityMember(ymRef, 'abcdefghijk', 'recording_isrc'),
]);

// Tiny static PNG fixture; no external artwork or user data.
Uint8List png() => base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0xkAAAAASUVORK5CYII=');
MusicItem music(MusicKind kind, String name, String provider, String url) =>
    MusicItem(kind: kind, name: name, artists: const ['Artist'], links: {provider: url});
LibraryEntry entry(int id, LibraryReference reference, String name) => LibraryEntry(
    id: id, reference: reference, name: name, artists: const ['Artist'],
    addedAt: DateTime.utc(2026, 12, id));

void main() {
  test('local query and category compose; dates and stable ties are real', () {
    final snapshot = LibrarySnapshot(nextId: 4, entries: [
      entry(1, scRef, 'Alpha'), entry(2, ymRef, 'Beta'),
      entry(3, LibraryReference(MusicKind.album, 'SC', album), 'Alpha album'),
    ]);
    expect(browseLibrary(snapshot, kind: MusicKind.track, query: 'artist alpha')
        .map((r) => r.entry.id), [1]);
    expect(browseLibrary(snapshot).map((r) => r.entry.id), [3, 2, 1]);
    expect(browseLibrary(snapshot, sort: LibrarySort.addedOldest)
        .map((r) => r.entry.id), [1, 2, 3]);
    expect(browseLibrary(snapshot, sort: LibrarySort.titleAsc)
        .map((r) => r.entry.id), [1, 3, 2]);
  });

  test('last played uses verified keys and unknown dates are last both ways', () {
    final snapshot = LibrarySnapshot(nextId: 3, entries: [
      entry(1, scRef, 'Track'),
      entry(2, LibraryReference(MusicKind.track, 'SC', 'https://soundcloud.com/artist/other'), 'Track'),
    ]).reconcile(proof);
    final date = DateTime.utc(2026, 12, 16);
    for (final sort in [LibrarySort.playedNewest, LibrarySort.playedOldest]) {
      final rows = browseLibrary(snapshot, sort: sort, played: {ymRef.key: date});
      expect(rows.map((r) => r.entry.id), [1, 2]);
      expect(rows.first.lastPlayed, date);
      expect(rows.last.lastPlayed, isNull);
    }
  });

  test('deferred order retains slots, removes missing rows and updates contents', () {
    final a = LibraryBrowseRow(entry(1, scRef, 'First'), null);
    final b = LibraryBrowseRow(entry(2, ymRef, 'Second'), null);
    final changed = LibraryBrowseRow(entry(1, scRef, 'Updated'), DateTime.utc(2026));
    final c = LibraryBrowseRow(entry(3, LibraryReference(MusicKind.album, 'SC', album), 'New'), null);
    expect(deferLibraryOrder([a, b], [c, changed]).map((r) => r.entry.name), ['Updated', 'New']);
  });

  test('cover survives restart, provider disable and identity split', () async {
    final directory = await Directory.systemTemp.createTemp('library-cover-');
    try {
      final file = File('${directory.path}/personal-library.json');
      final repository = FileLibraryRepository(file);
      final a = await repository.save(music(MusicKind.track, 'Track', 'SC', sc), 'SC', enabled: {'SC'});
      final b = await repository.save(music(MusicKind.track, 'Track', 'YM', ym), 'YM', enabled: {'YM'});
      await repository.setCover(b.id, b.referenceKeys, png());
      await repository.reconcileIdentity(proof);
      final merged = await FileLibraryRepository(file).read();
      expect(merged.entries, hasLength(1));
      expect(merged.entries.single.id, a.id);
      expect(personalCoverFor(merged, scRef)?.bytes, png());
      expect(merged.entries.single.project({}), isNull);
      expect(merged.coverFor(merged.entries.single), isNotNull);
      await expectLater(repository.setCover(b.id, b.referenceKeys, null), throwsStateError);
      await repository.invalidateIdentity(MusicKind.track, {sc}, {ym});
      final split = await repository.read();
      expect(personalCoverFor(split, scRef), isNull);
      expect(personalCoverFor(split, ymRef)?.bytes, png());
      await repository.remove(b.id);
      expect((await repository.read()).savedEntries.single.cover, isNull);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('album cover can be reset; artist and malformed covers rejected', () async {
    final directory = await Directory.systemTemp.createTemp('library-album-');
    try {
      final file = File('${directory.path}/personal-library.json');
      final repository = FileLibraryRepository(file);
      final a = await repository.save(music(MusicKind.album, 'Album', 'SC', album), 'SC', enabled: {'SC'});
      final b = await repository.save(music(MusicKind.artist, 'Artist', 'SC', artist), 'SC', enabled: {'SC'});
      await repository.setCover(a.id, a.referenceKeys, png());
      expect((await repository.read()).coverFor(a)?.bytes, png());
      await expectLater(repository.setCover(b.id, b.referenceKeys, png()), throwsStateError);
      expect(() => repository.setCover(a.id, a.referenceKeys, Uint8List(2)), throwsFormatException);
      await repository.setCover(a.id, a.referenceKeys, null);
      expect((await repository.read()).coverFor(a), isNull);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('old schema and damaged cover preserve the saved metadata', () {
    final original = entry(1, scRef, 'Track');
    final raw = LibrarySnapshot(nextId: 2, entries: [original]).toJson();
    final rows = raw['entries'] as List;
    (rows.single as Map)['cover_png'] = 'invalid!';
    final restored = LibrarySnapshot.fromJson(raw);
    expect(restored.entries.single.name, 'Track');
    expect(restored.entries.single.cover, isNull);
    raw['schema'] = 1;
    expect(LibrarySnapshot.fromJson(raw).entries.single.id, 1);
    expect(CustomCover.read('invalid!'), isNull);
  });
}
