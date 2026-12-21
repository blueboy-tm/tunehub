import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';

import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/data/artwork_cache.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/library/domain/personal_playlist.dart';
import 'package:tunehub_app/features/library/presentation/playlist_cover.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_core/tunehub_core.dart';

const png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR5sAAAAASUVORK5CYII=';

class _Policy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: ['SC']);
}

class _LocalImages extends Fake implements ArtworkCache {
  @override
  final revision = ValueNotifier<int>(0);
  @override
  (int, int)? dimensions(String url) => (1, 1);
  @override
  ImageProvider image(
    String url,
    String? provider,
    int width, {
    int? height,
    bool Function(String)? enabled,
  }) => MemoryImage(base64Decode(png));
}

class _Artwork extends ChangeNotifier implements ArtworkAccess {
  @override
  final artwork = _LocalImages();
  @override
  final priority = const ['SC'];
  @override
  final enabled = {'SC'};
  final urls = <String, String>{};

  @override
  bool artworkAllowed(String provider) => enabled.contains(provider);
  @override
  void record(String stage, Json data) {}
  @override
  MusicItem? projectItem(MusicItem item) {
    final page = item.links['SC'];
    final url = urls[page];
    return url == null
        ? item
        : MusicItem(
            kind: item.kind,
            name: item.name,
            links: item.links,
            source: {
              'artwork': {
                'SC': [
                  {
                    'url': url,
                    'entity_url': page,
                    'provider': 'SC',
                    'role': 'trackArtwork',
                  },
                ],
              },
            },
          );
  }

  void forbidProvider() {
    enabled.clear();
    notifyListeners();
  }
}

String page(int id) => 'https://soundcloud.com/fixture/song-$id';
PlaylistTrack track(int id) => PlaylistTrack(
  LibrarySnapshot(
    nextId: id + 1,
    entries: [
      LibraryEntry(
        id: id,
        reference: LibraryReference(MusicKind.track, 'SC', page(id)),
        name: 'Fixture $id',
        artists: const [],

        addedAt: DateTime.utc(2026),
      ),
    ],
  ),
);

PersonalPlaylist playlist(List<int> tracks, {String? cover}) =>
    PersonalPlaylist(
      id: 20,
      name: 'Private playlist',
      createdAt: DateTime.utc(2026),
      tracks: tracks.map(track).toList(),
      cover: cover,
    );

Widget _subject(_Artwork access, PersonalPlaylist playlist) => ProviderScope(
  overrides: [
    artworkAccessProvider.overrideWithValue(access),
    providerPolicyControllerProvider.overrideWith(_Policy.new),
  ],
  child: MaterialApp(
    home: Scaffold(
      body: Center(child: PlaylistCover(playlist: playlist, size: 80)),
    ),
  ),
);

void main() {
  testWidgets(
    'playlist uses up to four ordered distinct covers, skipping missing art',
    (tester) async {
      final access = _Artwork();
      addTearDown(access.dispose);
      for (final id in [2, 3, 4, 5, 6, 7]) {
        access.urls[page(id)] =
            'https://example.test/cover-${id == 3 ? 2 : id}.png';
      }
      await tester.pumpWidget(_subject(access, playlist([1, 2, 3, 4, 5, 6, 7])));
      await tester.pumpAndSettle();
      final art = find.byType(Artwork);
      expect(art, findsNWidgets(4));
      expect(tester.widgetList<Artwork>(art).map((x) => x.item.links['SC']), [
        page(2),
        page(4),
        page(5),
        page(6),
      ]);
      final rects = List.generate(4, (i) => tester.getRect(art.at(i)));
      expect(rects[0].top, rects[2].top);
      expect(rects[0].left, rects[1].left);
      expect(rects[0].bottom, lessThan(rects[1].top));
      expect(rects[0].right, lessThan(rects[2].left));

      access.forbidProvider();
      await tester.pumpAndSettle();
      expect(art, findsNothing);
      expect(find.byIcon(AppIcons.queue), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'one cover fills the frame, and custom image overrides the collage',
    (tester) async {
      final access = _Artwork()..urls[page(2)] = 'https://example.test/one.png';
      addTearDown(access.dispose);
      await tester.pumpWidget(_subject(access, playlist([1, 2])));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(Artwork)), const Size.square(80));

      await tester.pumpWidget(_subject(access, playlist([1, 2], cover: png)));
      await tester.pumpAndSettle();
      expect(find.byType(Artwork), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
