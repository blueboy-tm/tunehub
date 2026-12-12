import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'provider_matrix_test.dart' show MatrixProvider, setup;

class RecordingProvider extends MatrixProvider {
  RecordingProvider(super.platform);

  Hit get recording {
    final url = switch (platform) {
      'YM' => 'https://music.youtube.com/watch?v=abcdefghijk',
      'Y' => 'https://www.youtube.com/watch?v=abcdefghijk',
      _ => 'https://example.test/recording',
    };
    return Hit(
      kind: 'tracks',
      platform: platform,
      id: platform == 'Spotify' ? 'recording' : 'abcdefghijk',
      title: 'Moonless',
      url: url,
      artists: ['Artist'],
      durationMs: 193000,
      youtubeId: platform == 'Spotify' ? '' : 'abcdefghijk',
    );
  }

  @override
  SourceDetail page(int count) => SourceDetail(profile, children: [recording]);

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    if (item.kind == MusicKind.artist) {
      return super.fetchDetail(item, url, options);
    }
    operation('detail');
    expect(url, recording.url);
    return SourceDetail(recording);
  }

  @override
  Future<ProviderResult> searchIdentity(
    MusicKind kind,
    String query, {
    int limit = 10,
  }) async {
    if (kind == MusicKind.artist) {
      return super.searchIdentity(kind, query, limit: limit);
    }
    operation('identity');
    return ProviderResult([recording]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'verified track relationship projects onto a Y-only artist row after restart',
    () async {
      final youtube = RecordingProvider('Y');
      final music = RecordingProvider('YM');
      final spotify = RecordingProvider('Spotify');
      final store = LocalRepository(MemoryIdentityCacheStore());
      final app = setup([youtube, music, spotify], store);
      addTearDown(app.dispose);
      app.updateSettings(active: {'Y'});
      final profile = app.open(
        MusicItem(
          kind: MusicKind.artist,
          name: youtube.profile.title,
          links: {'Y': youtube.profile.url},
        ),
      );
      await profile.load(mode: IdentityResolutionMode.knownOnly);
      final catalogRow = profile.rows(MusicKind.track).single;
      expect(catalogRow.links, {'Y': youtube.recording.url});
      expect(music.requests + spotify.requests, 0);

      app.updateSettings(active: {'Y', 'YM', 'Spotify'});
      final track = app.open(
        MusicItem(
          kind: MusicKind.track,
          name: music.recording.title,
          artists: music.recording.artists,
          links: {'YM': music.recording.url},
        ),
      );
      await track.load(mode: IdentityResolutionMode.missingOnly);
      final all = {
        'Y': youtube.recording.url,
        'YM': music.recording.url,
        'Spotify': spotify.recording.url,
      };
      expect(track.item.links, all);
      expect(app.projectItem(track.item)?.links, all);
      await store.settled;
      final restored = setup([youtube, music, spotify], store);
      addTearDown(restored.dispose);
      await restored.restore();
      restored.updateSettings(active: {'Y', 'YM', 'Spotify'});
      final projected = [
        app.projectItem(catalogRow)?.links,
        restored.projectItem(catalogRow)?.links,
      ];
      expect(
        projected,
        [all, all],
        reason:
            'Both canonical indexes must discover the proven group from its directly fetched Y URL.',
      );
    },
  );
}
