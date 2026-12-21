import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_core/identity_file_store.dart';
import 'package:tunehub_core/tunehub_core.dart';

MusicItem track(String url, {String provider = 'SC'}) => MusicItem(
  kind: MusicKind.track, name: 'Same title', artists: ['Artist'],
  links: {provider: url}, source: {'signed_stream': 'private-token'},
);

void main() {
  late Directory directory;
  late File file;
  late FileLibraryRepository library;
  final time = DateTime.utc(2026, 12, 16);
  const sc = 'https://soundcloud.com/artist/recording';
  const other = 'https://soundcloud.com/artist/other';

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tunehub-library-');
    file = File('${directory.path}/personal-library.json');
    library = FileLibraryRepository(file, clock: () => time);
  });
  tearDown(() async { await directory.delete(recursive: true); });

  test('concurrent saves deduplicate exact references, not names; restart retains IDs', () async {
    final saved = await Future.wait([
      library.save(track(sc), 'SC', enabled: {'SC'}),
      library.save(track(sc), 'SC', enabled: {'SC'}),
      library.save(track(other), 'SC', enabled: {'SC'}),
    ]);
    expect(saved.map((entry) => entry.id), [1, 1, 2]);
    final restarted = FileLibraryRepository(file, clock: () => time);
    final snapshot = await restarted.read();
    expect(snapshot.entries.map((entry) => entry.id), [1, 2]);
    expect(snapshot.entries.first.addedAt, time);
    expect(await file.readAsString(), isNot(contains('private-token')));
    expect(await restarted.remove(1), isTrue);
    final next = await restarted.save(track(sc), 'SC', enabled: {'SC'});
    expect(next.id, 3);
    expect(await restarted.remove(999), isFalse);
  });

  test('cache clear and disabled provider do not delete saved entries', () async {
    final entry = await library.save(track(sc), 'SC', enabled: {'SC'});
    final cache = LocalRepository.file('${directory.path}/library.json');
    final identity = FileIdentityCacheStore('${directory.path}/identity.json');
    await cache.write(Collection.entity, 'test', {'name': 'Cache'});
    await identity.write('test', {'name': 'Identity cache'});
    await (cache.store as ManagedCacheStore).clear();
    await identity.clear();
    final saved = (await library.read()).entries.single;
    expect(saved.id, entry.id);
    expect(saved.project({'YM'}), isNull);
    expect(saved.project({'SC'})?.links, {'SC': sc});
    expect((await library.read()).entries, hasLength(1));
  });

  test('corrupt or future schema is never silently overwritten', () async {
    for (final original in ['{bad json', '{"schema":999,"entries":[]}']) {
      await file.writeAsString(original);
      await expectLater(library.read(), throwsFormatException);
      await expectLater(library.save(track(sc), 'SC', enabled: {'SC'}),
          throwsFormatException);
      await expectLater(library.remove(1), throwsFormatException);
      expect(await file.readAsString(), original);
    }
    await file.delete();
    expect((await library.save(track(sc), 'SC', enabled: {'SC'})).id, 1);
  });

  test('watch retry replays pending identity changes before exposing saved items', () async {
    const ym = 'https://music.youtube.com/watch?v=abcdefghijk';
    final proof = LibraryIdentity([
      LibraryIdentityMember(LibraryReference(MusicKind.track, 'SC', sc),
          '123', 'selected_page'),
      LibraryIdentityMember(LibraryReference(MusicKind.track, 'YM', ym),
          'abcdefghijk', 'recording_metadata'),
    ]);
    final entry = await library.save(track(sc), 'SC', enabled: {'SC'});
    await library.reconcileIdentity(proof);
    expect((await library.read()).entries.single.project({'YM'}), isNotNull);
    final persisted = await file.readAsString();
    const unreadable = '{bad json';
    await file.writeAsString(unreadable);

    // Verification and a later contradiction must replay in that order.
    await expectLater(library.reconcileIdentity(proof), throwsFormatException);
    await expectLater(
      library.invalidateIdentity(MusicKind.track, {sc}, {ym}),
      throwsA(anyOf(isA<FormatException>(), isA<StateError>())),
    );
    await expectLater(
      library.watch().first,
      throwsA(anyOf(isA<FormatException>(), isA<StateError>())),
    );
    await expectLater(
      library.remove(entry.id),
      throwsA(anyOf(isA<FormatException>(), isA<StateError>())),
    );
    expect(await file.readAsString(), unreadable);

    await file.writeAsString(persisted);
    final recovered = (await library.watch().first).entries.single;
    expect(recovered.id, entry.id);
    expect(recovered.project({'YM'}), isNull);
    expect(recovered.project({'SC'})?.links, {'SC': sc});
    expect((await FileLibraryRepository(file).read()).entries.single.project({'YM'}),
        isNull);
  });

  test('accepts canonical entity pages and rejects arbitrary or credential URLs', () {
    expect(LibraryReference(MusicKind.track, 'YM',
        'https://music.youtube.com/watch?v=abcdefghijk').url,
        'https://music.youtube.com/watch?v=abcdefghijk');
    expect(LibraryReference(MusicKind.album, 'SC',
        'https://soundcloud.com/artist/sets/release').url,
        'https://soundcloud.com/artist/sets/release');
    expect(LibraryReference(MusicKind.artist, 'Spotify',
        'https://open.spotify.com/artist/1234567890123456789012').url,
        'https://open.spotify.com/artist/1234567890123456789012');
    for (final url in [
      'https://soundcloud.com/artist/recording?secret_token=abc',
      'https://user:pass@soundcloud.com/artist/recording',
      'https://media.example/stream',
      'http://soundcloud.com/artist/recording',
      'https://soundcloud.com/artist/sets/release',
    ]) {
      expect(() => LibraryReference(MusicKind.track, 'SC', url),
          throwsFormatException);
    }
    expect(() => library.save(track(sc), 'SC', enabled: {'YM'}),
        throwsArgumentError);
  });
}
