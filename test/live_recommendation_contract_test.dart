// Live, opt-in diagnostics. Run:
// TUNEHUB_LIVE_RECOMMENDATIONS=1 dart test test/live_recommendation_contract_test.dart --reporter expanded
// Only fixed public metadata; no credentials, no account history, no audio.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:ytmusicapi_dart/ytmusicapi_dart.dart';

const _roads = '8a49dba0-253a-4535-b87f-78bb035336ce';
const _pishro = '27de4f0c-3b95-41e1-a49e-4d1cb864c3d3';
const _video = 'r6qM8uSNjjU';
const _timeout = Duration(seconds: 10);
const _ua =
    'TuneHub recommendation contract test (https://github.com/blueboy-tm/tunehub)';
final _backoff = <String>{};
final _lastRequest = <String, DateTime>{};
bool _ymUnavailable = false;

bool _string(Object? v) => v is String && v.trim().isNotEmpty;
bool _uuid(Object? v) =>
    v is String &&
    RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    ).hasMatch(v);
bool _videoId(Object? v) =>
    v is String && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(v);
bool _artistId(Object? v) =>
    v is String && RegExp(r'^UC[A-Za-z0-9_-]{22}$').hasMatch(v);
String _n(Object? x) => x is String ? x.trim().toLowerCase() : '';
Map _map(Object? value, String label) {
  expect(value, isA<Map>(), reason: '[SCHEMA] $label must be an object');
  return value as Map;
}

List _list(Object? value, String label) {
  expect(value, isA<List>(), reason: '[SCHEMA] $label must be a list');
  return value as List;
}

void _nonempty(List rows, String label) {
  expect(
    rows,
    isNotEmpty,
    reason: '[COVERAGE] $label is structurally present but empty',
  );
}

Future<Object?> _json(Uri uri, String label) async {
  if (_backoff.contains(uri.host)) {
    fail(
      '[UPSTREAM] $label not requested: host already failed/refused earlier during this run',
    );
  }
  final last = _lastRequest[uri.host];
  if (last != null) {
    final wait =
        const Duration(milliseconds: 1200) - DateTime.now().difference(last);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }
  _lastRequest[uri.host] = DateTime.now();
  final client = http.Client();
  try {
    final req =
        http.Request('GET', uri)
          ..followRedirects = false
          ..headers['User-Agent'] = _ua
          ..headers['Accept'] = 'application/json';
    final response = await client.send(req).timeout(_timeout);
    if (response.statusCode != 200) {
      _backoff.add(uri.host);
      fail(
        '[UPSTREAM HTTP ${response.statusCode}] $label (not a confirmed parser regression; no retry)',
      );
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(_timeout)) {
      if (bytes.length + chunk.length > 512 * 1024) {
        fail('[SCHEMA] $label exceeded response limit');
      }
      bytes.addAll(chunk);
    }
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      fail('[SCHEMA] $label returned HTTP 200 but no valid JSON');
    }
  } on HandshakeException {
    _backoff.add(uri.host);
    fail(
      '[NETWORK TLS] $label failed certificate negotiation; verification remains enabled',
    );
  } on TimeoutException {
    _backoff.add(uri.host);
    fail('[NETWORK TIMEOUT] $label did not respond');
  } on SocketException {
    _backoff.add(uri.host);
    fail('[NETWORK SOCKET] $label connection failed');
  } on http.ClientException {
    _backoff.add(uri.host);
    fail('[NETWORK HTTP CLIENT] $label connection failed');
  } finally {
    client.close();
  }
}

class _ChartClient extends http.BaseClient {
  final _delegate = http.Client();
  String observation = 'no response';
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    try {
      final response = await _delegate.send(request).timeout(_timeout);
      observation = 'HTTP ${response.statusCode}';
      return response;
    } catch (e) {
      observation = 'transport ${e.runtimeType}';
      rethrow;
    }
  }

  @override
  void close() => _delegate.close();
}

void main() {
  final enabled = Platform.environment['TUNEHUB_LIVE_RECOMMENDATIONS'] == '1';
  group(
    'PUBLIC live recommendation contracts',
    () {
      test(
        'YM SDK: watch radio -> exact primary artist -> related shelf/profile',
        () async {
          YTMusic? c;
          var step = 'anonymous client';
          try {
            c = await YTMusic.create().timeout(_timeout);
            step = 'watch radio/next';
            final data = await c
                .getWatchPlaylist(videoId: _video, limit: 15, radio: true)
                .timeout(_timeout);
            final rows = _list(data['tracks'], 'YM watch tracks');
            _nonempty(rows, 'YM watch tracks');
            final first = _map(rows.first, 'YM watch seed');
            expect(
              first['videoId'],
              _video,
              reason: '[IDENTITY] public seed changed or unavailable',
            );
            final credits = _list(first['artists'], 'YM seed ordered credits');
            _nonempty(credits, 'YM seed credits');
            final lead = _map(credits.first, 'YM lead');
            expect(
              _n(lead['name']),
              'reza pishro',
              reason: '[IDENTITY] seed lead changed',
            );
            final ids = <String>{};
            for (final row in rows.whereType<Map>()) {
              for (final a
                  in (row['artists'] as List? ?? []).whereType<Map>()) {
                if (_n(a['name']) == 'reza pishro' && _artistId(a['id']))
                  ids.add(a['id'] as String);
              }
            }
            expect(
              ids,
              hasLength(1),
              reason:
                  '[IDENTITY/COVERAGE] exact primary artist ID missing or ambiguous',
            );
            expect(
              rows.whereType<Map>().any(
                (r) =>
                    _videoId(r['videoId']) &&
                    _string(r['title']) &&
                    _string(r['length']) &&
                    const {
                      'MUSIC_VIDEO_TYPE_ATV',
                      'MUSIC_VIDEO_TYPE_OMV',
                    }.contains(r['videoType']),
              ),
              isTrue,
              reason: '[SCHEMA] watch track title/id/duration/type missing',
            );
            step = 'artist browse/related';
            final detail = await c.getArtist(ids.single).timeout(_timeout);
            expect(
              _n(detail['name']),
              'reza pishro',
              reason: '[IDENTITY] artist detail disagrees',
            );
            final related = _map(detail['related'], 'YM artist related');
            final peers = _list(related['results'], 'YM related results');
            _nonempty(peers, 'YM related artists');
            expect(
              peers.whereType<Map>().any(
                (p) =>
                    _artistId(p['browseId']) &&
                    _string(p['title']) &&
                    p['thumbnails'] is List &&
                    (p['thumbnails'] as List).whereType<Map>().any(
                      (v) => _string(v['url']),
                    ),
              ),
              isTrue,
              reason:
                  '[SCHEMA/COVERAGE] related artist IDs or profile thumbnails absent',
            );
          } catch (e) {
            _ymUnavailable = true;
            if (e is TestFailure) rethrow;
            fail(
              '[YM $step] SDK/transport failure ${e.runtimeType}; inspect provider before changing parser',
            );
          } finally {
            c?.close();
          }
        },
        timeout: Timeout(Duration(seconds: 35)),
      );

      test(
        'YM app adapter: real radio pages, artist profile provenance and uniqueness',
        () async {
          if (_ymUnavailable)
            fail(
              '[UPSTREAM] YM watch/artist contract failed; adapter probe not repeated',
            );
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          final provider = YouTubeMusicProvider();
          try {
            final seed = MusicItem(
              kind: MusicKind.track,
              name: 'SEPAR (Shield)',
              artists: ['Reza Pishro', 'Tech N9ne', 'Yas'],
              links: {'Y': 'https://www.youtube.com/watch?v=$_video'},
              source: {
                'recommendation_allowed_providers': ['Y', 'YM'],
              },
            );
            final clock = Stopwatch()..start();
            final rows = await provider.relatedRadio(
              seed,
              cancelled: () => clock.elapsed > const Duration(seconds: 15),
            );
            _nonempty(
              rows,
              'production YM adapter (raw SDK contract already passed)',
            );
            final pages = <String>{};
            for (final row in rows) {
              expect(row.pages, hasLength(1));
              final uri = Uri.parse(row.pages.single);
              expect(uri.host, 'music.youtube.com');
              expect(_videoId(uri.queryParameters['v']), isTrue);
              expect(uri.queryParameters['v'], isNot(_video));
              expect(
                pages.add(row.pages.single),
                isTrue,
                reason: '[APP] duplicate canonical page',
              );
              expect(row.artistCredits, isNotEmpty);
              expect(row.durationMs, greaterThan(0));
              for (final image in row.nativeArtistArtwork) {
                expect(
                  image['entity_url'],
                  row.nativeArtistPage,
                  reason: '[APP] image anchors a different artist',
                );
                expect(image['role'], 'artistProfile');
              }
            }
            expect(
              rows.map((r) => _n(r.artistCredits.first)).toSet().length,
              greaterThan(1),
              reason: '[COVERAGE] no cross-primary artist diversity',
            );
            expect(
              rows.any((r) => r.nativeArtistArtwork.isNotEmpty),
              isTrue,
              reason:
                  '[APP/COVERAGE] no native artist profile evidence reached the adapter output',
            );
          } finally {
            provider.close();
          }
        },
        timeout: Timeout(Duration(seconds: 30)),
      );

      test('YM existing identity search: exact public song metadata', () async {
        if (_ymUnavailable)
          fail('[UPSTREAM] earlier YM contract failed; no further requests');
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        final provider = YouTubeMusicProvider();
        try {
          final result = await provider
              .searchIdentity(
                MusicKind.track,
                'SEPAR Shield Reza Pishro',
                limit: 8,
              )
              .timeout(_timeout);
          expect(
            result.warnings,
            isEmpty,
            reason: '[UPSTREAM] provider search is partial',
          );
          expect(
            result.hits.where(
              (h) =>
                  _n(h.title) == 'separ (shield)' &&
                  h.artists.isNotEmpty &&
                  _n(h.artists.first) == 'reza pishro' &&
                  h.durationMs != null &&
                  _videoId(h.id),
            ),
            isNotEmpty,
            reason:
                '[SCHEMA/COVERAGE] exact song title, lead, native ID or duration missing',
          );
        } on TimeoutException {
          fail('[NETWORK TIMEOUT] YM identity search');
        } finally {
          provider.close();
        }
      });

      test(
        'MusicBrainz exact public recording identity and structured credits',
        () async {
          final data = _map(
            await _json(
              Uri.https('musicbrainz.org', '/ws/2/recording/$_roads', {
                'inc': 'artist-credits+url-rels',
                'fmt': 'json',
              }),
              'MusicBrainz recording',
            ),
            'recording',
          );
          expect(data['id'], _roads);
          expect(
            _n(data['title']),
            'roads',
            reason: '[IDENTITY] stable public recording title changed',
          );
          final credits = _list(
            data['artist-credit'],
            'MusicBrainz artist-credit',
          );
          _nonempty(credits, 'MusicBrainz credits');
          final artist = _map(
            _map(credits.first, 'credit')['artist'],
            'credit.artist',
          );
          expect(_uuid(artist['id']), isTrue);
          expect(_n(artist['name']), 'portishead');
        },
      );

      test(
        'ListenBrainz recording batch: recording, ordered artist IDs',
        () async {
          final data = _map(
            await _json(
              Uri.https('api.listenbrainz.org', '/1/metadata/recording/', {
                'recording_mbids': _roads,
                'inc': 'artist tag',
              }),
              'ListenBrainz recording batch',
            ),
            'batch',
          );
          final row = _map(data[_roads], 'batch requested MBID');
          final recording = _map(row['recording'], 'recording');
          expect(_n(recording['name']), 'roads');
          final artist = _map(row['artist'], 'artist');
          expect(_n(artist['name']), 'portishead');
          final credits = _list(artist['artists'], 'artist.artists');
          _nonempty(credits, 'artist credits');
          expect(
            credits.whereType<Map>().any(
              (a) => _uuid(a['artist_mbid']) && _string(a['name']),
            ),
            isTrue,
          );
        },
      );

      for (final (endpoint, algorithm) in [
        ('similar-recordings', KeylessRelatedRecordings.algorithm),
        ('mlhd-similar-recordings', KeylessRelatedRecordings.mlhdAlgorithm),
      ]) {
        test(
          'ListenBrainz Labs $endpoint: seed-reference and scored rows',
          () async {
            final rows = _list(
              await _json(
                Uri.https('labs.api.listenbrainz.org', '/$endpoint/json', {
                  'recording_mbids': _roads,
                  'algorithm': algorithm,
                }),
                endpoint,
              ),
              endpoint,
            );
            _nonempty(rows, endpoint);
            expect(
              rows.whereType<Map>().any(
                (r) =>
                    r['reference_mbid'] == _roads &&
                    _uuid(r['recording_mbid']) &&
                    _string(r['recording_name']) &&
                    _string(r['artist_credit_name']) &&
                    r['score'] is num &&
                    (r['score'] as num).isFinite &&
                    (r['score'] as num) > 0,
              ),
              isTrue,
              reason:
                  '[SCHEMA] correct seed reference / recording ID / scores missing',
            );
          },
        );
      }

      test(
        'ListenBrainz artist metadata and artist radio public contracts',
        () async {
          final metadata = _list(
            await _json(
              Uri.https('api.listenbrainz.org', '/1/metadata/artist/', {
                'artist_mbids': _pishro,
              }),
              'ListenBrainz artist metadata',
            ),
            'artist metadata',
          );
          expect(
            metadata.whereType<Map>().any(
              (r) =>
                  r['artist_mbid'] == _pishro && _n(r['name']) == 'reza pishro',
            ),
            isTrue,
            reason: '[IDENTITY/SCHEMA] requested artist name or MBID absent',
          );
          final radio = _map(
            await _json(
              Uri.https('api.listenbrainz.org', '/1/lb-radio/artist/$_pishro', {
                'mode': 'easy',
                'max_similar_artists': '4',
                'max_recordings_per_artist': '3',
                'pop_begin': '0',
                'pop_end': '100',
              }),
              'ListenBrainz artist radio',
            ),
            'radio',
          );
          final rows = _list(radio[_pishro], 'radio requested primary group');
          _nonempty(rows, 'artist radio primary group');
          expect(
            rows.whereType<Map>().any((r) => _uuid(r['recording_mbid'])),
            isTrue,
          );
        },
      );

      test(
        'Wikidata exact public artist and independent MusicBrainz identifier',
        () async {
          final search = _map(
            await _json(
              Uri.https('www.wikidata.org', '/w/api.php', {
                'action': 'wbsearchentities',
                'search': 'Reza Pishro',
                'language': 'en',
                'type': 'item',
                'limit': '10',
                'format': 'json',
              }),
              'Wikidata exact artist search',
            ),
            'search',
          );
          final rows = _list(search['search'], 'search rows');
          expect(
            rows.whereType<Map>().any(
              (r) => r['id'] == 'Q6411090' && _n(r['label']) == 'reza pishro',
            ),
            isTrue,
            reason: '[IDENTITY/COVERAGE] known exact entity is missing',
          );
          final data = _map(
            await _json(
              Uri.https('www.wikidata.org', '/w/api.php', {
                'action': 'wbgetentities',
                'ids': 'Q6411090',
                'props': 'labels|claims',
                'format': 'json',
              }),
              'Wikidata P434 claim',
            ),
            'entities response',
          );
          final entity = _map(
            _map(data['entities'], 'entities')['Q6411090'],
            'entity',
          );
          final claims = _map(entity['claims'], 'claims');
          final ids = _list(claims['P434'], 'P434');
          expect(
            ids.whereType<Map>().any(
              (r) =>
                  r['rank'] != 'deprecated' &&
                  (r['mainsnak'] as Map?)?['datavalue'] is Map &&
                  ((r['mainsnak'] as Map)['datavalue'] as Map)['value'] ==
                      _pishro,
            ),
            isTrue,
            reason: '[IDENTITY/SCHEMA] expected public artist MBID missing',
          );
        },
      );

      test(
        'iTunes anonymous catalogue verified artist ID and usable song duration',
        () async {
          final data = _map(
            await _json(
              Uri.https('itunes.apple.com', '/lookup', {
                'id': '622879833',
                'entity': 'song',
                'limit': '20',
                'country': 'us',
              }),
              'iTunes artist catalogue',
            ),
            'catalogue',
          );
          final rows = _list(data['results'], 'iTunes results');
          expect(
            rows.whereType<Map>().any(
              (r) =>
                  r['wrapperType'] == 'artist' &&
                  r['artistId'].toString() == '622879833' &&
                  _n(r['artistName']) == 'reza pishro',
            ),
            isTrue,
            reason: '[IDENTITY] artist catalogue header missing',
          );
          expect(
            rows.whereType<Map>().any(
              (r) =>
                  r['kind'] == 'song' &&
                  _string(r['trackName']) &&
                  _string(r['artistName']) &&
                  (r['trackTimeMillis'] is int) &&
                  (r['trackTimeMillis'] as int) > 0,
            ),
            isTrue,
            reason: '[SCHEMA/COVERAGE] song identity or duration absent',
          );
        },
      );

      for (final region in ['TR', PublicMusicCharts.global]) {
        test(
          'public chart $region: production parser and rank metadata',
          () async {
            final transport = _ChartClient();
            final service = PublicMusicCharts(
              clientFactory: () => transport,
              timeout: _timeout,
            );
            final chart = await service.fetch(region);
            expect(
              chart,
              isNotNull,
              reason:
                  '[UPSTREAM if not HTTP 200 / SCHEMA or COVERAGE if HTTP 200] $region chart: ${transport.observation}',
            );
            expect(chart!.region, region);
            expect(chart.items, isNotEmpty);
            expect(
              chart.items.every(
                (r) => r.rank > 0 && _string(r.title) && _string(r.artist),
              ),
              isTrue,
            );
          },
        );
      }
    },
    skip:
        enabled
            ? false
            : 'Opt-in public network checks: set TUNEHUB_LIVE_RECOMMENDATIONS=1',
  );
}
