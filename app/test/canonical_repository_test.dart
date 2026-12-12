import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/discovery/domain/canonical_repository.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  const ym = 'https://music.youtube.com/watch?v=example';
  const spotify = 'https://open.spotify.com/track/example';
  const otherSpotify = 'https://open.spotify.com/track/other';
  Json source(String provider, String url) => {
    'platform': provider, 'url': url, 'name': 'Fixture',
  };
  MusicItem track(String provider, String url) => MusicItem(
    kind: MusicKind.track, name: 'Fixture', links: {provider: url},
  );

  test('only proven components join; conflicting provider URLs stay separate', () {
    final repository = CanonicalRepository();
    expect(repository.rememberVerified(MusicKind.track,
      [source('YM', ym)], 'fixture', hasOpenEntry: (_) => false), isNull);
    final change = repository.rememberVerified(MusicKind.track,
      [source('YM', ym), source('Spotify', spotify)], 'fixture',
      hasOpenEntry: (_) => false)!;
    expect(repository.keyFor(track('Spotify', spotify)), change.key);
    expect(repository.rememberVerified(MusicKind.track,
      [source('YM', ym), source('Spotify', otherSpotify)], 'fixture',
      hasOpenEntry: (_) => false), isNull);
    final projected = repository.projector(ProviderSelection())
      .project(MusicKind.track, track('YM', ym).toJson());
    expect(projected!.links, {'YM': ym, 'Spotify': spotify});
  });

  test('restoring a verified record and clearing it updates the URL index', () {
    final first = CanonicalRepository();
    final change = first.rememberVerified(MusicKind.track,
      [source('YM', ym), source('Spotify', spotify)], 'fixture',
      hasOpenEntry: (_) => false)!;
    final restored = CanonicalRepository();
    restored.restoreVerified(change.key, change.row);
    expect(restored.revision, 1);
    expect(restored.keyFor(track('Spotify', spotify)), change.key);
    restored.forgetVerified(change.key);
    restored.invalidateProjection();
    expect(restored.revision, 2);
    expect(restored.keyFor(track('Spotify', spotify)), 'track:$spotify');
    expect(restored.verifiedEntries, isEmpty);
  });

  test('an extension cannot join a track group with a conflicting stored ISRC', () {
    const youtube = 'https://www.youtube.com/watch?v=example';
    final repository = CanonicalRepository();
    final initial = repository.rememberVerified(
      MusicKind.track,
      [source('YM', ym), {...source('Spotify', spotify), 'isrc': 'TEST0000001'}],
      'direct_identity',
      hasOpenEntry: (_) => false,
    )!;
    expect(repository.rememberVerified(
      MusicKind.track,
      [source('YM', ym), {
        ...source('Y', youtube),
        'isrc': 'TEST0000002',
        'evidence': 'shared_youtube_resource',
        'shared_with': ym,
      }],
      'direct_identity',
      hasOpenEntry: (_) => false,
    ), isNull);
    expect(repository.verifiedKey(MusicKind.track, youtube), isNull);
    expect(repository.verifiedRow(initial.key)!['links'], {'YM': ym, 'Spotify': spotify});
  });
}
