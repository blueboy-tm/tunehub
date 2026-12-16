import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/library/application/library_identity_bridge.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_core/tunehub_core.dart';

const sc = 'https://soundcloud.com/artist/recording';
const ym = 'https://music.youtube.com/watch?v=abcdefghijk';
const y = 'https://www.youtube.com/watch?v=abcdefghijk';
const remix = 'https://music.youtube.com/watch?v=zyxwvutsrqp';
const code = 'USABC1234567';

MusicItem track(String provider, String url, {Json source = const {}}) => MusicItem(
    kind: MusicKind.track, name: 'Same title', artists: ['Artist'],
    links: {provider: url}, source: source);

Json verifiedRow({String scId = '123', String musicUrl = ym,
    String musicId = 'abcdefghijk', String musicEvidence = 'recording_isrc',
    String musicIsrc = code, bool includeYouTube = false}) => {
  'kind': 'track', 'evidence': 'direct_identity',
  'links': {'SC': sc, 'YM': musicUrl, if (includeYouTube) 'Y': y},
  'source_rows': {
    sc: {'platform': 'SC', 'url': sc, 'id': scId, 'evidence': 'selected_page',
      'isrc': code, 'signed_stream': 'secret-value'},
    musicUrl: {'platform': 'YM', 'url': musicUrl, 'id': musicId,
      'evidence': musicEvidence, 'isrc': musicIsrc},
    if (includeYouTube) y: {'platform': 'Y', 'url': y, 'id': 'abcdefghijk',
      'evidence': 'shared_youtube_resource', 'shared_with': musicUrl},
  },
};

void main() {
  late Directory directory;
  late File file;
  late FileLibraryRepository library;
  final time = DateTime.utc(2026, 12, 16);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('library-identity-');
    file = File('${directory.path}/personal-library.json');
    library = FileLibraryRepository(file, clock: () => time);
  });
  tearDown(() async { await directory.delete(recursive: true); });

  test('schema 1 migrates on mutation without changing IDs or timestamps', () async {
    final legacy = LibraryEntry(id: 7,
      reference: LibraryReference(MusicKind.track, 'SC', sc),
      name: 'Original', artists: ['Artist'], addedAt: time);
    await file.writeAsString(jsonEncode({
      'schema': 1, 'next_id': 11, 'entries': [legacy.toJson()],
    }));
    expect((await library.read()).entries.single.id, 7);
    await library.reconcileIdentity(libraryIdentityFromVerifiedRow(verifiedRow())!);
    final restarted = await FileLibraryRepository(file).read();
    expect(restarted.nextId, 11);
    expect(restarted.entries.single.id, 7);
    expect(restarted.entries.single.addedAt, time);
    expect(restarted.entries.single.nativeId, '123');
    expect(jsonDecode(await file.readAsString())['schema'], 2);
  });

  test('late verified proof groups prior saves, keeps IDs and excludes same-title remix', () async {
    final first = await library.save(track('SC', sc), 'SC', enabled: {'SC'});
    final second = await library.save(track('YM', ym), 'YM', enabled: {'YM'});
    final other = await library.save(track('YM', remix), 'YM', enabled: {'YM'});
    expect((await library.read()).entries, hasLength(3));
    await library.reconcileIdentity(libraryIdentityFromVerifiedRow(verifiedRow())!);
    final snapshot = await FileLibraryRepository(file).read();
    expect(snapshot.entries.map((e) => e.id), [first.id, other.id]);
    expect(snapshot.savedEntries.map((e) => e.id), [first.id, second.id, other.id]);
    expect(snapshot.entries.first.addedAt, time);
    expect(snapshot.entries.first.project({'YM'})?.links, {'YM': ym});
    expect(snapshot.entries.first.project({'SC', 'YM'}, priority: ['YM', 'SC'])?.links.keys,
        ['YM', 'SC']);
    expect(snapshot.entries.first.project({'Y'}), isNull);
    expect(await file.readAsString(), isNot(contains('secret-value')));
  });

  test('verified lookup on save and later alias save survive restart without cache', () async {
    final proof = libraryIdentityFromVerifiedRow(verifiedRow(includeYouTube: true))!;
    library = FileLibraryRepository(file, clock: () => time,
        identityFor: (_) => proof);
    final saved = await library.save(track('SC', sc), 'SC', enabled: {'SC'});
    final restarted = FileLibraryRepository(file);
    final duplicate = await restarted.save(track('Y', y), 'Y', enabled: {'Y'});
    expect(duplicate.id, saved.id);
    final snapshot = await restarted.read();
    expect(snapshot.entries, hasLength(1));
    expect(snapshot.entries.single.project({'Y', 'YM'})?.links, {'Y': y, 'YM': ym});
    expect(snapshot.savedEntries.last.nativeId, 'abcdefghijk');
    expect(await restarted.remove(saved.id), isTrue);
    expect((await restarted.read()).savedEntries, isEmpty);
    expect((await restarted.read()).identities, isEmpty);
  });

  test('contradiction after cache loss splits group without destroying explicit saves', () async {
    await library.save(track('SC', sc), 'SC', enabled: {'SC'});
    await library.save(track('YM', ym), 'YM', enabled: {'YM'});
    await library.reconcileIdentity(libraryIdentityFromVerifiedRow(verifiedRow())!);
    final restarted = FileLibraryRepository(file);
    await restarted.invalidateIdentity(MusicKind.track, {sc}, {ym});
    final snapshot = await FileLibraryRepository(file).read();
    expect(snapshot.entries.map((e) => e.id), [1, 2]);
    expect(snapshot.entries.first.project({'YM'}), isNull);
    expect(snapshot.entries.last.project({'YM'})?.links, {'YM': ym});
    expect(snapshot.savedEntries.first.nativeId, '123');
    expect(snapshot.identities, isEmpty);
  });

  test('raw item metadata cannot merge; registry rejects weak or conflicting proof', () async {
    final row = verifiedRow();
    await library.save(track('SC', sc, source: row), 'SC', enabled: {'SC'});
    await library.save(track('YM', ym, source: row), 'YM', enabled: {'YM'});
    expect((await library.read()).entries, hasLength(2));
    expect(libraryIdentityFromVerifiedRow(verifiedRow(musicEvidence: 'verification_pending')), isNull);
    expect(libraryIdentityFromVerifiedRow(verifiedRow(musicEvidence: 'shared_id_alias')), isNull);
    expect(libraryIdentityFromVerifiedRow(verifiedRow(musicIsrc: 'USABC7654321')), isNull);
    final wrongPeer = verifiedRow(includeYouTube: true);
    wrongPeer['source_rows'][y]['shared_with'] = sc;
    expect(libraryIdentityFromVerifiedRow(wrongPeer), isNull);
  });

  test('competing provider proof splits prior group; changed native ID blocks old save', () async {
    await library.save(track('SC', sc), 'SC', enabled: {'SC'});
    await library.save(track('YM', ym), 'YM', enabled: {'YM'});
    await library.reconcileIdentity(libraryIdentityFromVerifiedRow(verifiedRow())!);
    await library.reconcileIdentity(libraryIdentityFromVerifiedRow(verifiedRow(
        musicUrl: remix, musicId: 'zyxwvutsrqp'))!);
    final separated = await library.read();
    expect(separated.entries.map((e) => e.id), [1, 2]);
    expect(separated.entries.first.project({'YM'})?.links, {'YM': remix});
    await library.reconcileIdentity(libraryIdentityFromVerifiedRow(verifiedRow(
        scId: '999', musicUrl: remix, musicId: 'zyxwvutsrqp'))!);
    final persisted = await FileLibraryRepository(file).read();
    expect(persisted.entries.first.referenceUnavailable, isTrue);
    expect(persisted.entries.first.nativeId, '123');
    expect(persisted.entries.first.project({'SC', 'YM'}), isNull);
    expect(persisted.entries.last.id, 2);
  });

  test('independent evidence can extend group without dropping durable prior links', () async {
    final first = libraryIdentityFromVerifiedRow(verifiedRow())!;
    final second = libraryIdentityFromVerifiedRow(verifiedRow(includeYouTube: true))!;
    await library.save(track('SC', sc), 'SC', enabled: {'SC'});
    await library.reconcileIdentity(first);
    await library.reconcileIdentity(second);
    await library.reconcileIdentity(first);
    expect((await library.read()).entries.single.project({'SC', 'YM', 'Y'})?.links,
        {'SC': sc, 'YM': ym, 'Y': y});
  });

  test('canonical registration and contradiction notify the durable store even after cache loss', () async {
    final selection = MusicItem(kind: MusicKind.track, name: 'Same title',
        links: {'SC': sc, 'YM': ym});
    final first = ResolvedPage(SourceDetail(Hit(kind: 'tracks', platform: 'SC',
        id: '123', title: 'Same title', url: sc, isrc: code)), 'selected_page');
    final second = ResolvedPage(SourceDetail(Hit(kind: 'tracks', platform: 'YM',
        id: 'abcdefghijk', title: 'Same title', url: ym, isrc: code,
        youtubeId: 'abcdefghijk')), 'recording_isrc');
    final pending = <Future<void>>[];
    Discovery session() => Discovery(
        LocalRepository(MemoryIdentityCacheStore()), MemoryIdentityCacheStore(), [],
        onVerifiedIdentity: (row) {
          final proof = libraryIdentityFromVerifiedRow(row);
          if (proof != null) {
            // The repository queues mutations synchronously; read below waits.
            pending.add(library.reconcileIdentity(proof));
          }
        },
        onIdentityContradiction: (kind, valid, rejected) {
          pending.add(library.invalidateIdentity(kind, valid, rejected));
        });
    await library.save(track('SC', sc), 'SC', enabled: {'SC'});
    await library.save(track('YM', ym), 'YM', enabled: {'YM'});
    final live = session();
    try {
      live.registerIdentity(ResolvedIdentity(selection, [first, second], {}, {}, 0));
      await Future.wait(pending);
      expect(live.verifiedIdentityRow(MusicKind.track, 'SC', sc), isNotNull);
      expect(live.verifiedIdentityRow(MusicKind.track, 'YM', sc), isNull);
      expect((await library.read()).entries, hasLength(1));
      await live.repository.settled;
    } finally {
      live.dispose();
    }
    pending.clear();
    final emptyCache = session();
    try {
      expect(emptyCache.verifiedIdentityRow(MusicKind.track, 'SC', sc), isNull);
      emptyCache.forgetContradictions(ResolvedIdentity(selection, [first], {}, {
        'YM': [{'url': ym, 'reason': 'conflicting_isrc'}],
      }, 0));
      await Future.wait(pending);
      expect((await library.read()).entries.map((e) => e.id), [1, 2]);
    } finally {
      emptyCache.dispose();
    }
  });

}
