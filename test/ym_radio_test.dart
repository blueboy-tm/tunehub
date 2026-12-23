import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:ytmusicapi_dart/ytmusicapi_dart.dart' show YTMusic;

const anchor = 'UCaaaaaaaaaaaaaaaaaaaaaa';
const neighbor = 'UCbbbbbbbbbbbbbbbbbbbbbb';
const guest = 'UCcccccccccccccccccccccc';
const other = 'UCdddddddddddddddddddddd';

Json row(String id, String title, String name, String? artistId) => {
  'videoId': id,
  'title': title,
  'artists': [
    {'name': name, 'id': artistId},
  ],
  'length': '3:00',
  'thumbnail': [
    {
      'url': 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
      'width': 480,
      'height': 360,
    },
  ],
  'videoType': 'MUSIC_VIDEO_TYPE_ATV',
};

class Client implements YTMusic {
  int watchCalls = 0, artistCalls = 0, closes = 0;
  bool stale = false, cancelDuringWatch = false, anchorAsCoCredit = false;
  String seedId = 'aaaaaaaaaaa';
  String artistName = 'Lead';
  @override
  Future<Json> getWatchPlaylist({
    String? videoId,
    String? playlistId,
    int limit = 25,
    bool radio = false,
    bool shuffle = false,
  }) async {
    watchCalls++;
    expect(videoId, 'aaaaaaaaaaa');
    expect(radio, isTrue);
    expect(limit, 15);
    if (cancelDuringWatch) stale = true;
    return {
      'tracks': [
        {
          ...row(seedId, 'Seed', 'Lead', null),
          'artists': [
            {'name': 'Lead', 'id': null},
            {'name': 'Guest', 'id': guest},
          ],
        },
        row('bbbbbbbbbbb', 'Guest track', 'Guest', guest),
        if (anchorAsCoCredit)
          {
            ...row('ccccccccccc', 'Lead second', 'Other', other),
            'artists': [
              {'name': 'Other', 'id': other},
              {'name': 'Lead', 'id': anchor},
            ],
          }
        else
          row('ccccccccccc', 'Lead second', 'Lead', anchor),
        row('ddddddddddd', 'Neighbor track', 'Neighbor', neighbor),
        row('eeeeeeeeeee', 'Neighbor second', 'Neighbor', neighbor),
        row('fffffffffff', 'Other track', 'Other', other),
        row('ggggggggggg', 'Wrong identity', 'Wrong', neighbor),
        {
          ...row('hhhhhhhhhhh', 'Video', 'Neighbor', neighbor),
          'videoType': 'MUSIC_VIDEO_TYPE_UGC',
        },
        row('invalid', 'Invalid', 'Neighbor', neighbor),
        row('iiiiiiiiiii', 'Missing', 'Neighbor', null),
        {
          ...row('jjjjjjjjjjj', 'Unavailable', 'Neighbor', neighbor),
          'isAvailable': false,
        },
      ],
    };
  }

  @override
  Future<Json> getArtist(String channelId) async {
    artistCalls++;
    expect(channelId, anchor);
    return {
      'name': artistName,
      'related': {
        'results': [
          {
            'title': 'Neighbor',
            'browseId': neighbor,
            'thumbnails': [
              {
                'url': 'https://yt3.googleusercontent.com/fixture-profile=s160',
                'width': 160,
                'height': 160,
              },
            ],
          },
          {'title': 'Other', 'browseId': other},
        ],
      },
    };
  }

  @override
  void close({bool force = true}) {
    closes++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MusicItem seed({bool enabled = true, bool private = false}) => MusicItem(
  kind: MusicKind.track,
  name: 'Seed',
  artists: ['Lead', 'Guest'],
  links: private ? {} : {'Y': 'https://www.youtube.com/watch?v=aaaaaaaaaaa'},
  source: {
    'recommendation_allowed_providers': ['Y', if (enabled) 'YM'],
  },
);

void main() {
  test(
    'radio corroborates primary shelf and diversifies without guest drift',
    () async {
      final client = Client();
      final provider = YouTubeMusicProvider(clientFactory: () async => client);
      final rows = await provider.relatedRadio(seed(), cancelled: () => false);
      expect(rows.map((r) => r.title), [
        'Neighbor track',
        'Other track',
        'Lead second',
        'Neighbor second',
      ]);
      expect(
        rows.every(
          (r) =>
              r.evidence == RelatedEvidence.nativeRadio &&
              r.metadataSource == 'youtube_music_radio' &&
              r.mbid.isEmpty,
        ),
        isTrue,
      );
      expect(rows.first.nativeArtistArtwork, isNotEmpty);
      expect(
        rows.first.nativeArtistArtwork.first['entity_url'],
        rows.first.nativeArtistPage,
      );
      expect(rows.first.nativeArtistArtwork.first['role'], 'artistProfile');
      expect(rows.first.artwork.single['entity_url'], rows.first.pages.single);
      expect(rows.first.artwork.single['width'], 480);
      expect(client.artistCalls, 1);
      expect(client.closes, 1);
    },
  );
  test(
    'verified lead ID can be corroborated from structured co-credit',
    () async {
      final client = Client()..anchorAsCoCredit = true;
      final provider = YouTubeMusicProvider(clientFactory: () async => client);
      final public = MusicItem(
        kind: MusicKind.track,
        name: 'Seed',
        artists: ['Lead', 'Guest'],
        links: {
          'Y': 'https://www.youtube.com/watch?v=zzzzzzzzzzz',
          'YM': 'https://music.youtube.com/watch?v=aaaaaaaaaaa',
        },
        source: {
          'recommendation_allowed_providers': ['Y', 'YM'],
        },
      );
      final rows = await provider.relatedRadio(public, cancelled: () => false);
      expect(rows.any((row) => row.title == 'Neighbor track'), isTrue);
      expect(rows.any((row) => row.title == 'Guest track'), isFalse);
      expect(client.artistCalls, 1);
    },
  );

  test(
    'invalid seed, mismatched artist, cancellation and disabled/private abstain',
    () async {
      for (final scenario in [
        'id',
        'artist',
        'cancel',
        'disabled',
        'private',
      ]) {
        final client = Client();
        if (scenario == 'id') client.seedId = 'zzzzzzzzzzz';
        if (scenario == 'artist') client.artistName = 'Wrong';
        if (scenario == 'cancel') client.cancelDuringWatch = true;
        final provider = YouTubeMusicProvider(
          clientFactory: () async => client,
        );
        expect(
          await provider.relatedRadio(
            seed(
              enabled: scenario != 'disabled',
              private: scenario == 'private',
            ),
            cancelled: () => client.stale,
          ),
          isEmpty,
        );
        if (scenario == 'disabled' || scenario == 'private') {
          expect(client.watchCalls, 0);
        } else {
          expect(client.closes, 1);
        }
        if (scenario == 'id' || scenario == 'cancel')
          expect(client.artistCalls, 0);
      }
    },
  );
}
