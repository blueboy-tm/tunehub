// Run from the repository root after dart pub get. See INVESTIGATION.md.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:tunehub_core/src/domain/matching.dart' show titleKey;
import 'package:tunehub_core/tunehub_core.dart';
import 'package:ytmusicapi_dart/ytmusicapi_dart.dart';

void emit(Json record) => stdout.writeln(jsonEncode(record));

Json metadata(Hit hit) => {
  'id': hit.id,
  'kind': hit.kind,
  'url': hit.url,
  'title': hit.title,
  'raw_title': hit.rawTitle,
  'title_key': titleKey(hit),
  'artists': hit.artists,
  'artist_ids': hit.artistIds,
  'duration_ms': hit.durationMs,
  'isrc': hit.isrc,
  'year': hit.year,
  'release_date': hit.releaseDate,
  'release_type': hit.releaseType.name,
  'raw_release_type': hit.rawReleaseType,
  'youtube_id': hit.youtubeId,
  'channel_id': hit.channelId,
  'profile_name': hit.profileName,
  'video_type': hit.videoType,
  'tentative': hit.tentative,
};

Json recordingFields(Json page) {
  // Keep structured recording fields and explicit distribution statements.
  // A description, thumbnail or arbitrary external ID is not needed here.
  final description = page['shortDescription'];
  final music = page['music'] as List? ?? [];
  return {
    if (description is String)
      'distribution_lines':
          description
              .split('\n')
              .map((line) => line.trim())
              .where(
                (line) =>
                    line.startsWith('Provided to YouTube by ') ||
                    line.startsWith('Released on: ') ||
                    line.startsWith('℗ '),
              )
              .take(6)
              .toList(),
    if (music.isNotEmpty)
      'structured_music': [
        for (final row in music.whereType<Map>())
          {
            for (final key in ['song', 'artist', 'album']) key: row[key],
          },
      ],
    if (page['trackNumber'] != null) 'track_number': page['trackNumber'],
    if (page['discNumber'] != null) 'disc_number': page['discNumber'],
    if (page['watch_counterpart'] case final Map counterpart)
      'watch_counterpart': counterpart,
    if (page['trackCount'] ?? page['totalTracks'] case final Object count)
      'track_count': count,
  };
}

String failure(Object error) =>
    error is DioException
        ? 'Dio ${error.type.name}, HTTP ${error.response?.statusCode ?? '-'}'
        : error is TimeoutException
        ? 'timeout'
        : error.runtimeType.toString();

class TrackTrace implements DetailProvider, IdentitySearchProvider {
  TrackTrace(this.delegate);
  final DetailProvider delegate;
  @override
  String get platform => delegate.platform;
  @override
  void close() => delegate.close();
  @override
  Future<ProviderResult> search(String query, {int limit = 10}) =>
      delegate.search(query, limit: limit);
  @override
  Future<ProviderResult> searchIdentity(
    MusicKind kind,
    String query, {
    int limit = 10,
  }) async {
    final result = await (delegate as IdentitySearchProvider).searchIdentity(
      kind,
      query,
      limit: limit,
    );
    emit({
      'provider': platform,
      'query': query,
      'candidates': result.hits.map(metadata).toList(),
    });
    return result;
  }

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) async {
    final page = await delegate.fetchDetail(item, url, options);
    emit({
      'direct': platform,
      'requested_url': url,
      ...metadata(page.root),
      'related': page.children.map(metadata).toList(),
      'date': page.metadata['date'] ?? page.metadata['release_date'],
      'label': page.metadata['label'],
      'warnings': page.warnings,
      ...recordingFields(page.metadata),
    });
    return page;
  }
}

Future<void> browse(String id, {bool artist = false}) async {
  final session = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
    ),
  );
  try {
    final client = await YTMusic.create(requestsSession: session);
    if (artist) {
      final page = await client.getArtist(id);
      emit({
        'artist': page['name'],
        'sections': {
          for (final name in ['albums', 'singles', 'songs', 'videos'])
            if (page[name] case final Map section)
              name: {
                'browse_id': section['browseId'],
                'has_params': section['params']?.toString().isNotEmpty == true,
                'preview':
                    (section['results'] as List? ?? [])
                        .whereType<Map>()
                        .map(
                          (row) => [
                            row['browseId'] ?? row['videoId'],
                            row['title'],
                          ],
                        )
                        .toList(),
              },
        },
      });
      return;
    }
    final response = await client.sendRequest('browse', {'browseId': id});
    final renderers = <String, int>{};
    final endpoints = <String, bool>{};
    final headers = <String>{};
    void visit(Object? node) {
      if (node is List) {
        node.forEach(visit);
      } else if (node is Map) {
        for (final MapEntry(:key, :value) in node.entries) {
          if (key is! String) continue;
          if (key.endsWith('Renderer') || key.contains('Continuation')) {
            renderers.update(key, (n) => n + 1, ifAbsent: () => 1);
          }
          if (key == 'browseEndpoint' &&
              value is Map &&
              value['browseId'] is String) {
            endpoints[value['browseId'] as String] = value.containsKey(
              'params',
            );
          }
          if (key.endsWith('HeaderRenderer') && value is Map) {
            final title = value['title'];
            if (title is Map && title['runs'] is List) {
              headers.add(
                (title['runs'] as List)
                    .whereType<Map>()
                    .map((run) => run['text'])
                    .join(),
              );
            }
          }
          visit(value);
        }
      }
    }

    visit(response);
    emit({
      'browse': id,
      'keys': response.keys.toList(),
      'renderers': renderers,
      'headers': headers.toList(),
      'endpoint_has_params': endpoints,
    });
  } catch (error) {
    emit({'browse': id, 'error': failure(error)});
  } finally {
    session.close(force: true);
  }
}

Future<void> main(List<String> args) async {
  if (args.length == 2 && ['browse', 'sections'].contains(args.first)) {
    await browse(args[1], artist: args.first == 'sections');
    return;
  }
  if (args.length < 4 || !['artist', 'album', 'track'].contains(args[0])) {
    stderr.writeln(
      'Usage: probe.dart browse|sections ID | artist|album|track TITLE '
      'ARTIST[,ARTIST] PROVIDER=URL [PROVIDER=URL ...]',
    );
    exitCode = 64;
    return;
  }
  final kind = MusicKind.values.byName(args[0]);
  final links = <String, String>{};
  for (final argument in args.skip(3)) {
    final split = argument.indexOf('=');
    links[argument.substring(0, split)] = argument.substring(split + 1);
  }
  final item = MusicItem(
    kind: kind,
    name: args[1],
    artists: args[2].split(',').where((artist) => artist.isNotEmpty).toList(),
    links: links,
  );
  final adapters = <DetailProvider>[
    YouTubeMusicProvider(),
    YouTubeProvider(),
    SpotifyProvider(),
    SoundCloudProvider(),
  ];
  final enabled = Platform.environment['TUNEHUB_PROVIDERS']?.split(',');
  adapters.removeWhere(
    (adapter) => enabled != null && !enabled.contains(adapter.platform),
  );
  final titles =
      (Platform.environment['TUNEHUB_TARGETS'] ??
              'Ettefagh,اتفاق,SEPAR (Shield),سپر')
          .split(',')
          .map(norm)
          .toSet();
  final engine = UnifiedMusicSearch(
    providers:
        kind != MusicKind.artist
            ? adapters.map(TrackTrace.new).toList()
            : adapters,
    identityCacheStore: MemoryIdentityCacheStore(),
  );
  try {
    final phases =
        Platform.environment['TUNEHUB_KNOWN_ONLY'] == '1'
            ? ['selected']
            : switch (kind) {
              MusicKind.artist => ['cold', 'warm'],
              MusicKind.album => ['selected'],
              MusicKind.track => ['selected', 'missing'],
            };
    var samples = <String, SourceDetail>{};
    for (final phase in phases) {
      final identity = await engine.resolveIdentity(
        item,
        knownSamples: samples,
        mode:
            phase == 'selected'
                ? IdentityResolutionMode.knownOnly
                : IdentityResolutionMode.missingOnly,
      );
      samples =
          kind == MusicKind.track
              ? {for (final page in identity.pages) page.root.url: page.sample}
              : {};
      emit({'phase': phase, ...identity.toJson()});
      if (kind == MusicKind.artist) {
        final catalog = await engine.fetchArtistCatalog(identity);
        emit({
          'phase': phase,
          'catalog': catalog.providers,
          'coverage': {
            for (final source in catalog.sources.entries)
              source.key: source.value.metadata['catalog'],
          },
          'direct_matches': {
            for (final source in catalog.sources.entries)
              source.key:
                  source.value.children
                      .where((hit) => titles.contains(norm(hit.title)))
                      .map(metadata)
                      .toList(),
          },
          'matches':
              [...catalog.albums, ...catalog.tracks]
                  .where((row) => titles.contains(norm(row.name)))
                  .map(
                    (row) => {
                      'kind': row.kind.name,
                      'title': row.name,
                      'artists': row.artists,
                      'links': row.links,
                      'provenance': row.source['link_provenance'],
                    },
                  )
                  .toList(),
        });
      }
    }
  } finally {
    engine.close();
  }
}
