import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/discovery/domain/canonical_projector.dart';

void main() {
  const ym = 'https://music.youtube.com/watch?v=example';
  const spotify = 'https://open.spotify.com/track/example';
  const alias = 'https://www.youtube.com/watch?v=example';
  final row = <String, dynamic>{
    'kind': 'track',
    'name': 'Fixture',
    'links': {'YM': ym, 'Spotify': spotify},
    'source_rows': {
      ym: {'platform': 'YM', 'name': 'Fixture'},
      spotify: {'platform': 'Spotify', 'name': 'Fixture'},
    },
  };

  test('provider projection never changes the stored row', () {
    final providers = providerNames.keys.toList();
    for (var mask = 0; mask < 16; mask++) {
      final active = {
        for (var i = 0; i < providers.length; i++)
          if ((mask & (1 << i)) != 0) providers[i],
      };
      final projector = CanonicalProjector(
        policy: ProviderSelection(active: active),
        identityKeys: const {},
        verified: const {},
        directArtwork: const {},
      );
      final expected = {'YM', 'Spotify'}.intersection(active);
      final item = projector.project(MusicKind.track, row);
      if (expected.isEmpty) {
        expect(item, isNull);
      } else {
        expect(item!.links.keys.toSet(), expected);
        final facts = item.source['source_rows'] as Map;
        expect(facts.values.map((fact) => fact['platform']).toSet(), expected);
      }
      expect((row['links'] as Map).keys.toSet(), {'YM', 'Spotify'});
    }
  });

  test('shared ID alias without independent evidence stays hidden', () {
    final projector = CanonicalProjector(
      policy: ProviderSelection(active: {'Y'}),
      identityKeys: const {},
      verified: const {},
      directArtwork: const {},
    );
    expect(projector.project(MusicKind.track, {
      'kind': 'track',
      'name': 'Fixture',
      'links': {'YM': ym, 'Y': alias},
      'link_provenance': {'Y': 'shared_id_alias'},
    }), isNull);
  });

  test('verified identity joins exact links without a network lookup', () {
    const key = 'track:fixture';
    final projector = CanonicalProjector(
      policy: ProviderSelection(active: {'YM', 'Spotify'}),
      identityKeys: {'track:$ym': key, 'track:$spotify': key},
      verified: {
        key: {...row, 'canonical_id': key},
      },
      directArtwork: const {},
    );
    final item = projector.project(MusicKind.track, {
      'kind': 'track',
      'name': 'Fixture',
      'links': {'YM': ym},
    });
    expect(item!.links, {'YM': ym, 'Spotify': spotify});
    expect(item.source['canonical_id'], key);
  });

  test('inferred aliases and competing editions cannot select a track group', () {
    const key = 'track:fixture';
    const otherSpotify = 'https://open.spotify.com/track/other';
    final projector = CanonicalProjector(
      policy: ProviderSelection(),
      identityKeys: {'track:$alias': key, 'track:$spotify': key, 'track:$ym': key},
      verified: {
        key: {
          ...row,
          'canonical_id': key,
          'links': {'YM': ym, 'Spotify': spotify, 'Y': alias},
          'source_rows': {
            ...row['source_rows'] as Map,
            alias: {'platform': 'Y', 'evidence': 'shared_youtube_resource'},
          },
        },
      },
      directArtwork: const {},
    );
    final aliasOnly = projector.project(MusicKind.track, {
      'name': 'Fixture', 'links': {'Y': alias},
      'link_provenance': {'Y': 'shared_id_alias'},
    });
    expect(aliasOnly!.links, {'Y': alias});
    expect(aliasOnly.source['canonical_id'], isNull);
    final edition = projector.project(MusicKind.track, {
      'name': 'Fixture', 'links': {'Y': alias, 'Spotify': otherSpotify},
    });
    expect(edition!.links, {'Y': alias, 'Spotify': otherSpotify});
    expect(edition.source['canonical_id'], isNull);
  });
}
