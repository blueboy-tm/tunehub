import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:ytmusicapi_dart/ytmusicapi_dart.dart' show YTMusic;

const _artistId = 'UCabcdefghijklmnopqrstuv';
const _gridId = 'MPAD$_artistId';
const _url = 'https://music.youtube.com/channel/$_artistId';
final _artist = MusicItem(kind: MusicKind.artist, name: 'Fixture Artist',
    links: {'YM': _url});

Json _release(String id, {String type = 'Single'}) => {
  'browseId': id, 'title': 'Release $id', 'type': type,
};

Json _song(String id) => {
  'videoId': id, 'title': 'Track $id',
  'artists': [{'name': 'Fixture Artist', 'id': _artistId}],
  'duration_seconds': 180,
};

Json _card(String id) => {
  'musicTwoRowItemRenderer': {
    'title': {'runs': [{'text': 'Release $id', 'navigationEndpoint': {
      'browseEndpoint': {'browseId': id},
    }}]},
    'subtitle': {'runs': [{'text': 'Single'}, {'text': ' • '}, {'text': '2024'}]},
    'thumbnailRenderer': {'musicThumbnailRenderer': {'thumbnail': {
      'thumbnails': [{'url': 'https://example.test/cover.png', 'width': 400, 'height': 400}],
    }}},
  },
};

Json _grid(List<Json> items, {bool continuation = false}) => {
  'contents': {'singleColumnBrowseResultsRenderer': {'tabs': [
    {'tabRenderer': {'content': {'sectionListRenderer': {'contents': [
      {'gridRenderer': {
        'items': items,
        if (continuation) 'continuations': [{'nextContinuationData': {'continuation': 'fixture'}}],
      }},
    ]}}}},
  ]}},
};

class _Client implements YTMusic {
  Json artist = {};
  Json grid = {};
  List<Json> parameterized = [];
  final albums = <String, Json>{};
  final calls = <String>[];
  final bodies = <Json>[];
  bool failBrowse = false;

  @override
  Future<Json> getArtist(String channelId) async {
    calls.add('artist:$channelId');
    return {'name': 'Fixture Artist', ...artist};
  }

  @override
  Future<List> getArtistAlbums(String channelId, String params,
      {int? limit = 100, dynamic order}) async {
    calls.add('releases:$channelId:$params:$limit');
    return parameterized;
  }

  @override
  Future<Json> sendRequest(String endpoint, Json body,
      {String additionalParams = ''}) async {
    calls.add('browse:$endpoint:$additionalParams');
    bodies.add(Json.from(body));
    if (failBrowse) throw StateError('Fixture unavailable');
    return grid;
  }

  @override
  Future<Json> getAlbum(String browseId, {Json? requestData}) async {
    calls.add('album:$browseId');
    return albums[browseId]!;
  }

  @override
  void close({bool force = true}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

YouTubeMusicProvider _provider(_Client client) {
  final provider = YouTubeMusicProvider(clientFactory: () async => client);
  addTearDown(provider.close);
  return provider;
}

Iterable<Hit> _albums(SourceDetail page) => page.children.where((h) => h.kind == 'albums');
Iterable<Hit> _tracks(SourceDetail page) => page.children.where((h) => h.kind == 'tracks');
Map _section(SourceDetail page, String name) => page.metadata['catalog']['sections'][name] as Map;

void main() {
  test('production artist adapter follows MPAD without params, bounded by native ID', () async {
    final c = _Client()
      ..artist = {'singles': {'browseId': _gridId, 'results': [_release('MPREb_preview')]}}
      ..grid = _grid([
        _card('MPREb_first'), _card('MPREb_first'), _card('MPADwrong'),
        _card('MPREb_second'), _card('MPREb_third'),
      ], continuation: true);
    final page = await _provider(c).fetchDetail(_artist, _url,
        const DetailOptions(albumLimit: 2, expandAlbums: 0));
    expect(c.bodies, [{'browseId': _gridId}]);
    expect(c.calls, ['artist:$_artistId', 'browse:browse:']);
    expect(_albums(page).map((h) => h.id), ['MPREb_first', 'MPREb_second']);
    expect(_albums(page).first.releaseType, ReleaseType.single);
    expect(_albums(page).first.year, '2024');
    expect(_albums(page).first.url, 'https://music.youtube.com/browse/MPREb_first');
    expect(_tracks(page), isEmpty);
    final coverage = _section(page, 'singles');
    expect(coverage['endpoint_mode'], 'standalone_grid');
    expect(coverage['grid_continuation_available'], true);
    expect(coverage['grid_rows_truncated'], true);
    expect(coverage['grid_skipped_rows'], 1);
    expect(coverage['coverage'], 'partial');
  });

  test('params-bearing release links keep the SDK path', () async {
    final c = _Client()
      ..artist = {'albums': {'browseId': _gridId, 'params': 'fixture-params'}}
      ..parameterized = [_release('MPREb_album', type: 'Album')];
    final page = await _provider(c).fetchDetail(_artist, _url,
        const DetailOptions(albumLimit: 3, expandAlbums: 0));
    expect(c.calls, ['artist:$_artistId', 'releases:$_gridId:fixture-params:3']);
    expect(c.bodies, isEmpty);
    expect(_albums(page).single.id, 'MPREb_album');
  });

  test('missing or failed standalone grid retains preview without fallback searches', () async {
    for (final fail in [false, true]) {
      final c = _Client()
        ..artist = {'singles': {'browseId': _gridId, 'results': [_release('MPREb_preview')]}}
        ..failBrowse = fail;
      final page = await _provider(c).fetchDetail(_artist, _url,
          const DetailOptions(expandAlbums: 0));
      expect(_albums(page).single.id, 'MPREb_preview');
      expect(_section(page, 'singles')['coverage'], 'partial');
      expect(page.warnings, contains('singles'));
      expect(c.calls, ['artist:$_artistId', 'browse:browse:']);
    }
  });

  test('arbitrary browse IDs without params are not followed as discography', () async {
    final c = _Client()..artist = {'singles': {
      'browseId': 'MPREb_not_a_grid', 'results': [_release('MPREb_preview')],
    }};
    final page = await _provider(c).fetchDetail(_artist, _url,
        const DetailOptions(expandAlbums: 0));
    expect(c.calls, ['artist:$_artistId']);
    expect(_albums(page).single.id, 'MPREb_preview');
    expect(_section(page, 'singles')['coverage'], 'preview_only');
  });

  test('shared release cap preserves singles without displacing existing song rows', () async {
    final c = _Client()..artist = {
      'albums': {'results': [_release('MPREb_album1', type: 'Album'),
        _release('MPREb_album2', type: 'Album')]},
      'singles': {'results': [_release('MPREb_single1'), _release('MPREb_single2')]},
      'songs': {'results': [_song('aaaaaaaaaaa'), _song('bbbbbbbbbbb'), _song('ccccccccccc')]},
      'videos': {'results': [{..._song('ddddddddddd'), 'videoType': 'MUSIC_VIDEO_TYPE_OMV'}]},
    };
    c.albums['MPREb_album1'] = {'title': 'Album', 'type': 'Album',
      'trackCount': 1, 'tracks': [_song('eeeeeeeeeee')]};
    c.albums['MPREb_single1'] = {'title': 'Single', 'type': 'Single',
      'trackCount': 1, 'tracks': [_song('fffffffffff')]};
    final adapter = _provider(c);
    const options = DetailOptions(albumLimit: 2, trackLimit: 3, expandAlbums: 2);
    final first = await adapter.fetchDetail(_artist, _url, options);
    expect(_albums(first).map((h) => h.id), ['MPREb_album1', 'MPREb_single1']);
    // Saturated Songs used to occupy the first three track slots. Preserve
    // those exact rows even when video and release-track candidates exist.
    expect(_tracks(first).map((h) => h.id), ['aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc']);
    expect(_albums(first).first.releaseTracks.single.id, 'eeeeeeeeeee');
    expect(_albums(first).last.releaseTracks.single.id, 'fffffffffff');
    expect(first.metadata['catalog']['releases_found'], 4);
    expect(first.metadata['catalog']['releases_returned'], 2);
    expect(first.metadata['catalog']['tracks_found'], 6);
    expect(first.metadata['catalog']['tracks_returned'], 3);
    expect(c.calls, ['artist:$_artistId', 'album:MPREb_album1', 'album:MPREb_single1']);
    final expanded = await adapter.extendDetail(_artist, _url,
        const DetailOptions(albumLimit: 2, trackLimit: 6, expandAlbums: 2), first);
    expect(_tracks(expanded).map((h) => h.id), [
      'aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc', 'ddddddddddd', 'eeeeeeeeeee', 'fffffffffff',
    ]);
    expect(expanded.metadata['catalog']['reused_releases'], 2);
    expect(c.calls, ['artist:$_artistId', 'album:MPREb_album1', 'album:MPREb_single1', 'artist:$_artistId']);
  });

  test('release expansion cannot displace the historical video prefix', () async {
    final c = _Client()..artist = {
      'singles': {'results': [_release('MPREb_single')]},
      'songs': {'results': [_song('aaaaaaaaaaa')]},
      'videos': {'results': [
        {..._song('bbbbbbbbbbb'), 'videoType': 'MUSIC_VIDEO_TYPE_OMV'},
        {..._song('ccccccccccc'), 'videoType': 'MUSIC_VIDEO_TYPE_OMV'},
      ]},
    };
    c.albums['MPREb_single'] = {'title': 'Single', 'type': 'Single',
      'trackCount': 1, 'tracks': [_song('ddddddddddd')]};
    final page = await _provider(c).fetchDetail(_artist, _url,
        const DetailOptions(albumLimit: 2, trackLimit: 3, expandAlbums: 1));
    expect(_tracks(page).map((h) => h.id), [
      'aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc',
    ]);
    expect(_albums(page).single.releaseTracks.single.id, 'ddddddddddd');
    expect(page.metadata['catalog']['tracks_found'], 4);
    expect(page.metadata['catalog']['tracks_returned'], 3);
    expect(c.calls, ['artist:$_artistId', 'album:MPREb_single']);
  });
}
