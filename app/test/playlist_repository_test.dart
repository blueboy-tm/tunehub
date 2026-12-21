import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/data/file_playlist_repository.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_core/tunehub_core.dart';

const sc = 'https://soundcloud.com/artist/recording';
const ym = 'https://music.youtube.com/watch?v=abcdefghijk';
MusicItem track(String provider, String url) => MusicItem(kind: MusicKind.track,
    name: 'Track', artists: ['Artist'], links: {provider: url},
    source: {'signed_stream': 'secret-token'});
LibraryReference reference(String provider, String url) => LibraryReference(MusicKind.track, provider, url);
LibraryIdentity proof() => LibraryIdentity([
  LibraryIdentityMember(reference('SC', sc), '123', 'selected_page'),
  LibraryIdentityMember(reference('YM', ym), 'abcdefghijk', 'recording_metadata'),
]);

// A real 1x1 PNG; the image importer is separately exercised.
final cover = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR5sAAAAASUVORK5CYII=');

void main() {
  late Directory directory;
  late File file;
  late FilePlaylistRepository repo;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('playlists-');
    file = File('${directory.path}/personal-playlists.json');
    repo = FilePlaylistRepository(file);
  });
  tearDown(() async { await directory.delete(recursive: true); });
  Future<void> add(int id, {String provider = 'SC', String url = sc}) =>
      repo.addTrack(id, track(provider, url), reference(provider, url), enabled: {provider});

  test('create rename delete and restart retain stable IDs', () async {
    final id = await repo.create('  First  ');
    await repo.rename(id, 'Renamed');
    expect((await FilePlaylistRepository(file).read()).find(id)?.name, 'Renamed');
    await repo.delete(id);
    expect((await repo.read()).playlists, isEmpty);
    expect(await repo.create('New'), greaterThan(id));
    await expectLater(repo.create('   '), throwsFormatException);
  });

  test('multiple playlists, repeated occurrences and concurrent adds are independent', () async {
    final a = await repo.create('A'), b = await repo.create('B');
    await Future.wait([add(a), add(a), add(b)]);
    var snapshot = await repo.read();
    final ids = snapshot.find(a)!.tracks.map((t) => t.id).toList();
    expect(ids.toSet(), hasLength(2));
    await repo.removeTrack(a, ids.first);
    snapshot = await FilePlaylistRepository(file).read();
    expect(snapshot.find(a)!.tracks.single.id, ids.last);
    expect(snapshot.find(b)!.tracks, hasLength(1));
    expect(await file.readAsString(), isNot(contains('secret-token')));
  });

  test('add-if-absent is atomic while explicit duplicate slots stay independent', () async {
    final id = await repo.create('Mix');
    final library = FileLibraryRepository(File('${directory.path}/personal-library.json'));
    final item = track('SC', sc);
    final saved = await library.save(item, 'SC', enabled: {'SC'});
    Future<void> addOnce() => repo.addTrack(id, item, reference('SC', sc),
      enabled: {'SC'}, allowDuplicate: false);

    await Future.wait([addOnce(), addOnce()]);
    final first = (await repo.read()).find(id)!.tracks.single;
    await add(id);
    final slots = (await repo.read()).find(id)!.tracks;
    expect(slots, hasLength(2));
    expect(slots.last.id, isNot(first.id));
    await repo.removeTrack(id, first.id);
    expect((await library.read()).entries.single.id, saved.id);
    await library.remove(saved.id);
    expect((await repo.read()).find(id)!.tracks.single.id, slots.last.id);
  });

  test('reorder persists and rejects stale order without dropping tracks', () async {
    final id = await repo.create('Order');
    await add(id); await add(id); await add(id);
    final old = (await repo.read()).find(id)!.tracks.map((t) => t.id).toList();
    final next = old.reversed.toList();
    await repo.reorder(id, old, next);
    expect((await FilePlaylistRepository(file).read()).find(id)!.tracks.map((t) => t.id), next);
    await add(id);
    await expectLater(repo.reorder(id, next, old), throwsStateError);
    expect((await repo.read()).find(id)!.tracks, hasLength(4));
  });

  test('verified proof survives restart and does not merge or reorder occurrences', () async {
    final id = await repo.create('Identity');
    await add(id); await add(id, provider: 'YM', url: ym);
    final before = (await repo.read()).find(id)!.tracks.map((t) => t.id).toList();
    await repo.reconcileIdentity(proof());
    var p = (await FilePlaylistRepository(file).read()).find(id)!;
    expect(p.tracks.map((t) => t.id), before);
    expect(p.tracks.first.entry.project({'YM'})?.links, {'YM': ym});
    expect(p.tracks.first.entry.project({}), isNull);
    await repo.invalidateIdentity(MusicKind.track, {sc}, {ym});
    p = (await FilePlaylistRepository(file).read()).find(id)!;
    expect(p.tracks.map((t) => t.id), before);
    expect(p.tracks.first.entry.project({'YM'}), isNull);
  });

  test('watch retry restores playlists without stale identities or changed slots', () async {
    final id = await repo.create('Mix');
    await add(id);
    await add(id);
    await repo.setCover(id, cover);
    await repo.reconcileIdentity(proof());
    final before = (await repo.read()).find(id)!;
    expect(before.tracks.first.entry.project({'YM'}), isNotNull);
    final persisted = await file.readAsString();
    const unreadable = '{bad json';
    await file.writeAsString(unreadable);

    await expectLater(repo.reconcileIdentity(proof()), throwsFormatException);
    await expectLater(
      repo.invalidateIdentity(MusicKind.track, {sc}, {ym}),
      throwsA(anyOf(isA<FormatException>(), isA<StateError>())),
    );
    await expectLater(
      repo.watch().first,
      throwsA(anyOf(isA<FormatException>(), isA<StateError>())),
    );
    await expectLater(
      repo.rename(id, 'Not persisted'),
      throwsA(anyOf(isA<FormatException>(), isA<StateError>())),
    );
    expect(await file.readAsString(), unreadable);

    await file.writeAsString(persisted);
    final recovered = (await repo.watch().first).find(id)!;
    expect(recovered.name, before.name);
    expect(recovered.tracks.map((t) => t.id), before.tracks.map((t) => t.id));
    expect(recovered.coverBytes, cover);
    expect(recovered.tracks.every((t) => t.entry.project({'YM'}) == null), isTrue);
    final restarted = (await FilePlaylistRepository(file).read()).find(id)!;
    expect(restarted.tracks.first.entry.project({'YM'}), isNull);
  });

  test('playlist and cover survive favorite removal and cache clear', () async {
    final id = await repo.create('Cover');
    await add(id); await repo.setCover(id, cover);
    final favorites = FileLibraryRepository(File('${directory.path}/personal-library.json'));
    final saved = await favorites.save(track('SC', sc), 'SC', enabled: {'SC'});
    await favorites.remove(saved.id);
    final cache = LocalRepository.file('${directory.path}/library.json');
    await cache.write(Collection.entity, 'test', {'name': 'Cache'});
    await (cache.store as ManagedCacheStore).clear();
    final p = (await FilePlaylistRepository(file).read()).find(id)!;
    expect(p.tracks, hasLength(1));
    expect(p.coverBytes, cover);
    await repo.setCover(id, null);
    expect((await repo.read()).find(id)!.cover, isNull);
  });

  test('invalid input, disabled provider and future schema never overwrite data', () async {
    final id = await repo.create('Safe');
    await expectLater(Future<void>.sync(() => repo.setCover(id, Uint8List(8))), throwsFormatException);
    await expectLater(Future<void>.sync(() => repo.addTrack(id, track('SC', sc),
      reference('SC', sc), enabled: {'YM'})), throwsArgumentError);
    final raw = '{"schema":999}';
    await file.writeAsString(raw);
    await expectLater(repo.create('New'), throwsFormatException);
    expect(await file.readAsString(), raw);
  });

  test('watch emits only committed changes', () async {
    final events = repo.watch().take(2).toList();
    await repo.create('Reactive');
    final snapshots = await events;
    expect(snapshots.first.playlists, isEmpty);
    expect(snapshots.last.playlists.single.name, 'Reactive');
  });
}
