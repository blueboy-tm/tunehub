import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/personal_playlist.dart';
import 'package:tunehub_app/features/library/domain/playlist_repository.dart';
import 'package:tunehub_app/features/library/presentation/playlist_actions.dart';
import 'package:tunehub_app/features/library/presentation/playlists_page.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';

class _Policy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: ['SC']);
}

class _Repository implements PlaylistRepository {
  final changes = StreamController<PlaylistSnapshot>.broadcast(sync: true);
  PlaylistSnapshot snapshot = PlaylistSnapshot(nextId: 2, playlists: [
    PersonalPlaylist(id: 1, name: 'Road trip', createdAt: DateTime.utc(2026)),
  ]);
  int additions = 0;
  int deletions = 0;
  @override
  Stream<PlaylistSnapshot> watch() => Stream.multi((controller) {
    final subscription = changes.stream.listen(controller.add);
    controller.onCancel = subscription.cancel;
    controller.add(snapshot);
  });
  @override
  Future<void> addTrack(int id, MusicItem item, LibraryReference reference,
      {required Set<String> enabled}) async {
    additions++;
    expect(id, 1);
    expect(reference.provider, 'SC');
    expect(enabled, {'SC'});
    expect(item.links, {'SC': 'https://soundcloud.com/artist/track'});
  }
  @override
  Future<void> delete(int id) async {
    deletions++;
    expect(id, 1);
    snapshot = PlaylistSnapshot(nextId: snapshot.nextId);
    changes.add(snapshot);
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _harness(_Repository repository, Widget body) => ProviderScope(
  overrides: [playlistRepositoryProvider.overrideWithValue(repository),
    providerPolicyControllerProvider.overrideWith(_Policy.new)],
  child: MaterialApp(locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales, home: body),
);

void main() {
  testWidgets('choose playlist explicitly before adding an exact track', (tester) async {
    final repository = _Repository();
    addTearDown(repository.changes.close);
    final item = MusicItem(kind: MusicKind.track, name: 'Track', links: {
      'SC': 'https://soundcloud.com/artist/track',
      'YM': 'https://music.youtube.com/watch?v=abcdefghijk',
    });
    await tester.pumpWidget(_harness(repository, Scaffold(body: AddToPlaylistButton(item: item))));
    await tester.tap(find.byTooltip('Add to playlist'));
    await tester.pumpAndSettle();
    expect(repository.additions, 0);
    await tester.tap(find.text('Road trip'));
    await tester.pumpAndSettle();
    expect(repository.additions, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('deleting a playlist requires confirmation', (tester) async {
    final repository = _Repository();
    addTearDown(repository.changes.close);
    await tester.pumpWidget(_harness(repository, const PlaylistsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Road trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this playlist?'), findsOneWidget);
    expect(repository.deletions, 0);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(repository.snapshot.playlists, hasLength(1));
    expect(repository.deletions, 0);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this playlist?'), findsOneWidget);
    expect(repository.deletions, 0);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(repository.snapshot.playlists, isEmpty);
    expect(repository.deletions, 1);
    expect(find.text('No playlists yet.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
