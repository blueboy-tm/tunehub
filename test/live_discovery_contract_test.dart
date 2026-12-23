// Opt-in: TUNEHUB_LIVE_PROVIDERS=1 dart test test/live_discovery_contract_test.dart --reporter expanded
// Public metadata only. No credentials supplied, no downloads, no bypass.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/src/infrastructure/providers/youtube_page.dart'
    show parseYoutubeChannelVideos, youtubeChannelPageName;

const _video = 'r6qM8uSNjjU';
const _channel = 'UCqQhiAox0_6YMFl621JWazg';
// Verified public artist-owned YouTube page, distinct from the YM Topic page.
const _webChannel = 'UCMuExOeiiefMDbzRa3rvQkw';
const _pishroSpotify = '0u4qrFczDmAsJesHPgbnru';
const _spotifyTrack = '7IQx3bMB3zDDYllOzEbWQl';
const _spotifyAlbum = '13wZC5pAixcNW3MhnvZPne';
const _soundCloudTrack = 'https://soundcloud.com/reza-pishro-rail/mirrors';
const _soundCloudArtist = 'https://soundcloud.com/reza-pishro-rail';
const _options = DetailOptions(
  albumLimit: 3,
  trackLimit: 6,
  searchLimit: 3,
  expandAlbums: 0,
  resolveMissing: false,
  resolveRelatedArtists: false,
);
const _deadline = Duration(seconds: 32);
bool _ytUpstreamFailed = false;
final _blockedProviders = <String>{};

/// The existing adapters may have their own fallback policy. This explicit
/// diagnostic transport refuses to re-request anything after a public
/// authentication, access or rate-limit refusal; never print credentials.
class ContractClient extends http.BaseClient {
  final _inner = http.Client();
  bool refused = false;
  bool networkFailed = false;
  int? lastStatus;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (refused || networkFailed) {
      throw StateError(
        'upstream stopped after prior refusal or transport failure',
      );
    }
    try {
      final result = await _inner
          .send(request)
          .timeout(const Duration(seconds: 12));
      lastStatus = result.statusCode;
      if (const {401, 403, 429}.contains(result.statusCode)) refused = true;
      return result;
    } catch (_) {
      networkFailed = true;
      rethrow;
    }
  }

  @override
  void close() => _inner.close();
}

String category(Object error) {
  if (error is TimeoutException) return 'NETWORK TIMEOUT';
  if (error is HandshakeException) return 'NETWORK TLS';
  if (error is SocketException || error is http.ClientException)
    return 'NETWORK';
  if (error is FormatException || error is TypeError) return 'SCHEMA/PARSER';
  final raw =
      error.toString().toLowerCase(); // never print raw upstream messages
  final code = RegExp(
    r'\b(401|403|429|500|502|503|504)\b',
  ).firstMatch(raw)?.group(1);
  if (code != null) return 'UPSTREAM HTTP $code';
  if (raw.contains('certificate') || raw.contains('handshake'))
    return 'NETWORK TLS';
  if (raw.contains('timeout') || raw.contains('timed out'))
    return 'NETWORK TIMEOUT';
  if (raw.contains('sign in') ||
      raw.contains('not a bot') ||
      raw.contains('consent') ||
      raw.contains('upstream stopped') ||
      raw.contains('gated'))
    return 'UPSTREAM ACCESS';
  if (raw.contains('missing') ||
      raw.contains('not found') ||
      raw.contains('empty') ||
      raw.contains('parse'))
    return 'SCHEMA/COVERAGE';
  return 'SDK/UPSTREAM ${error.runtimeType}';
}

Future<T> stage<T>(
  String label,
  Future<T> Function() action, {
  ContractClient? transport,
}) async {
  try {
    final result = await action().timeout(_deadline);
    print('[RESPONSE] $label');
    return result;
  } catch (e) {
    if (e is TestFailure) rethrow;
    final status = transport?.lastStatus;
    final classification = category(e);
    final provider = label.startsWith('YouTube') ? 'Y' : label.split(' ').first;
    if (transport?.refused == true ||
        transport?.networkFailed == true ||
        classification.startsWith('NETWORK') ||
        classification.startsWith('UPSTREAM')) {
      _blockedProviders.add(provider);
    }
    if (transport?.refused == true) {
      fail('[UPSTREAM HTTP $status] $label; stopped after refusal');
    }
    if (transport?.networkFailed == true) {
      fail(
        '[NETWORK] $label: ${e.runtimeType}; stopped after transport failure',
      );
    }
    fail('[$classification] $label (adapter ${e.runtimeType})');
  }
}

bool canonical(Hit hit, String provider) {
  final uri = Uri.tryParse(hit.url);
  return hit.platform == provider &&
      hit.id.isNotEmpty &&
      hit.title.trim().isNotEmpty &&
      uri != null &&
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      uri.port == 443 &&
      uri.host ==
          switch (provider) {
            'Y' => 'www.youtube.com',
            'YM' => 'music.youtube.com',
            'SC' => 'soundcloud.com',
            'Spotify' => 'open.spotify.com',
            _ => '',
          };
}

MusicItem itemFrom(Hit hit, MusicKind kind) => MusicItem(
  kind: kind,
  name: hit.title,
  artists: hit.artists,
  links: {hit.platform: hit.url},
);

Future<void> searchContract(
  DetailProvider provider, {
  ContractClient? transport,
}) async {
  final result = await stage(
    '${provider.platform} track search',
    () => (provider as IdentitySearchProvider).searchIdentity(
      MusicKind.track,
      'Reza Pishro',
      limit: 5,
    ),
    transport: transport,
  );
  expect(
    result.hits.any(
      (h) => h.kind == 'tracks' && canonical(h, provider.platform),
    ),
    isTrue,
    reason:
        '[SCHEMA/COVERAGE] ${provider.platform} track search returned no canonical track',
  );
  expect(
    result.warnings,
    isEmpty,
    reason: '[PARTIAL] ${provider.platform} track search warnings',
  );
}

Future<SourceDetail> detailContract(
  DetailProvider provider,
  MusicItem item,
  MusicKind kind, {
  ContractClient? transport,
  String? expectedId,
}) async {
  final result = await stage(
    '${provider.platform} ${kind.name} detail',
    () => provider.fetchDetail(item, item.links[provider.platform]!, _options),
    transport: transport,
  );
  expect(
    canonical(result.root, provider.platform),
    isTrue,
    reason: '[SCHEMA] ${provider.platform} invalid root metadata',
  );
  expect(result.root.kind, kind.plural);
  if (expectedId != null)
    expect(
      result.root.id,
      expectedId,
      reason: '[IDENTITY] provider root differs',
    );
  if (kind != MusicKind.track) {
    expect(
      result.children.any(
        (h) => h.kind == 'tracks' && canonical(h, provider.platform),
      ),
      isTrue,
      reason:
          '[SCHEMA/COVERAGE] ${provider.platform} ${kind.name} catalog returned no usable track',
    );
  } else {
    expect(
      result.root.durationMs,
      greaterThan(0),
      reason:
          '[SCHEMA/COVERAGE] ${provider.platform} track detail duration missing',
    );
  }
  if (result.warnings.isNotEmpty)
    print(
      '[PARTIAL] ${provider.platform} ${kind.name} warning sections=${result.warnings.length}',
    );
  return result;
}

Future<MusicItem> playlistFromSearch(
  DetailProvider provider, {
  ContractClient? transport,
}) async {
  final result = await stage(
    '${provider.platform} playlist/album search',
    () => (provider as IdentitySearchProvider).searchIdentity(
      MusicKind.album,
      'Reza Pishro',
      limit: 4,
    ),
    transport: transport,
  );
  final hits = result.hits.where(
    (h) => h.kind == 'albums' && canonical(h, provider.platform),
  );
  expect(
    hits,
    isNotEmpty,
    reason:
        '[SCHEMA/COVERAGE] album or playlist search returned no canonical page',
  );
  return itemFrom(hits.first, MusicKind.album);
}

void main() {
  final enabled = Platform.environment['TUNEHUB_LIVE_PROVIDERS'] == '1';
  group(
    'LIVE discovery service contracts',
    () {
      test(
        'YouTube Music: real track search, recording, artist catalog and release tracklist',
        () async {
          final p = YouTubeMusicProvider();
          try {
            await searchContract(p);
            await detailContract(
              p,
              MusicItem(
                kind: MusicKind.track,
                name: 'SEPAR (Shield)',
                links: {'YM': 'https://music.youtube.com/watch?v=$_video'},
              ),
              MusicKind.track,
              expectedId: _video,
            );
            final artist = await detailContract(
              p,
              MusicItem(
                kind: MusicKind.artist,
                name: 'Reza Pishro',
                links: {'YM': 'https://music.youtube.com/channel/$_channel'},
              ),
              MusicKind.artist,
              expectedId: _channel,
            );
            final releases = artist.children.where(
              (h) => h.kind == 'albums' && canonical(h, 'YM'),
            );
            expect(
              releases,
              isNotEmpty,
              reason: '[SCHEMA/COVERAGE] YM artist release shelf missing',
            );
            await detailContract(
              p,
              itemFrom(releases.first, MusicKind.album),
              MusicKind.album,
              expectedId: releases.first.id,
            );
          } finally {
            p.close();
          }
        },
        timeout: Timeout(Duration(minutes: 3)),
      );

      test(
        'YouTube SDK: real track search and direct owner/track identity',
        () async {
          final p = YouTubeProvider();
          try {
            await searchContract(p);
            final hit = await stage(
              'YouTube direct video owner/metadata',
              () => p.lookupVideo(_video),
            );
            expect(canonical(hit, 'Y'), isTrue);
            expect(hit.id, _video);
            expect(hit.durationMs, greaterThan(0));
            expect(
              hit.channelId,
              matches(RegExp(r'^UC[A-Za-z0-9_-]{22}$')),
              reason: '[SCHEMA] YouTube owner ID missing',
            );
            await detailContract(
              p,
              MusicItem(
                kind: MusicKind.track,
                name: hit.title,
                links: {'Y': hit.url},
              ),
              MusicKind.track,
              expectedId: _video,
            );
          } catch (e) {
            _ytUpstreamFailed = true;
            rethrow;
          } finally {
            p.close();
          }
        },
        timeout: Timeout(Duration(minutes: 2)),
      );

      test(
        'YouTube public Videos HTML: matching header and parseable direct video cards',
        () async {
          if (_ytUpstreamFailed) {
            markTestSkipped(
              'Earlier YouTube service contract failed; no repeat public request',
            );
            return;
          }
          final c = ContractClient();
          try {
            final uri = Uri.https(
              'www.youtube.com',
              '/channel/$_webChannel/videos',
              {'hl': 'en', 'gl': 'US'},
            );
            final req =
                http.Request('GET', uri)
                  ..followRedirects = false
                  ..headers.addAll(const {
                    'User-Agent':
                        'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
                    'Accept': 'text/html,application/xhtml+xml',
                    'Accept-Language': 'en-US,en;q=0.9',
                  });
            final response = await stage(
              'YouTube public channel HTML',
              () => c.send(req),
              transport: c,
            );
            expect(
              response.statusCode,
              200,
              reason: '[UPSTREAM/REDIRECT] public Videos HTML unavailable',
            );
            final chunks = <int>[];
            await for (final chunk in response.stream.timeout(
              const Duration(seconds: 12),
            )) {
              if (chunks.length + chunk.length > 8 * 1024 * 1024)
                fail('[SCHEMA] public Videos page exceeded limit');
              chunks.addAll(chunk);
            }
            final html = utf8.decode(chunks);
            final pageName = youtubeChannelPageName(html, _webChannel);
            expect(
              pageName,
              isNotNull,
              reason:
                  '[SCHEMA/ACCESS] public HTML lacks verified channel header',
            );
            final diagnostics = <String, dynamic>{};
            final rows = parseYoutubeChannelVideos(
              html,
              _webChannel,
              pageName!,
              limit: 8,
              diagnostics: diagnostics,
            );
            expect(
              rows.any((h) => h.channelId == _webChannel && canonical(h, 'Y')),
              isTrue,
              reason:
                  '[SCHEMA/COVERAGE] public Videos HTML: ${diagnostics['reason']}, cards=${diagnostics['cards'] ?? 0}',
            );
          } catch (e) {
            _ytUpstreamFailed =
                c.refused || c.networkFailed || e is TimeoutException;
            rethrow;
          } finally {
            c.close();
          }
        },
      );

      test('YouTube verified artist Videos catalog via app adapter', () async {
        if (_ytUpstreamFailed) {
          markTestSkipped(
            'Earlier YouTube service contract failed; no repeat public request',
          );
          return;
        }
        final c = ContractClient();
        final p = YouTubeProvider(webClientFactory: () => c);
        try {
          await detailContract(
            p,
            MusicItem(
              kind: MusicKind.artist,
              name: 'Reza Pishro',
              links: {'Y': 'https://www.youtube.com/channel/$_webChannel'},
            ),
            MusicKind.artist,
            expectedId: _webChannel,
            transport: c,
          );
        } catch (e) {
          if (c.refused || c.networkFailed) _ytUpstreamFailed = true;
          rethrow;
        } finally {
          p.close();
          c.close();
        }
      }, timeout: Timeout(Duration(minutes: 2)));

      test('YouTube public playlist catalog via app adapter', () async {
        if (_ytUpstreamFailed) {
          markTestSkipped(
            'Earlier YouTube service contract failed; no repeat public request',
          );
          return;
        }
        final c = ContractClient();
        final p = YouTubeProvider(webClientFactory: () => c);
        try {
          // Verify search independently from the fixed release fixture: the
          // first ranked user playlist can disappear without a parser change.
          await playlistFromSearch(p);
          const playlistId = 'OLAK5uy_nXPJOpaSXwFabwwWW62tI2fNGOA2fbHdo';
          await detailContract(
            p,
            MusicItem(
              kind: MusicKind.album,
              name: 'Rail (Vol. 1)',
              links: {'Y': 'https://www.youtube.com/playlist?list=$playlistId'},
            ),
            MusicKind.album,
            expectedId: playlistId,
            transport: c,
          );
        } finally {
          p.close();
          c.close();
        }
      }, timeout: Timeout(Duration(minutes: 2)));

      test(
        'Spotify anonymous web metadata: search, track, artist, album tracklist',
        () async {
          final c = ContractClient();
          final p = SpotifyProvider(client: c);
          try {
            await searchContract(p, transport: c);
            await detailContract(
              p,
              MusicItem(
                kind: MusicKind.track,
                name: 'Aghaz Injast',
                links: {
                  'Spotify': 'https://open.spotify.com/track/$_spotifyTrack',
                },
              ),
              MusicKind.track,
              transport: c,
              expectedId: _spotifyTrack,
            );
            await detailContract(
              p,
              MusicItem(
                kind: MusicKind.artist,
                name: 'Reza Pishro',
                links: {
                  'Spotify': 'https://open.spotify.com/artist/$_pishroSpotify',
                },
              ),
              MusicKind.artist,
              transport: c,
              expectedId: _pishroSpotify,
            );
            await detailContract(
              p,
              MusicItem(
                kind: MusicKind.album,
                name: 'Parvaz',
                links: {
                  'Spotify': 'https://open.spotify.com/album/$_spotifyAlbum',
                },
              ),
              MusicKind.album,
              transport: c,
              expectedId: _spotifyAlbum,
            );
          } finally {
            p.close();
          }
        },
        timeout: Timeout(Duration(minutes: 3)),
      );

      test(
        'SoundCloud public web metadata: search, track, artist and playlist',
        () async {
          final c = ContractClient();
          final p = SoundCloudProvider(client: c);
          try {
            await searchContract(p, transport: c);
            await detailContract(
              p,
              MusicItem(
                kind: MusicKind.track,
                name: 'Mirrors',
                links: {'SC': _soundCloudTrack},
              ),
              MusicKind.track,
              transport: c,
            );
            await detailContract(
              p,
              MusicItem(
                kind: MusicKind.artist,
                name: 'Reza Pishro',
                links: {'SC': _soundCloudArtist},
              ),
              MusicKind.artist,
              transport: c,
            );
            final playlist = await playlistFromSearch(p, transport: c);
            await detailContract(p, playlist, MusicKind.album, transport: c);
          } finally {
            p.close();
          }
        },
        timeout: Timeout(Duration(minutes: 3)),
      );
      for (final provider in ['YM', 'Y', 'Spotify', 'SC']) {
        test('$provider artist search and album search sections', () async {
          if (_blockedProviders.contains(provider) ||
              (provider == 'Y' && _ytUpstreamFailed)) {
            markTestSkipped(
              'Earlier upstream failure for this provider; no repeat request',
            );
            return;
          }
          final transport =
              (provider == 'Spotify' || provider == 'SC')
                  ? ContractClient()
                  : null;
          final p = switch (provider) {
            'YM' => YouTubeMusicProvider(),
            'Y' => YouTubeProvider(),
            'Spotify' => SpotifyProvider(client: transport),
            _ => SoundCloudProvider(client: transport),
          };
          try {
            for (final kind in [MusicKind.artist, MusicKind.album]) {
              final result = await stage(
                '$provider ${kind.name} search',
                () => (p as IdentitySearchProvider).searchIdentity(
                  kind,
                  'Reza Pishro',
                  limit: 4,
                ),
                transport: transport,
              );
              expect(
                result.hits.any(
                  (hit) => hit.kind == kind.plural && canonical(hit, provider),
                ),
                isTrue,
                reason:
                    '[SCHEMA/COVERAGE] $provider ${kind.name} search has no canonical hit',
              );
              expect(
                result.warnings,
                isEmpty,
                reason: '[PARTIAL] $provider ${kind.name} search warnings',
              );
            }
          } finally {
            p.close();
          }
        }, timeout: Timeout(Duration(minutes: 2)));
      }
    },
    skip:
        enabled
            ? false
            : 'Opt-in public network checks: set TUNEHUB_LIVE_PROVIDERS=1',
  );
}
