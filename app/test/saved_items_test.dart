import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/application/saved_items_controller.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/library_repository.dart';
import 'package:tunehub_app/features/library/presentation/saved_item_action.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';

const sc = 'https://soundcloud.com/artist/track';
const ym = 'https://music.youtube.com/watch?v=abcdefghijk';
const other = 'https://music.youtube.com/watch?v=zyxwvutsrqp';
const artistUrl = 'https://soundcloud.com/artist';
const albumUrl = 'https://soundcloud.com/artist/sets/album';

MusicItem item(MusicKind kind, String provider, String url) => MusicItem(
  kind: kind, name: 'Fixture', links: {provider: url},
);

LibraryIdentity proof() => LibraryIdentity([
  LibraryIdentityMember(LibraryReference(MusicKind.track, 'SC', sc),
      '123', 'selected_page'),
  LibraryIdentityMember(LibraryReference(MusicKind.track, 'YM', ym),
      'abcdefghijk', 'recording_isrc'),
]);

class _Policy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(order: ['SC', 'YM']);
}

/// Synchronous fixture for widget tests only; real disk behavior is covered
/// separately below. No discovery or provider traffic.
class _Repository implements LibraryRepository {
  LibrarySnapshot snapshot = LibrarySnapshot();
  final changes = StreamController<LibrarySnapshot>.broadcast(sync: true);
  bool failWrite = false;
  bool failRead = false;
  int saves = 0;

  @override
  Future<LibrarySnapshot> read() async => snapshot;

  @override
  Stream<LibrarySnapshot> watch() => Stream.multi((controller) {
    final subscription = changes.stream.listen(controller.add);
    controller.onCancel = subscription.cancel;
    if (failRead) {
      controller.addError(StateError('fixture read failure'));
    } else {
      controller.add(snapshot);
    }
  });

  void publish(LibrarySnapshot next) {
    snapshot = next;
    changes.add(next);
  }

  @override
  Future<LibraryEntry> save(MusicItem item, String provider,
      {required Set<String> enabled}) async {
    if (failWrite) throw StateError('fixture write failure');
    saves++;
    final reference = LibraryReference(item.kind, provider, item.links[provider]!);
    final existing = snapshot.entryFor(reference);
    if (existing != null) return existing;
    final entry = LibraryEntry(id: snapshot.nextId, reference: reference,
        name: item.name, artists: item.artists, addedAt: DateTime.utc(2026));
    publish(LibrarySnapshot(nextId: snapshot.nextId + 1,
        entries: [...snapshot.savedEntries, entry], identities: snapshot.identities));
    return entry;
  }

  @override
  Future<bool> removeReference(LibraryReference reference) async {
    if (failWrite) throw StateError('fixture write failure');
    final entry = snapshot.entryFor(reference);
    return entry != null && await remove(entry.id);
  }

  @override
  Future<bool> remove(int id) async {
    if (failWrite) throw StateError('fixture write failure');
    final entry = snapshot.savedEntries.where((e) => e.id == id).firstOrNull;
    if (entry == null) return false;
    final group = snapshot.identityFor(entry.reference);
    publish(LibrarySnapshot(nextId: snapshot.nextId,
        entries: snapshot.savedEntries.where((e) =>
            e.id != id && group?.contains(e.reference) != true).toList(),
        identities: snapshot.identities.where((g) => g != group).toList()));
    return true;
  }

  @override
  Future<void> reconcileIdentity(LibraryIdentity identity) async =>
      publish(snapshot.reconcile(identity));

  @override
  Future<void> invalidateIdentity(MusicKind kind, Set<String> valid,
      Set<String> contradicted) async =>
      publish(snapshot.invalidate(kind, valid, contradicted));
}

Widget _harness(_Repository repository, List<MusicItem> items) => ProviderScope(
  overrides: [
    libraryRepositoryProvider.overrideWithValue(repository),
    providerPolicyControllerProvider.overrideWith(_Policy.new),
  ],
  child: MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: Column(children: [
      for (final value in items) SavedItemButton(item: value),
    ])),
  ),
);

void main() {
  test('selection respects enabled policy, never trusts derived alias or name', () {
    final value = MusicItem(kind: MusicKind.track, name: 'Fixture',
        links: {'SC': sc, 'YM': ym}, source: {
          'link_provenance': {'YM': 'shared_id_alias'},
          'canonical_id': 'untrusted-display-key',
        });
    expect(savedItemReference(value, ProviderSelection(order: ['YM', 'SC']))?.provider, 'SC');
    expect(savedItemReference(value, ProviderSelection(active: ['YM'])), isNull);
    expect(savedItemReference(value, ProviderSelection(), preferredProvider: 'YM'), isNull);
    expect(savedItemReference(item(MusicKind.track, 'SC', '$sc?secret=token'),
        ProviderSelection()), isNull);
  });

  test('repository observes committed saves, verified groups and contradictions', () async {
    final directory = await Directory.systemTemp.createTemp('saved-items-');
    final repository = FileLibraryRepository(File('${directory.path}/personal.json'));
    final observer = StreamIterator(repository.watch());
    try {
      expect(await observer.moveNext(), isTrue);
      expect(observer.current.entries, isEmpty);
      await repository.save(item(MusicKind.track, 'SC', sc), 'SC', enabled: {'SC'});
      expect(await observer.moveNext(), isTrue);
      expect(observer.current.entries, hasLength(1));
      await repository.reconcileIdentity(proof());
      expect(await observer.moveNext(), isTrue);
      final alias = LibraryReference(MusicKind.track, 'YM', ym);
      expect(observer.current.entryFor(alias)?.id, 1);
      await repository.invalidateIdentity(MusicKind.track, {sc}, {ym});
      expect(await observer.moveNext(), isTrue);
      expect(observer.current.entryFor(alias), isNull);
      expect(await repository.removeReference(alias), isFalse);
      expect(await repository.removeReference(LibraryReference(MusicKind.track, 'SC', sc)), isTrue);
      expect(await observer.moveNext(), isTrue);
      expect(observer.current.entries, isEmpty);
    } finally {
      await observer.cancel();
      await directory.delete(recursive: true);
    }
  });

  testWidgets('track, album and artist actions are distinct and shared', (tester) async {
    final repository = _Repository();
    addTearDown(repository.changes.close);
    final artist = item(MusicKind.artist, 'SC', artistUrl);
    await tester.pumpWidget(_harness(repository, [
      artist, artist, item(MusicKind.track, 'SC', sc), item(MusicKind.album, 'SC', albumUrl),
    ]));
    await tester.pumpAndSettle();
    expect(find.text('Follow artist'), findsNWidgets(2));
    expect(find.text('Favorite track'), findsOneWidget);
    expect(find.text('Save album'), findsOneWidget);
    await tester.tap(find.text('Follow artist').first);
    await tester.pumpAndSettle();
    expect(find.text('Unfollow artist'), findsNWidgets(2));
    expect(repository.snapshot.entries.single.reference.kind, MusicKind.artist);
    expect(find.text('Favorite track'), findsOneWidget);
    await tester.tap(find.text('Unfollow artist').last);
    await tester.pumpAndSettle();
    expect(find.text('Follow artist'), findsNWidgets(2));
    expect(repository.snapshot.entries, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('late verified proof updates aliases but not a same-title remix', (tester) async {
    final repository = _Repository();
    addTearDown(repository.changes.close);
    await tester.pumpWidget(_harness(repository, [
      item(MusicKind.track, 'SC', sc), item(MusicKind.track, 'YM', ym),
      item(MusicKind.track, 'YM', other),
    ]));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Favorite track').first);
    await tester.pumpAndSettle();
    expect(find.text('Unfavorite track'), findsOneWidget);
    await repository.reconcileIdentity(proof());
    await tester.pumpAndSettle();
    expect(find.text('Unfavorite track'), findsNWidgets(2));
    expect(find.text('Favorite track'), findsOneWidget);
    await tester.tap(find.text('Unfavorite track').last);
    await tester.pumpAndSettle();
    expect(find.text('Favorite track'), findsNWidgets(3));
    expect(repository.snapshot.entries, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('write failure never marks an item saved', (tester) async {
    final repository = _Repository()..failWrite = true;
    addTearDown(repository.changes.close);
    await tester.pumpWidget(_harness(repository, [item(MusicKind.album, 'SC', albumUrl)]));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save album'));
    await tester.pumpAndSettle();
    expect(find.text('Could not update your library.'), findsOneWidget);
    expect(find.text('Save album'), findsOneWidget);
    expect(repository.snapshot.entries, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('read failure is actionable and retry restores true state', (tester) async {
    final repository = _Repository()..failRead = true;
    addTearDown(repository.changes.close);
    await tester.pumpWidget(_harness(repository, [item(MusicKind.artist, 'SC', artistUrl)]));
    await tester.pumpAndSettle();
    expect(find.text('Library unavailable · Retry'), findsOneWidget);
    expect(find.text('Follow artist'), findsNothing);
    repository.failRead = false;
    await tester.tap(find.text('Library unavailable · Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Follow artist'), findsOneWidget);
    expect(repository.saves, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
