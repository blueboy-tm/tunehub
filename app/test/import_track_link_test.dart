import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/library/application/import_track_link.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';

import 'package:tunehub_app/features/library/domain/pasted_track_link.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/library_repository.dart';
import 'package:tunehub_app/features/library/domain/personal_playlist.dart';
import 'package:tunehub_app/features/library/domain/playlist_repository.dart';
import 'package:tunehub_app/features/library/presentation/add_track_by_link.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';

const _spotify = 'https://open.spotify.com/track/0123456789abcdefghijkl';
const _sc = 'https://soundcloud.com/fixture/title';
const _ym = 'https://music.youtube.com/watch?v=abcdefghijk';
const _title = 'Example Recording';
const _artists = ['Example Artist'];

class _Policy extends ProviderPolicyController {
  @override
  ProviderSelection build() =>
      ProviderSelection(active: ['Spotify', 'SC', 'YM']);
}

class _Adapter implements DetailProvider, IdentitySearchProvider {
  _Adapter(this.platform, this.url, {this.same = true});
  @override
  final String platform;
  final String url;
  final bool same;
  final fetched = <String>[];
  final queried = <String>[];

  @override
  void close() {}

  Hit get track => Hit(
    kind: 'tracks',
    platform: platform,
    id: Uri.parse(url).pathSegments.last,
    title: _title,
    url: url,
    artists: _artists,
    isrc: same ? 'USABC2600001' : 'USABC2600002',
    durationMs: same ? 180000 : 210000,
    youtubeId: platform == 'YM' ? 'abcdefghijk' : '',
  );

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    fetched.add(url);
    return SourceDetail(track);
  }

  @override
  Future<ProviderResult> search(String query, {int limit = 10}) async {
    queried.add(query);
    return ProviderResult([track]);
  }

  @override
  Future<ProviderResult> searchIdentity(
    MusicKind kind,
    String query, {
    int limit = 10,
  }) => search(query, limit: limit);
}

class _Library extends Fake implements LibraryRepository {
  LibraryEntry? last;
  @override
  Stream<LibrarySnapshot> watch() => Stream.value(LibrarySnapshot());
  @override
  Future<LibraryEntry> save(
    MusicItem item,
    String provider, {
    required Set<String> enabled,
  }) async => last = LibraryEntry(
    id: 1,
    reference: LibraryReference(item.kind, provider, item.links[provider]!),
    name: item.name,
    artists: item.artists,
    addedAt: DateTime.utc(2026),
  );
}

class _Playlists extends Fake implements PlaylistRepository {
  static const id = 1;
  LibraryReference? last;
  @override
  Stream<PlaylistSnapshot> watch() => Stream.value(
    PlaylistSnapshot(
      nextId: 2,
      playlists: [
        PersonalPlaylist(
          id: id,
          name: 'Private link fixture',
          createdAt: DateTime.utc(2026),
        ),
      ],
    ),
  );
  @override
  Future<void> addTrack(
    int id,
    MusicItem item,
    LibraryReference reference, {
    required Set<String> enabled,
    bool allowDuplicate = true,
  }) async {
    expect(id, _Playlists.id);
    last = reference;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normalizes exact share links without following a redirect', () {
    expect(
      parsePastedTrackLink('  https://youtu.be/abcdefghijk?si=share  ')?.url,
      'https://www.youtube.com/watch?v=abcdefghijk',
    );
    expect(parsePastedTrackLink('$_ym&si=share')?.provider, 'YM');
    expect(parsePastedTrackLink('$_spotify?si=share')?.url, _spotify);
    expect(
      parsePastedTrackLink(
        'https://open.spotify.com/intl-de/track/0123456789abcdefghijkl',
      )?.url,
      _spotify,
    );
    expect(
      parsePastedTrackLink(
        'https://www.soundcloud.com/fixture/title?utm_source=share',
      )?.url,
      _sc,
    );
    for (final url in [
      'http://youtu.be/abcdefghijk',
      'https://youtu.be@internal.test/abcdefghijk',
      'https://www.youtube.com/watch?v=abcdefghijk&v=ABCDEFGHIJK',
      'https://www.youtube.com/playlist?list=abcdef',
      'https://example.test/track.mp3',
      'https://on.soundcloud.com/abcd',
      'https://open.spotify.com/album/0123456789abcdefghijkl',
      'https://soundcloud.com/fixture/sets/album',
      'https://soundcloud.com/fixture%2Ftitle',
    ]) {
      expect(parsePastedTrackLink(url), isNull, reason: url);
    }
  });

  test(
    'reads the pasted page and searches enabled providers for the same recording',
    () async {
      final dir = await Directory.systemTemp.createTemp('track-link-identity-');
      addTearDown(() => dir.delete(recursive: true));
      final original = _Adapter('Spotify', _spotify);
      final match = _Adapter('SC', _sc);
      final different = _Adapter('YM', _ym, same: false);
      final discovery = Discovery(
        LocalRepository.file('${dir.path}/discovery.json'),
        MemoryIdentityCacheStore(),
        [original, match, different],
      );
      addTearDown(discovery.dispose);
      discovery.updateSettings(active: {'Spotify', 'SC', 'YM'});
      final container = ProviderContainer(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          providerPolicyControllerProvider.overrideWith(_Policy.new),
        ],
      );
      addTearDown(container.dispose);
      final result = await container.read(importTrackLinkProvider)(
        parsePastedTrackLink('$_spotify?si=share')!,
        CancellationToken(),
      );
      expect(original.fetched.first, _spotify);
      expect(result?.name, _title);
      expect(result?.artists, _artists);
      expect(match.queried, isNotEmpty);
      expect(result?.links, {'Spotify': _spotify, 'SC': _sc});
      expect(
        discovery.verifiedIdentityRow(
          MusicKind.track,
          'Spotify',
          _spotify,
        )?['links'],
        {'Spotify': _spotify, 'SC': _sc},
      );
    },
  );

  testWidgets(
    'one resolved link can be confirmed for both collection destinations',
    (tester) async {
      final discovery = Discovery(
        LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(),
        [],
      );
      addTearDown(discovery.dispose);
      discovery.updateSettings(active: {'Spotify', 'SC', 'YM'});
      final library = _Library();
      final playlists = _Playlists();
      final original = parsePastedTrackLink(_spotify)!;
      final container = ProviderContainer(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          providerPolicyControllerProvider.overrideWith(_Policy.new),
          libraryRepositoryProvider.overrideWithValue(library),
          playlistRepositoryProvider.overrideWithValue(playlists),
          importTrackLinkProvider.overrideWithValue((reference, token) async {
            expect(reference.key, original.key);
            return MusicItem(
              kind: MusicKind.track,
              name: _title,
              artists: _artists,
              links: const {'Spotify': _spotify, 'SC': _sc},
            );
          }),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(playlistsProvider, (_, _) {});
      addTearDown(subscription.close);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showAddTrackByLink(
                    context,
                    ref,
                    initialPlaylistId: _Playlists.id,
                  ),
                  child: const Text('Open import fixture'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open import fixture'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('track-url-input')),
        '$_spotify?si=share',
      );
      await tester.tap(find.byKey(const Key('track-url-resolve')));
      await tester.pumpAndSettle();
      expect(library.last, isNull);
      expect(playlists.last, isNull);
      expect(find.text(_title), findsOneWidget);
      final destination = find.widgetWithText(
        CheckboxListTile,
        'Private link fixture',
      );
      expect(tester.widget<CheckboxListTile>(destination).value, isTrue);
      final save = find.widgetWithText(CheckboxListTile, 'Saved tracks');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save to 2 destinations'));
      await tester.pumpAndSettle();
      expect(library.last?.reference.key, original.key);
      expect(library.last?.name, _title);
      expect(playlists.last?.key, original.key);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
