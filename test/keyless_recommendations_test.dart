import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';

const seedId = '10000000-0000-4000-8000-000000000001';
const resultId = '20000000-0000-4000-8000-000000000002';
const otherId = '30000000-0000-4000-8000-000000000003';
const artist = 'Fixture Artist';
MusicItem item(String name, String id, {String credit = artist}) => MusicItem(
  kind: MusicKind.track,
  name: name,
  artists: [credit],
  links: {'Y': 'https://www.youtube.com/watch?v=$id'},
);
final seed = item('Seed', 'aaaaaaaaaaa');
Map<String, Object> recording(String id, String title, {int length = 180000}) =>
    {
      'id': id,
      'title': title,
      'length': length,
      'artist-credit': [
        {'name': artist, 'joinphrase': ''},
      ],
    };
http.Response json(Object value) => http.Response(jsonEncode(value), 200);

void main() {
  test(
    'MLHD validates reference, positive score, exact credit and deduplicates',
    () async {
      final calls = <Uri>[];
      final source = KeylessRelatedRecordings(
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((request) async {
              final uri = request.url;
              calls.add(uri);
              if (uri.path == '/ws/2/recording/')
                return json({
                  'recordings': [recording(seedId, 'Seed')],
                });
              if (uri.path == '/similar-recordings/json') return json([]);
              if (uri.path == '/mlhd-similar-recordings/json') {
                expect(
                  uri.queryParameters['algorithm'],
                  KeylessRelatedRecordings.mlhdAlgorithm,
                );
                Map row(String id, String reference, int score) => {
                  'recording_mbid': id,
                  'reference_mbid': reference,
                  'score': score,
                  'recording_name': 'Related',
                  'artist_credit_name': artist,
                };
                return json([
                  row(otherId, otherId, 100),
                  row(otherId, seedId, 0),
                  row(resultId, seedId, 1),
                  row(resultId, seedId, 20),
                ]);
              }
              if (uri.path == '/1/metadata/recording/') return json({});
              if (uri.path == '/ws/2/recording/$resultId')
                return json({
                  ...recording(resultId, 'Related'),
                  'artist-credit': [
                    {
                      'name': artist,
                      'artist': {'id': otherId},
                    },
                  ],
                  'relations': [
                    {
                      'type': 'streaming',
                      'url': {
                        'resource':
                            'https://www.youtube.com/watch?v=bbbbbbbbbbb',
                      },
                    },
                  ],
                });
              return json({});
            }),
      );
      final rows = await source.related(
        seed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(rows.single.evidence, RelatedEvidence.mlhdAssociation);
      expect(rows.single.mbid, resultId);
      expect(
        calls.where((uri) => uri.path == '/ws/2/recording/$resultId'),
        hasLength(1),
      );
      expect(
        calls.where((uri) => uri.path == '/ws/2/recording/$otherId'),
        isEmpty,
      );
    },
  );

  test(
    'Apple catalog requires official artist relation and exact recording bridge',
    () async {
      for (final scenario in ['exact', 'wrong', 'outage']) {
        final wrongCredit = scenario == 'wrong';
        final calls = <Uri>[];
        Map track(String id, String title, String credit) => {
          ...recording(id, title),
          'artist-credit': [
            {
              'name': credit,
              'artist': {'id': seedId},
            },
          ],
          'relations': [
            {
              'type': 'streaming',
              'url': {
                'resource': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
              },
            },
          ],
        };
        final source = KeylessRelatedRecordings(
          musicBrainzInterval: Duration.zero,
          clientFactory:
              () => MockClient((request) async {
                final uri = request.url;
                calls.add(uri);
                if (uri.path == '/ws/2/recording/' &&
                    scenario == 'outage' &&
                    uri.queryParameters['query']!.contains('Catalog song')) {
                  return http.Response('', 503);
                }
                if (uri.path == '/ws/2/recording/')
                  return json({
                    'recordings': [
                      if (uri.queryParameters['query']!.contains(
                        'Catalog song',
                      ))
                        track(
                          resultId,
                          'Catalog song',
                          wrongCredit ? 'Wrong credit' : artist,
                        )
                      else
                        track(seedId, 'Seed', artist),
                    ],
                  });
                if (uri.path == '/ws/2/artist/$seedId')
                  return json({
                    'id': seedId,
                    'name': artist,
                    'relations': [
                      {
                        'type': 'streaming',
                        'url': {
                          'resource':
                              'https://music.apple.com/us/artist/fixture/12345',
                        },
                      },
                    ],
                  });
                if (uri.host == 'itunes.apple.com') {
                  expect(uri.queryParameters, {
                    'id': '12345',
                    'entity': 'song',
                    'limit': '20',
                    'country': 'us',
                  });
                  return json({
                    'results': [
                      {
                        'wrapperType': 'artist',
                        'artistId': 12345,
                        'artistName': artist,
                      },
                      {
                        'wrapperType': 'track',
                        'kind': 'song',
                        'artistId': 12345,
                        'trackId': 42,
                        'trackName': 'Catalog song',
                        'artistName': artist,
                        'trackTimeMillis': 180000,
                        'previewUrl': 'https://example.test/preview',
                        'artworkUrl100': 'https://example.test/image',
                      },
                    ],
                  });
                }
                if (uri.path == '/ws/2/recording/$resultId')
                  return json(track(resultId, 'Catalog song', artist));
                return json({});
              }),
        );
        final rows = await source.related(
          seed,
          durationMs: 180000,
          cancelled: () => false,
        );
        expect(
          calls.where((uri) => uri.host == 'itunes.apple.com'),
          hasLength(1),
        );
        if (wrongCredit) {
          expect(rows, isEmpty);
        } else if (scenario == 'outage') {
          expect(rows.single.evidence, RelatedEvidence.appleCatalog);
          expect(rows.single.metadataSource, 'apple_catalog');
          expect(rows.single.pages, isEmpty);
          expect(rows.single.durationMs, 180000);
        } else {
          expect(rows.single.evidence, RelatedEvidence.appleCatalog);
          expect(rows.single.pages, [
            'https://www.youtube.com/watch?v=bbbbbbbbbbb',
          ]);
        }
      }
    },
  );

  test('MLHD TLS failure abstains and backs off the Labs host', () async {
    var mlhdCalls = 0;
    final source = KeylessRelatedRecordings(
      musicBrainzInterval: Duration.zero,
      clientFactory:
          () => MockClient((request) async {
            final uri = request.url;
            if (uri.path == '/ws/2/recording/')
              return json({
                'recordings': [recording(seedId, 'Seed')],
              });
            if (uri.path == '/mlhd-similar-recordings/json') {
              mlhdCalls++;
              throw const HandshakeException('Hostname mismatch');
            }
            return json({});
          }),
    );
    for (var i = 0; i < 2; i++) {
      final result = await source.relatedWithStatus(
        seed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(result.rows, isEmpty);
      expect(result.status, RelatedRecordingStatus.unavailable);
    }
    expect(mlhdCalls, 1);
  });

  test(
    'SEPAR recording miss and Labs TLS failure use independently verified artist catalog',
    () async {
      const pishro = '27de4f0c-3b95-41e1-a49e-4d1cb864c3d3';
      const name = 'Reza Pishro';
      for (final scenario in [
        'detail',
        'metadata',
        'ambiguous label',
        'ambiguous ID',
        'wrong name',
        'conflicting detail',
        'denied',
        'denied Labs',
        'private',
        'offline',
        'coequal',
      ]) {
        final calls = <Uri>[];
        final shield = MusicItem(
          kind: MusicKind.track,
          name: 'SEPAR (Shield)',
          artists:
              scenario == 'coequal'
                  ? ['$name & Tech N9ne']
                  : [name, 'Tech N9ne', 'یاس'],
          links:
              scenario == 'private'
                  ? {'Y': 'https://example.test/private'}
                  : scenario == 'offline'
                  ? {'Local': 'file:///fixture.mp3'}
                  : {
                    'Y': 'https://www.youtube.com/watch?v=r6qM8uSNjjU',
                    'Spotify':
                        'https://open.spotify.com/track/76pfGRr1TiOUeaFW8vpVZd',
                  },
        );
        final original = jsonEncode(shield.toJson());
        final source = KeylessRelatedRecordings(
          musicBrainzInterval: Duration.zero,
          clientFactory:
              () => MockClient((request) async {
                final uri = request.url;
                calls.add(uri);
                if (uri.path == '/ws/2/recording/') {
                  if (scenario == 'denied') return http.Response('', 403);
                  return json({'count': 0, 'recordings': []});
                }
                if (uri.path == '/recording-search/json') {
                  if (scenario == 'denied Labs') return http.Response('', 429);
                  throw const HandshakeException('Hostname mismatch');
                }
                if (uri.queryParameters['action'] == 'wbsearchentities') {
                  expect(uri.queryParameters['search'], name);
                  return json({
                    'search': [
                      {'id': 'Q6411090', 'label': name},
                      if (scenario == 'ambiguous label')
                        {'id': 'Q123', 'label': name},
                    ],
                  });
                }
                if (uri.queryParameters['action'] == 'wbgetentities') {
                  Map claim(String id) => {
                    'rank': 'normal',
                    'mainsnak': {
                      'datavalue': {'value': id},
                    },
                  };
                  return json({
                    'entities': {
                      'Q6411090': {
                        'id': 'Q6411090',
                        'labels': {
                          'en': {'value': name},
                        },
                        'claims': {
                          'P434': [
                            claim(pishro),
                            if (scenario == 'ambiguous ID') claim(otherId),
                          ],
                        },
                      },
                    },
                  });
                }
                if (uri.path == '/ws/2/artist/$pishro') {
                  return json(
                    scenario == 'detail'
                        ? {'id': pishro, 'name': name, 'relations': []}
                        : scenario == 'conflicting detail'
                        ? {'id': otherId, 'name': name}
                        : {},
                  );
                }
                if (uri.path == '/1/metadata/artist/') {
                  return json([
                    {
                      'artist_mbid': pishro,
                      'mbid': pishro,
                      'name':
                          scenario == 'wrong name' ? 'Different artist' : name,
                    },
                  ]);
                }
                if (uri.path == '/ws/2/recording') {
                  expect(uri.queryParameters['artist'], pishro);
                  return json({
                    'recordings': [
                      {
                        ...recording(resultId, 'Catalog song'),
                        'artist-credit': [
                          {
                            'name': name,
                            'artist': {'id': pishro},
                          },
                        ],
                        'relations': [
                          {
                            'type': 'streaming',
                            'url': {
                              'resource':
                                  'https://www.youtube.com/watch?v=bbbbbbbbbbb',
                            },
                          },
                        ],
                      },
                    ],
                  });
                }
                return json({});
              }),
        );
        final result = await source.relatedWithStatus(
          shield,
          durationMs: 433000,
          cancelled: () => false,
        );
        expect(jsonEncode(shield.toJson()), original);
        expect(
          calls.where(
            (uri) =>
                uri.path.contains('similar-recordings') ||
                uri.path.contains('/tags'),
          ),
          isEmpty,
        );
        if (scenario == 'detail' || scenario == 'metadata') {
          expect(result.status, RelatedRecordingStatus.available);
          expect(result.rows.single.evidence, RelatedEvidence.artistCatalog);
          expect(result.rows.single.primaryArtistId, pishro);
        } else {
          expect(result.rows, isEmpty, reason: scenario);
          expect(calls.where((uri) => uri.path == '/ws/2/recording'), isEmpty);
        }
        if (scenario == 'private' || scenario == 'offline')
          expect(calls, isEmpty);
        if (scenario == 'denied' ||
            scenario == 'denied Labs' ||
            scenario == 'coequal') {
          expect(calls.where((uri) => uri.host == 'www.wikidata.org'), isEmpty);
        }
      }
    },
  );

  test('ambiguous seed can use corroborated primary artist only', () async {
    for (final verifiedPage in [true, false]) {
      final calls = <Uri>[];
      Map track(String id, String title) => {
        ...recording(id, title),
        'artist-credit': [
          {
            'name': artist,
            'artist': {'id': seedId},
          },
        ],
        'relations': [
          {
            'type': 'streaming',
            'url': {'resource': 'https://www.youtube.com/watch?v=bbbbbbbbbbb'},
          },
        ],
      };
      final source = KeylessRelatedRecordings(
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((request) async {
              final uri = request.url;
              calls.add(uri);
              if (uri.path == '/ws/2/recording/')
                return json({
                  'recordings': [track(seedId, 'Seed'), track(otherId, 'Seed')],
                });
              if (uri.path == '/1/metadata/recording/')
                return json({
                  seedId: {
                    'recording': {
                      'name': 'Seed',
                      'url_rels': [
                        {
                          'type': 'streaming',
                          'url':
                              verifiedPage
                                  ? seed.links['Y']
                                  : 'https://www.youtube.com/watch?v=ccccccccccc',
                        },
                      ],
                    },
                    'artist': {
                      'name': artist,
                      'artists': [
                        {'name': artist, 'artist_mbid': seedId},
                      ],
                    },
                  },
                });
              if (uri.path == '/ws/2/recording')
                return json({
                  'recordings': [track(resultId, 'Catalog song')],
                });
              return json({});
            }),
      );
      final rows = await source.related(
        seed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(
        calls.where((uri) => uri.path.endsWith('similar-recordings/json')),
        isEmpty,
      );
      if (verifiedPage) {
        expect(rows.single.evidence, RelatedEvidence.artistCatalog);
      } else {
        expect(rows, isEmpty);
        expect(calls.where((uri) => uri.path == '/ws/2/recording'), isEmpty);
      }
    }
  });

  test(
    'TLS failure is unavailable, respects backoff and does not cache empty',
    () async {
      var now = DateTime.utc(2026);
      var fail = true;
      var calls = 0;
      final source = KeylessRelatedRecordings(
        clock: () => now,
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((_) async {
              calls++;
              if (fail) throw const HandshakeException('Hostname mismatch');
              return json([]);
            }),
      );
      Future<RelatedRecordingResult> load() => source.relatedWithStatus(
        seed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect((await load()).status, RelatedRecordingStatus.unavailable);
      final failedCalls = calls;
      expect((await load()).status, RelatedRecordingStatus.unavailable);
      expect(calls, failedCalls);
      now = now.add(const Duration(seconds: 31));
      fail = false;
      final result = await load();
      expect(result.status, RelatedRecordingStatus.available);
      expect(result.rows, isEmpty);
      expect(calls, greaterThan(failedCalls));
      final successfulCalls = calls;
      expect((await load()).rows, isEmpty);
      expect(calls, successfulCalls);
    },
  );

  test(
    'public metadata flow is keyless, validates exact relations and caches',
    () async {
      final requests = <Uri>[];
      final source = KeylessRelatedRecordings(
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((request) async {
              requests.add(request.url);
              expect(request.method, 'GET');
              expect(
                request.headers.keys.map((s) => s.toLowerCase()),
                isNot(contains('authorization')),
              );
              expect(
                request.url.queryParameters.keys,
                isNot(contains('api_key')),
              );
              expect(request.followRedirects, isFalse);
              if (request.url.path == '/1/metadata/recording/') return json({});
              if (request.url.path == '/ws/2/recording/') {
                return json({
                  'count': 1,
                  'recordings': [recording(seedId, 'Seed')],
                });
              }
              if (request.url.host == 'labs.api.listenbrainz.org') {
                expect(request.url.queryParameters['recording_mbids'], seedId);
                return json([
                  {
                    'recording_mbid': resultId,
                    'recording_name': 'Related',
                    'artist_credit_name': artist,
                    'reference_mbid': seedId,
                    'score': 44,
                  },
                  {
                    'recording_mbid': otherId,
                    'recording_name': 'Wrong seed',
                    'artist_credit_name': artist,
                    'reference_mbid': otherId,
                    'score': 100,
                  },
                ]);
              }
              if (request.url.path == '/ws/2/recording/$seedId')
                return json({...recording(seedId, 'Seed'), 'relations': []});
              expect(request.url.path, '/ws/2/recording/$resultId');
              return json({
                ...recording(resultId, 'Related'),
                'artist-credit': [
                  {
                    'name': artist,
                    'artist': {'id': seedId},
                  },
                ],
                'relations': [
                  {
                    'type': 'free streaming',
                    'url': {
                      'resource': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
                    },
                  },
                  {
                    'type': 'streaming',
                    'url': {'resource': 'https://elsewhere.test/private'},
                  },
                  {
                    'type': 'lyrics',
                    'url': {
                      'resource': 'https://www.youtube.com/watch?v=ccccccccccc',
                    },
                  },
                  {
                    'type': 'streaming',
                    'ended': true,
                    'url': {
                      'resource': 'https://www.youtube.com/watch?v=ddddddddddd',
                    },
                  },
                ],
              });
            }),
      );
      final result = await source.related(
        seed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(result.single.pages, [
        'https://www.youtube.com/watch?v=bbbbbbbbbbb',
      ]);
      expect(result.single.mbid, resultId);
      expect(requests, hasLength(6));
      expect(
        await source.related(seed, durationMs: 180000, cancelled: () => false),
        same(result),
      );
      expect(requests, hasLength(6));
    },
  );

  test(
    'ambiguous or conflicting duration seed never reaches similarity API',
    () async {
      for (final rows in [
        [recording(seedId, 'Seed'), recording(otherId, 'Seed')],
        [recording(seedId, 'Seed', length: 240000)],
      ]) {
        var calls = 0;
        final source = KeylessRelatedRecordings(
          musicBrainzInterval: Duration.zero,
          clientFactory:
              () => MockClient((_) async {
                calls++;
                return json({'count': rows.length, 'recordings': rows});
              }),
        );
        expect(
          await source.related(
            seed,
            durationMs: 180000,
            cancelled: () => false,
          ),
          isEmpty,
        );
        expect(calls, rows.length > 1 ? 1 : 3);
      }
    },
  );

  test('unresolved multilingual collaboration abstains', () async {
    final calls = <Uri>[];
    final source = KeylessRelatedRecordings(
      musicBrainzInterval: Duration.zero,
      clientFactory:
          () => MockClient((request) async {
            final uri = request.url;
            calls.add(uri);
            if (uri.host == 'musicbrainz.org') return http.Response('', 503);
            if (uri.host == 'labs.api.listenbrainz.org') return json([]);
            if (uri.queryParameters['action'] == 'wbsearchentities') {
              expect(uri.queryParameters['search'], artist);
              return json({
                'search': [
                  {'id': 'Q123', 'label': artist},
                ],
              });
            }
            if (uri.queryParameters['action'] == 'wbgetentities') {
              return json({
                'entities': {
                  'Q123': {
                    'id': 'Q123',
                    'labels': {
                      'en': {'value': artist},
                    },
                    'claims': {
                      'P434': [
                        {
                          'rank': 'normal',
                          'mainsnak': {
                            'datavalue': {'value': seedId},
                          },
                        },
                      ],
                    },
                  },
                },
              });
            }
            if (uri.path == '/1/metadata/artist/') {
              return json([
                {
                  'artist_mbid': seedId,
                  'mbid': seedId,
                  'name': artist,
                  'tag': {
                    'artist': [
                      {'artist_mbid': seedId, 'tag': 'persian rap', 'count': 2},
                    ],
                  },
                },
              ]);
            }
            if (uri.path == '/1/lb-radio/artist/$seedId') return json({});
            if (uri.path == '/1/lb-radio/tags') {
              expect(uri.queryParameters['tag'], 'persian rap');
              return json([
                {'recording_mbid': resultId, 'tag_count': 1},
              ]);
            }
            expect(uri.path, '/1/metadata/recording/');
            return json({
              resultId: {
                'recording': {
                  'name': 'Other track',
                  'url_rels': [
                    {
                      'type': 'streaming',
                      'url': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
                    },
                  ],
                },
                'artist': {
                  'name': 'Other',
                  'artists': [
                    {'name': 'Other', 'artist_mbid': otherId},
                  ],
                },
              },
            });
          }),
    );
    final rows = await source.related(
      MusicItem(
        kind: MusicKind.track,
        name: 'Synthetic collaboration',
        artists: [artist, 'هنرمند مهمان'],
        links: seed.links,
      ),
      durationMs: 180000,
      cancelled: () => false,
    );
    expect(rows, isEmpty);
    expect(
      calls.where((uri) => uri.path.contains('similar-recordings')),
      isEmpty,
    );
    // A known public recording ID can still lack batch/detail metadata.
    final known = await source.related(
      MusicItem(
        kind: MusicKind.track,
        name: 'Synthetic collaboration',
        artists: [artist, 'هنرمند مهمان'],
        links: seed.links,
        source: {
          'recommendation_source': 'musicbrainz',
          'recommendation_mbid': otherId,
        },
      ),
      durationMs: 180000,
      cancelled: () => false,
    );
    expect(known, isEmpty);
  });

  test('access refusal backs off and cancellation prevents requests', () async {
    var calls = 0;
    final source = KeylessRelatedRecordings(
      musicBrainzInterval: Duration.zero,
      clientFactory:
          () => MockClient((_) async {
            calls++;
            return http.Response('', 403);
          }),
    );
    expect(
      await source.related(seed, durationMs: 180000, cancelled: () => true),
      isEmpty,
    );
    expect(calls, 0);
    expect(
      await source.related(seed, durationMs: 180000, cancelled: () => false),
      isEmpty,
    );
    expect(
      await source.related(seed, durationMs: 180000, cancelled: () => false),
      isEmpty,
    );
    expect(calls, 1);
  });

  test(
    'unverified artist radio is excluded even with positive track listens',
    () async {
      final calls = <Uri>[];
      final source = KeylessRelatedRecordings(
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((request) async {
              calls.add(request.url);
              if (request.url.path == '/1/metadata/recording/') return json({});
              if (request.url.path == '/ws/2/recording/') {
                return json({
                  'count': 1,
                  'recordings': [
                    {
                      ...recording(seedId, 'Seed'),
                      'artist-credit': [
                        {
                          'name': artist,
                          'artist': {'id': seedId},
                        },
                      ],
                    },
                  ],
                });
              }
              if (request.url.host == 'labs.api.listenbrainz.org')
                return json([]);
              if (request.url.path == '/ws/2/recording/$seedId') {
                return json({
                  ...recording(seedId, 'Seed'),
                  'relations': [],
                  'artist-credit': [
                    {
                      'name': artist,
                      'artist': {'id': seedId},
                    },
                  ],
                });
              }
              if (request.url.path == '/1/lb-radio/artist/$seedId') {
                return json({
                  otherId: [
                    {
                      'recording_mbid': resultId,
                      'similar_artist_mbid': otherId,
                      'total_listen_count': 50,
                    },
                    {
                      'recording_mbid': resultId,
                      'similar_artist_mbid': otherId,
                      'total_listen_count': 50,
                    },
                    {
                      'recording_mbid': seedId,
                      'similar_artist_mbid': otherId,
                      'total_listen_count': 50,
                    },
                  ],
                });
              }
              if (request.url.path == '/ws/2/recording')
                return json({'recordings': []});
              expect(request.url.path, '/ws/2/recording/$resultId');
              return json({
                ...recording(resultId, 'New song'),
                'artist-credit': [
                  {
                    'name': 'Other',
                    'artist': {'id': otherId},
                  },
                ],
                'relations': [
                  {
                    'type': 'free streaming',
                    'url': {
                      'resource': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
                    },
                  },
                ],
              });
            }),
      );
      final rows = await source.related(
        seed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(rows, isEmpty);
      expect(
        calls.where((uri) => uri.path == '/ws/2/recording/$resultId'),
        isEmpty,
      );
    },
  );

  test('even exact seed genre tags do not qualify for radio', () async {
    final source = KeylessRelatedRecordings(
      musicBrainzInterval: Duration.zero,
      clientFactory:
          () => MockClient((request) async {
            if (request.url.path == '/1/metadata/recording/') return json({});
            if (request.url.path == '/ws/2/recording/') {
              return json({
                'count': 1,
                'recordings': [recording(seedId, 'Seed')],
              });
            }
            if (request.url.host == 'labs.api.listenbrainz.org')
              return json([]);
            if (request.url.path == '/ws/2/recording/$seedId') {
              return json({
                ...recording(seedId, 'Seed'),
                'relations': [],
                'tags': [
                  {'name': 'pop', 'count': 100},
                  {'name': 'persian pop', 'count': 2},
                ],
              });
            }
            if (request.url.path == '/1/lb-radio/tags') {
              expect(request.url.queryParameters['tag'], 'persian pop');
              return json([
                {'recording_mbid': resultId, 'tag_count': 2},
              ]);
            }
            expect(request.url.path, '/ws/2/recording/$resultId');
            return json({
              ...recording(resultId, 'New song'),
              'relations': [
                {
                  'type': 'free streaming',
                  'url': {
                    'resource': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
                  },
                },
              ],
            });
          }),
    );
    final rows = await source.related(
      seed,
      durationMs: 180000,
      cancelled: () => false,
    );
    expect(rows, isEmpty);
  });

  test('bounded direct artist catalog is explicitly weak fallback', () async {
    final source = KeylessRelatedRecordings(
      musicBrainzInterval: Duration.zero,
      clientFactory:
          () => MockClient((request) async {
            if (request.url.path == '/1/metadata/recording/') return json({});
            if (request.url.path == '/ws/2/recording/') {
              return json({
                'count': 1,
                'recordings': [recording(seedId, 'Seed')],
              });
            }
            if (request.url.host == 'labs.api.listenbrainz.org')
              return json([]);
            if (request.url.path == '/ws/2/recording/$seedId') {
              return json({
                ...recording(seedId, 'Seed'),
                'relations': [],
                'artist-credit': [
                  {
                    'name': artist,
                    'artist': {'id': seedId},
                  },
                ],
              });
            }
            if (request.url.path == '/1/lb-radio/artist/$seedId')
              return json({});
            expect(request.url.path, '/ws/2/recording');
            expect(request.url.queryParameters['artist'], seedId);
            return json({
              'recordings': [
                {
                  ...recording(resultId, 'Catalog song'),
                  'artist-credit': [
                    {
                      'name': artist,
                      'artist': {'id': seedId},
                    },
                  ],
                  'relations': [
                    {
                      'type': 'streaming',
                      'url': {
                        'resource':
                            'https://www.youtube.com/watch?v=bbbbbbbbbbb',
                      },
                    },
                  ],
                },
              ],
            });
          }),
    );
    final rows = await source.related(
      seed,
      durationMs: 180000,
      cancelled: () => false,
    );
    expect(rows.single.evidence, RelatedEvidence.artistCatalog);
  });

  test(
    'batch seed fallback does not admit genre-only results and respects policy',
    () async {
      Map<String, Object> batchRow(
        String title,
        String credit,
        String id,
        List<Map<String, String>> links, {
        bool tagged = false,
      }) => {
        'recording': {'name': title, 'length': 180000, 'url_rels': links},
        'artist': {
          'name': credit,
          'artists': [
            {'artist_mbid': id, 'name': credit, 'join_phrase': ''},
          ],
        },
        'tag': {
          'artist': [
            if (tagged)
              {'artist_mbid': id, 'tag': 'persian hip hop', 'count': 1},
          ],
          'recording': [],
          'release_group': [],
        },
      };
      final calls = <Uri>[];
      final source = KeylessRelatedRecordings(
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((request) async {
              final uri = request.url;
              calls.add(uri);
              if (uri.host == 'musicbrainz.org') return http.Response('', 503);
              if (uri.path == '/recording-search/json')
                return json([
                  {
                    'recording_mbid': seedId,
                    'recording_name': 'Seed',
                    'artist_credit_name': artist,
                  },
                  {
                    'recording_mbid': otherId,
                    'recording_name': 'Seed',
                    'artist_credit_name': 'Cover',
                  },
                ]);
              if (uri.path.endsWith('similar-recordings/json')) return json([]);
              if (uri.path.startsWith('/ws/2/artist/')) return json({});
              if (uri.path.startsWith('/1/lb-radio/artist/')) return json({});
              if (uri.path == '/1/lb-radio/tags') {
                expect(uri.queryParameters['tag'], 'persian hip hop');
                return json([
                  {'recording_mbid': otherId, 'tag_count': 2},
                  {'recording_mbid': resultId, 'tag_count': 1},
                ]);
              }
              expect(uri.path, '/1/metadata/recording/');
              expect(uri.queryParameters['inc'], 'artist tag');
              if (uri.queryParameters['recording_mbids'] == seedId) {
                return json({
                  seedId: batchRow('Seed', artist, seedId, [], tagged: true),
                });
              }
              return json({
                otherId: batchRow('Sparse', artist, 'malformed', []),
                resultId: batchRow('Related', artist, seedId, [
                  {
                    'type': 'free streaming',
                    'url': 'https://www.youtube.com/watch?v=bbbbbbbbbbb',
                  },
                  {
                    'type': 'streaming',
                    'url':
                        'https://open.spotify.com/track/1234567890123456789012',
                  },
                  {
                    'type': 'streaming',
                    'url': 'https://soundcloud.com/artist/song',
                  },
                ]),
              });
            }),
      );
      final publicSeed = MusicItem(
        kind: MusicKind.track,
        name: 'Seed',
        artists: [artist],
        links: seed.links,
        source: {
          'recommendation_allowed_providers': ['Y'],
        },
      );
      final rows = await source.related(
        publicSeed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(rows, isEmpty);
      expect(calls.where((uri) => uri.path == '/1/lb-radio/tags'), isEmpty);
      final before = calls.length;
      final disabled = MusicItem(
        kind: MusicKind.track,
        name: 'Seed',
        artists: [artist],
        links: seed.links,
        source: {
          'recommendation_allowed_providers': ['Spotify'],
        },
      );
      expect(
        await source.related(
          disabled,
          durationMs: 180000,
          cancelled: () => false,
        ),
        isEmpty,
      );
      expect(calls.length, before);
    },
  );

  test(
    'direct batch rejects mismatched credits without weak fallback',
    () async {
      const weakId = '40000000-0000-4000-8000-000000000004';
      const sparseId = '50000000-0000-4000-8000-000000000005';
      Map<String, Object> row(String title, String credit, String? video) => {
        'recording': {
          'name': title,
          'length': 180000,
          'url_rels': [
            if (video != null)
              {
                'type': 'free streaming',
                'url': 'https://www.youtube.com/watch?v=$video',
              },
          ],
        },
        'artist': {
          'name': credit,
          'artists': [
            {'artist_mbid': seedId, 'name': credit, 'join_phrase': ''},
          ],
        },
        'tag': {
          'recording': [
            {'tag': 'persian hip hop', 'count': 1},
          ],
        },
      };
      final source = KeylessRelatedRecordings(
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((request) async {
              final uri = request.url;
              if (uri.path == '/ws/2/recording/')
                return json({
                  'count': 1,
                  'recordings': [recording(seedId, 'Seed')],
                });
              if (uri.path == '/similar-recordings/json')
                return json([
                  for (final (id, title) in [
                    (sparseId, 'Sparse'),
                    (otherId, 'Wrong'),
                    (resultId, 'Strong'),
                  ])
                    {
                      'recording_mbid': id,
                      'recording_name': title,
                      'artist_credit_name': artist,
                      'reference_mbid': seedId,
                      'score': 25,
                    },
                ]);
              if (uri.path.startsWith('/1/lb-radio/artist/')) return json({});
              if (uri.path == '/1/lb-radio/tags')
                return json([
                  {'recording_mbid': weakId, 'tag_count': 1},
                ]);
              if (uri.path == '/ws/2/recording')
                return json({'recordings': []});
              expect(uri.path, '/1/metadata/recording/');
              if (uri.queryParameters['recording_mbids'] == weakId) {
                return json({weakId: row('Weak', artist, 'ccccccccccc')});
              }
              return json({
                seedId: row('Seed', artist, 'aaaaaaaaaaa'),
                sparseId: row('Sparse', artist, null),
                otherId: row('Wrong', 'Wrong credit', 'ddddddddddd'),
                resultId: row('Strong', artist, 'bbbbbbbbbbb'),
              });
            }),
      );
      final rows = await source.related(
        seed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(rows.map((r) => r.mbid), [resultId, sparseId]);
      expect(rows.last.pages, isEmpty);
      expect(rows.last.durationMs, 180000);
      expect(rows.map((r) => r.evidence), [
        RelatedEvidence.recordingAssociation,
        RelatedEvidence.recordingAssociation,
      ]);
      expect(
        rows.every((r) => r.metadataSource == 'listenbrainz_batch'),
        isTrue,
      );
    },
  );

  test(
    'combined coequal credit cannot identify a primary artist by order alone',
    () async {
      final calls = <Uri>[];
      final source = KeylessRelatedRecordings(
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((request) async {
              calls.add(request.url);
              if (request.url.path == '/ws/2/recording/')
                return json({
                  'count': 1,
                  'recordings': [
                    {
                      ...recording(seedId, 'Seed'),
                      'artist-credit': [
                        {
                          'name': artist,
                          'artist': {'id': seedId},
                          'joinphrase': ' & ',
                        },
                        {
                          'name': 'Other',
                          'artist': {'id': otherId},
                          'joinphrase': '',
                        },
                      ],
                    },
                  ],
                });
              return json(
                request.url.path == '/1/metadata/recording/' ? {} : [],
              );
            }),
      );
      final rows = await source.related(
        item('Seed', 'aaaaaaaaaaa', credit: '$artist & Other'),
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(rows, isEmpty);
      expect(
        calls.where(
          (uri) =>
              uri.path == '/ws/2/recording' ||
              uri.path.startsWith('/1/lb-radio/artist/'),
        ),
        isEmpty,
      );
    },
  );

  test(
    'recurring primary co-credits qualify collaborators; guest drift and one-off pairs do not',
    () async {
      const guestId = '40000000-0000-4000-8000-000000000004';
      const song2 = '50000000-0000-4000-8000-000000000005';
      const song3 = '60000000-0000-4000-8000-000000000006';
      const song4 = '70000000-0000-4000-8000-000000000007';
      const song5 = '80000000-0000-4000-8000-000000000008';
      const song6 = '90000000-0000-4000-8000-000000000009';
      Map track(
        String id,
        String title,
        List<(String, String)> credits, {
        String? page,
      }) => {
        'id': id,
        'title': title,
        'length': 180000,
        'artist-credit': [
          for (final (index, credit) in credits.indexed)
            {
              'name': credit.$2,
              'artist': {'id': credit.$1},
              'joinphrase': index == credits.length - 1 ? '' : ' feat. ',
            },
        ],
        'relations': [
          if (page != null)
            {
              'type': 'streaming',
              'url': {'resource': 'https://www.youtube.com/watch?v=$page'},
            },
        ],
      };
      final lead = (seedId, artist),
          collaborator = (otherId, 'Collaborator'),
          guest = (guestId, 'Guest');
      final browsed = <String>[];
      final source = KeylessRelatedRecordings(
        musicBrainzInterval: Duration.zero,
        clientFactory:
            () => MockClient((request) async {
              final uri = request.url;
              if (uri.path == '/ws/2/recording/')
                return json({
                  'count': 1,
                  'recordings': [
                    track(seedId, 'Seed', [lead]),
                  ],
                });
              if (uri.path.endsWith('similar-recordings/json')) return json([]);
              if (uri.path.startsWith('/ws/2/artist/')) return json({});
              if (uri.path == '/1/metadata/recording/') return json({});
              if (uri.path == '/ws/2/recording') {
                final artistId = uri.queryParameters['artist']!;
                browsed.add(artistId);
                if (artistId == seedId)
                  return json({
                    'recordings': [
                      track(song2, 'Pair One', [lead, collaborator, guest]),
                      track(song3, 'Pair Two', [collaborator, lead]),
                      track(song4, 'Guest leads', [
                        guest,
                        collaborator,
                      ], page: 'ggggggggggg'),
                      track(song5, 'Lead solo', [lead], page: 'sssssssssss'),
                    ],
                  });
                expect(artistId, otherId);
                return json({
                  'recordings': [
                    track(resultId, 'Collaborator solo', [
                      collaborator,
                    ], page: 'bbbbbbbbbbb'),
                    track(song6, 'Drift', [
                      guest,
                      collaborator,
                    ], page: 'ddddddddddd'),
                  ],
                });
              }
              if (uri.path.startsWith('/1/lb-radio/artist/')) return json({});
              throw StateError('Unexpected request: ${uri.path}');
            }),
      );
      final rows = await source.related(
        seed,
        durationMs: 180000,
        cancelled: () => false,
      );
      expect(browsed, [seedId, otherId]);
      expect(rows.map((r) => r.title), [
        'Lead solo',
        'Collaborator solo',
        'Pair One',
      ]);
      expect(rows[1].evidence, RelatedEvidence.verifiedCollaborator);
      expect(rows[1].artistCredits, ['Collaborator']);
      expect(rows[1].primaryArtistId, otherId);
      expect(rows.last.pages, isEmpty);
      expect(rows.last.artistCredits, [artist, 'Collaborator', 'Guest']);
    },
  );

  test(
    'strict radio diversity caps repeated primary artists and rejects guest-only affinity',
    () {
      final candidates = [
        for (var i = 0; i < 5; i++)
          RecommendationCandidate(
            MusicItem(
              kind: MusicKind.track,
              name: 'Track $i',
              artists: [artist, 'Guest $i'],
            ),
            RecommendationReason.relatedArtist,
            1,
          ),
      ];
      expect(
        rankRecommendations(
          candidates,
          sameRecording: (_, _) => false,
          eligible: (_) => true,
          strictPrimaryDiversity: true,
        ),
        hasLength(2),
      );
      expect(
        localArtistRecommendation(
          seed,
          MusicItem(
            kind: MusicKind.track,
            name: 'Guest track',
            artists: ['Other', artist],
          ),
        ),
        isNull,
      );
    },
  );

  test('ranker excludes exact recordings and keeps artist affinity honest', () {
    final a = item('A', 'bbbbbbbbbbb');
    final b = item('B', 'ccccccccccc');
    final c = item('C', 'ddddddddddd', credit: 'Other Artist');
    final d = item('Different title', 'bbbbbbbbbbb');
    expect(localArtistRecommendation(seed, c), isNull);
    expect(
      localArtistRecommendation(seed, a)?.reason,
      RecommendationReason.sharedArtist,
    );
    final ranked = rankRecommendations(
      [
        localArtistRecommendation(seed, a)!,
        localArtistRecommendation(seed, b)!,
        RecommendationCandidate(
          c,
          RecommendationReason.listeningAssociation,
          .9,
        ),
        RecommendationCandidate(d, RecommendationReason.sharedArtist, .2),
        RecommendationCandidate(
          seed,
          RecommendationReason.listeningAssociation,
          1,
        ),
      ],
      sameRecording: (a, b) => a.links['Y'] == b.links['Y'],
      eligible: (_) => true,
      excluded: [seed],
    );
    expect(ranked.map((r) => r.item.name), ['C', 'A', 'B']);
  });
}
