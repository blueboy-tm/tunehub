import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../domain/model.dart';

/// Public metadata only. No credentials, cookies, user history or media URLs.
enum RelatedEvidence {
  nativeRadio,
  recordingAssociation,
  mlhdAssociation,
  appleCatalog,
  artistRadio,
  sharedArtist,
  genreRadio,
  artistCatalog,
  verifiedCollaborator,
}

class RelatedRecording {
  RelatedRecording(
    this.mbid,
    this.title,
    this.artist,
    this.rank,
    Iterable<String> pages, {
    this.evidence = RelatedEvidence.recordingAssociation,
    this.metadataSource = 'musicbrainz',
    Iterable<String> artistCredits = const [],
    this.primaryArtistId,
    this.nativeArtistPage,
    Iterable<Json> nativeArtistArtwork = const [],
    this.durationMs,
    Iterable<Json> artwork = const [],
  }) : nativeArtistArtwork = List.unmodifiable(nativeArtistArtwork),
       artwork = List.unmodifiable(artwork),
       pages = List.unmodifiable(pages),
       artistCredits = List.unmodifiable(artistCredits);
  final String mbid, title, artist;
  final int rank;
  final RelatedEvidence evidence;
  final String metadataSource;
  final List<String> pages, artistCredits;
  final String? primaryArtistId;
  final String? nativeArtistPage;
  final List<Json> nativeArtistArtwork;
  final int? durationMs;
  final List<Json> artwork;
}

abstract interface class RelatedRecordingSource {
  Future<List<RelatedRecording>> related(
    MusicItem seed, {
    required int? durationMs,
    required bool Function() cancelled,
  });
}

/// Availability of a recommendation attempt. A usable partial result is available.
enum RelatedRecordingStatus { available, unavailable }

typedef RelatedRecordingResult =
    ({List<RelatedRecording> rows, RelatedRecordingStatus status});

/// Experimental ListenBrainz public similarity data with MusicBrainz identity
/// lookup and explicit recording URL relations. Unknown mappings abstain.
class KeylessRelatedRecordings implements RelatedRecordingSource {
  KeylessRelatedRecordings({
    http.Client Function()? clientFactory,
    this.timeout = const Duration(seconds: 4),
    this.musicBrainzInterval = const Duration(milliseconds: 1100),
    DateTime Function()? clock,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _clock = clock ?? DateTime.now;
  final http.Client Function() _clientFactory;
  final Duration timeout, musicBrainzInterval;
  final DateTime Function() _clock;
  static const _ua = 'TuneHub/0.1 (https://github.com/blueboy-tm/tunehub)';
  static const algorithm =
      'session_based_days_7500_session_300_contribution_5_threshold_15_limit_50_skip_30_top_n_listeners_1000';
  static const mlhdAlgorithm =
      'session_based_mlhd_session_300_contribution_5_threshold_15_limit_50_skip_30';
  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  static final _isrc = RegExp(r'^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$');
  DateTime? _mbStart, _appleStart;
  final _blockedUntil = <String, DateTime>{};
  final _cache = <String, (DateTime, List<RelatedRecording>)>{};
  bool _busy = false;
  bool _upstreamFailed = false;

  static String _normalized(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  static String? _id(Object? value) =>
      value is String && _uuid.hasMatch(value) ? value : null;
  static String _credit(Map row) {
    if (row['batch-credit'] is String) return row['batch-credit'] as String;
    final credits = row['artist-credit'];
    if (credits is! List) return '';
    return credits
        .whereType<Map>()
        .map((credit) => '${credit['name'] ?? ''}${credit['joinphrase'] ?? ''}')
        .join();
  }

  static void _trace(String stage, String Function() message) {
    if (const bool.fromEnvironment('TUNEHUB_RECOMMENDATION_TRACE')) {
      print('[TuneHubRecommendation] core.$stage ${message()}');
    }
  }

  // Paths can contain recording or artist IDs. Emit only fixed labels.
  static String _endpoint(Uri uri) {
    final path = uri.path;
    if (path.startsWith('/ws/2/recording/')) {
      return path == '/ws/2/recording/'
          ? 'recording_search'
          : 'recording_detail';
    }
    if (path.startsWith('/ws/2/artist/')) return 'artist_detail';
    if (path.startsWith('/1/lb-radio/artist/')) return 'artist_radio';
    return switch (path) {
      '/ws/2/url/' => 'url_lookup',
      '/ws/2/recording' => 'artist_catalog',
      '/1/metadata/recording/' => 'recording_batch',
      '/recording-search/json' => 'labs_search',
      '/similar-recordings/json' => 'similar_recordings',
      '/mlhd-similar-recordings/json' => 'mlhd_similar_recordings',
      '/lookup' => 'apple_catalog',
      '/w/api.php' => 'wikidata_artist',
      '/1/metadata/artist/' => 'artist_metadata',
      _ => 'unknown',
    };
  }

  Future<Object?> _get(
    http.Client client,
    Uri uri,
    bool Function() cancelled,
  ) async {
    final watch = Stopwatch()..start();
    final endpoint = _endpoint(uri);
    _trace('http.start', () => 'host=${uri.host} endpoint=$endpoint');
    try {
      final result = await _getResponse(client, uri, cancelled);
      _trace(
        'http.complete',
        () =>
            'endpoint=$endpoint rows=${result is List
                ? result.length
                : result is Map
                ? result.length
                : 0} '
            'elapsed_ms=${watch.elapsedMilliseconds}',
      );
      return result;
    } catch (error) {
      if (!cancelled()) _upstreamFailed = true;
      _trace(
        'http.error',
        () =>
            'host=${uri.host} endpoint=$endpoint type=${error.runtimeType} '
            'cancelled=${cancelled()} elapsed_ms=${watch.elapsedMilliseconds}',
      );
      rethrow;
    }
  }

  Future<Object?> _getResponse(
    http.Client client,
    Uri uri,
    bool Function() cancelled,
  ) async {
    if (cancelled() || (_blockedUntil[uri.host]?.isAfter(_clock()) ?? false)) {
      _trace(
        'http.gate',
        () =>
            'endpoint=${_endpoint(uri)} cancelled=${cancelled()} '
            'backoff=${_blockedUntil[uri.host]?.isAfter(_clock()) ?? false}',
      );
      throw const _Abstain();
    }
    if (uri.host == 'musicbrainz.org') {
      final last = _mbStart;
      if (last != null) {
        final remaining = musicBrainzInterval - _clock().difference(last);
        if (remaining > Duration.zero) await Future<void>.delayed(remaining);
      }
      if (cancelled()) throw const _Abstain();
      _mbStart = _clock();
    }
    if (uri.host == 'itunes.apple.com') {
      final last = _appleStart;
      if (last != null) {
        final remaining =
            const Duration(seconds: 3) - _clock().difference(last);
        if (remaining > Duration.zero) await Future<void>.delayed(remaining);
      }
      if (cancelled()) throw const _Abstain();
      _appleStart = _clock();
    }
    final request =
        http.Request('GET', uri)
          ..followRedirects = false
          ..headers['User-Agent'] = _ua
          ..headers['Accept'] = 'application/json';
    final http.StreamedResponse response;
    try {
      response = await client.send(request).timeout(timeout);
    } catch (_) {
      if (!cancelled()) {
        _blockedUntil[uri.host] = _clock().add(const Duration(seconds: 30));
      }
      rethrow;
    }
    _trace(
      'http.status',
      () => 'endpoint=${_endpoint(uri)} status=${response.statusCode}',
    );
    if (cancelled()) throw const _Abstain();
    if (response.statusCode != 200) {
      if (const {401, 403, 429, 502, 503, 504}.contains(response.statusCode)) {
        final retry = int.tryParse(response.headers['retry-after'] ?? '');
        _blockedUntil[uri.host] = _clock().add(
          Duration(
            seconds: retry == null ? 120 : retry.clamp(120, 86400).toInt(),
          ),
        );
      }
      _trace(
        'http.backoff',
        () =>
            'host=${uri.host} active=${_blockedUntil[uri.host]?.isAfter(_clock()) ?? false}',
      );
      if (const {401, 403, 429}.contains(response.statusCode)) {
        _deniedHosts[uri.host] = _blockedUntil[uri.host]!;
      }
      throw const _Abstain();
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(timeout)) {
      if (cancelled() || bytes.length + chunk.length > 512 * 1024) {
        throw const _Abstain();
      }
      bytes.addAll(chunk);
    }
    return jsonDecode(utf8.decode(bytes));
  }

  Future<Object?> _optionalGet(
    http.Client client,
    Uri uri,
    bool Function() cancelled,
  ) async {
    try {
      return await _get(client, uri, cancelled);
    } catch (_) {
      return null;
    }
  }

  final _deniedHosts = <String, DateTime>{};

  Future<Map<String, Map>> _batch(
    http.Client client,
    Iterable<String> ids,
    bool Function() cancelled,
  ) async {
    final requested = ids.toSet();
    if (requested.isEmpty || cancelled()) return {};
    try {
      final data = await _get(
        client,
        Uri.https('api.listenbrainz.org', '/1/metadata/recording/', {
          'recording_mbids': requested.join(','),
          'inc': 'artist tag',
        }),
        cancelled,
      );
      if (data is! Map) return {};
      final result = <String, Map>{};
      for (final id in requested) {
        final row = data[id];
        if (row is! Map) continue;
        final recording = row['recording'], artist = row['artist'];
        if (recording is! Map ||
            artist is! Map ||
            recording['name'] is! String ||
            (recording['name'] as String).trim().isEmpty ||
            artist['name'] is! String ||
            (artist['name'] as String).trim().isEmpty ||
            artist['artists'] is! List ||
            (artist['artists'] as List).isEmpty ||
            (recording['mbid'] != null && recording['mbid'] != id) ||
            (recording['recording_mbid'] != null &&
                recording['recording_mbid'] != id))
          continue;
        final credits = artist['artists'] as List;
        if (credits.any(
          (a) =>
              a is! Map ||
              _id(a['artist_mbid']) == null ||
              a['name'] is! String ||
              (a['name'] as String).trim().isEmpty,
        ))
          continue;
        final joined =
            credits.map((a) => '${a['name']}${a['join_phrase'] ?? ''}').join();
        if (_normalized(joined) != _normalized(artist['name'] as String))
          continue;
        final relations = recording['url_rels'];
        final tags = row['tag'];
        result[id] = {
          'id': id,
          'title': recording['name'],
          'length': recording['length'],
          'batch-credit': artist['name'],
          'artist-credit': [
            for (final a in credits)
              {
                'name': a['name'],
                'joinphrase': a['join_phrase'] ?? '',
                'artist': {'id': a['artist_mbid']},
              },
          ],
          'relations': [
            if (relations is List)
              for (final rel in relations.whereType<Map>())
                {
                  'type': rel['type'],
                  'ended': rel['ended'],
                  'url': {'resource': rel['url']},
                },
          ],
          'tags': [
            if (tags is Map)
              for (final key in ['recording', 'artist', 'release_group'])
                if (tags[key] is List)
                  for (final tag in (tags[key] as List).whereType<Map>())
                    if (key != 'artist' ||
                        credits.any(
                          (a) => a['artist_mbid'] == tag['artist_mbid'],
                        ))
                      {'name': tag['tag'], 'count': tag['count']},
          ],
          'batch': true,
        };
      }
      _trace(
        'batch.admission',
        () => 'requested=${requested.length} validated=${result.length}',
      );
      return result;
    } catch (_) {
      return {};
    }
  }

  bool _exactSeed(Map row, MusicItem seed) {
    if (row['title'] is! String ||
        _normalized(row['title'] as String) != _normalized(seed.name))
      return false;
    final credit = _normalized(_credit(row));
    final names = _creditNames(row);
    return [
          _normalized(seed.artists.join(', ')),
          _normalized(seed.artists.join(' & ')),
        ].contains(credit) ||
        (names.isNotEmpty &&
            names.length == seed.artists.length &&
            List.generate(
              names.length,
              (i) => _normalized(names[i]) == _normalized(seed.artists[i]),
            ).every((v) => v));
  }

  Future<(String, Map?)?> _labsSeed(
    http.Client client,
    MusicItem seed,
    int? duration,
    bool Function() cancelled,
  ) async {
    if (cancelled() ||
        seed.source['isrc'] != null ||
        (_deniedHosts['musicbrainz.org']?.isAfter(_clock()) ?? false) ||
        seed.name.trim().isEmpty ||
        seed.artists.isEmpty ||
        seed.name.length + seed.artists.join(', ').length > 200)
      return null;
    try {
      final data = await _get(
        client,
        Uri.https('labs.api.listenbrainz.org', '/recording-search/json', {
          'query': '${seed.artists.join(', ')} ${seed.name}',
        }),
        cancelled,
      );
      if (data is! List) return null;
      final ids = <String>{};
      for (final row in data.whereType<Map>()) {
        final id = _id(row['recording_mbid']);
        final title = row['recording_name'], credit = row['artist_credit_name'];
        if (id != null &&
            title is String &&
            credit is String &&
            _exactSeed({'title': title, 'batch-credit': credit}, seed))
          ids.add(id);
      }
      _trace('labs.matches', () => 'rows=${data.length} exact=${ids.length}');
      if (ids.length != 1) return null;
      final id = ids.single;
      final batch = await _batch(client, ids, cancelled);
      final row = batch[id];
      if (row == null || !_exactSeed(row, seed)) return null;
      final length = row['length'];
      if (duration != null &&
          duration > 0 &&
          length is num &&
          (length - duration).abs() > 2000)
        return null;
      final durationMatch =
          duration != null &&
          duration > 0 &&
          length is num &&
          (length - duration).abs() <= 2000;
      final pageMatch = _pages(row, null).any(seed.links.values.contains);
      _trace(
        'labs.corroboration',
        () => 'duration_match=$durationMatch page_match=$pageMatch',
      );
      if (!durationMatch && !pageMatch) return null;
      return (id, row);
    } catch (_) {
      return null;
    }
  }

  String? _seedId(MusicItem seed) {
    // Only accept our own provenance; never treat a random provider UUID as
    // MusicBrainz metadata.
    return const {
          'listenbrainz',
          'musicbrainz',
        }.contains(seed.source['recommendation_source'])
        ? _id(seed.source['recommendation_mbid'])
        : null;
  }

  Future<(String, Map?)?> _lookup(
    http.Client client,
    MusicItem seed,
    int? duration,
    bool Function() cancelled, {
    void Function(List<Map>)? ambiguous,
  }) async {
    final known = _seedId(seed);
    if (known != null) return (known, null);
    if (seed.name.trim().isEmpty || seed.artists.isEmpty) return null;
    final artist = seed.artists.join(', ');
    if (seed.name.length + artist.length > 200) return null;
    // ISRC alone is insufficient if competing recordings are returned.
    final code =
        seed.source['isrc'] is String
            ? (seed.source['isrc'] as String).toUpperCase()
            : '';
    String quote(String s) =>
        '"${s.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
    final byIsrc = _isrc.hasMatch(code);
    if (!byIsrc && (duration == null || duration <= 0)) {
      // History stores exact public pages but not the full duration. An exact
      // MusicBrainz recording URL relation can anchor without guessing.
      final publicPage =
          seed.links.values.where((url) {
            final uri = Uri.tryParse(url);
            if (uri == null ||
                uri.scheme != 'https' ||
                uri.userInfo.isNotEmpty ||
                uri.port != 443 ||
                uri.hasFragment ||
                url.length > 512)
              return false;
            if (const {
              'www.youtube.com',
              'music.youtube.com',
            }.contains(uri.host)) {
              return uri.path == '/watch' &&
                  uri.queryParametersAll.length == 1 &&
                  RegExp(
                    r'^[A-Za-z0-9_-]{11}$',
                  ).hasMatch(uri.queryParameters['v'] ?? '');
            }
            if (uri.hasQuery) return false;
            if (uri.host == 'open.spotify.com') {
              return RegExp(r'^/track/[A-Za-z0-9]{22}$').hasMatch(uri.path);
            }
            return uri.host == 'soundcloud.com' &&
                RegExp(r'^/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+$').hasMatch(uri.path);
          }).firstOrNull;
      _trace('lookup.url_anchor', () => 'present=${publicPage != null}');
      if (publicPage == null) return null;
      final data = await _get(
        client,
        Uri.https('musicbrainz.org', '/ws/2/url/', {
          'resource': publicPage,
          'inc': 'recording-rels',
          'fmt': 'json',
        }),
        cancelled,
      );
      if (data is! Map ||
          data['resource'] != publicPage ||
          data['relations'] is! List)
        return null;
      final found = <String>{};
      for (final row in (data['relations'] as List).whereType<Map>()) {
        if (row['ended'] == true ||
            row['target-type'] != 'recording' ||
            row['recording'] is! Map)
          continue;
        final recording = row['recording'] as Map;
        final id = _id(recording['id']);
        if (id != null &&
            recording['title'] is String &&
            _normalized(recording['title'] as String) == _normalized(seed.name))
          found.add(id);
      }
      _trace('lookup.url_matches', () => 'exact=${found.length}');
      return found.length == 1 ? (found.single, null) : null;
    }
    final query =
        byIsrc
            ? 'isrc:$code'
            : 'recording:${quote(seed.name)} AND artist:${quote(artist)}';
    final data = await _get(
      client,
      Uri.https('musicbrainz.org', '/ws/2/recording/', {
        'query': query,
        'fmt': 'json',
        'limit': '25',
      }),
      cancelled,
    );
    if (data is! Map || data['recordings'] is! List) return null;
    final rows = data['recordings'] as List;
    // A truncated result cannot establish a unique recording.
    if (data['count'] is num && (data['count'] as num) > rows.length) {
      return null;
    }
    final matches = <String, Map>{};
    for (final row in rows.whereType<Map>()) {
      final id = _id(row['id']);
      if (id == null ||
          row['title'] is! String ||
          _normalized(row['title'] as String) != _normalized(seed.name))
        continue;
      if (!_exactSeed(row, seed)) continue;
      if (byIsrc &&
          (row['isrcs'] is! List || !(row['isrcs'] as List).contains(code)))
        continue;
      final length = row['length'];
      if (duration != null &&
          duration > 0 &&
          (length is! num || (length - duration).abs() > 2000))
        continue;
      matches[id] = row;
    }
    _trace(
      'lookup.search_matches',
      () => 'rows=${rows.length} exact=${matches.length}',
    );
    if (matches.length > 1) ambiguous?.call(matches.values.toList());
    return matches.length == 1
        ? (matches.keys.single, matches.values.single)
        : null;
  }

  Future<Map?> _recording(
    http.Client client,
    String id,
    bool Function() cancelled,
  ) async {
    final data = await _get(
      client,
      Uri.https('musicbrainz.org', '/ws/2/recording/$id', {
        'inc': 'url-rels artist-credits tags',
        'fmt': 'json',
      }),
      cancelled,
    );
    return data is Map && data['id'] == id && data['relations'] is List
        ? data
        : null;
  }

  Set<String> _artistIds(Map data) {
    final credits = data['artist-credit'];
    if (credits is! List) return {};
    return {
      for (final row in credits.whereType<Map>())
        if (row['artist'] is Map)
          if (_id(row['artist']['id']) case final String id) id,
    };
  }

  String? _primaryArtist(Map? anchor, MusicItem seed) {
    if (anchor == null || seed.artists.isEmpty) return null;
    final names = _creditNames(anchor);
    if (names.isEmpty) return null;
    // A single combined provider credit may identify an ordered MB credit
    // only when the complete credit has already matched exactly.
    if (seed.artists.length == 1 &&
        _normalized(seed.artists.single) == _normalized(_credit(anchor))) {
      final first = _structuredCredits(anchor).first;
      final join = _normalized(first['joinphrase']?.toString() ?? '');
      if (names.length > 1 &&
          !RegExp(r'^(feat\.?|ft\.?|featuring)$').hasMatch(join))
        return null;
      return _primaryId(anchor);
    }
    if (names.length != seed.artists.length ||
        !List.generate(
          names.length,
          (i) => _normalized(names[i]) == _normalized(seed.artists[i]),
        ).every((v) => v)) {
      return null;
    }
    return _primaryId(anchor);
  }

  List<Map> _structuredCredits(Map data) {
    final credits = data['artist-credit'];
    if (credits is! List ||
        credits.isEmpty ||
        credits.any(
          (row) =>
              row is! Map ||
              row['name'] is! String ||
              (row['name'] as String).trim().isEmpty ||
              row['artist'] is! Map ||
              _id(row['artist']['id']) == null,
        )) {
      return [];
    }
    return credits.cast<Map>();
  }

  String? _primaryId(Map data) {
    final credits = _structuredCredits(data);
    return credits.isEmpty ? null : _id(credits.first['artist']['id']);
  }

  List<String> _creditNames(Map data) =>
      _structuredCredits(data).map((row) => row['name'] as String).toList();

  Future<List<Map>> _catalog(
    http.Client client,
    String artistId,
    bool Function() cancelled,
  ) async {
    final data = await _optionalGet(
      client,
      Uri.https('musicbrainz.org', '/ws/2/recording', {
        'artist': artistId,
        'inc': 'url-rels artist-credits',
        'fmt': 'json',
        'limit': '40',
      }),
      cancelled,
    );
    final rows = data is Map ? data['recordings'] : null;
    return rows is List ? rows.whereType<Map>().take(40).toList() : [];
  }

  Future<(String, Map?)?> _independentPrimary(
    http.Client client,
    MusicItem seed,
    bool Function() cancelled,
  ) async {
    bool denied() =>
        _deniedHosts.values.any((until) => until.isAfter(_clock()));
    if (cancelled() || denied() || seed.artists.isEmpty) return null;
    final name = seed.artists.first.trim();
    // A combined credit does not establish an ordered primary artist.
    if (name.isEmpty ||
        name.length > 200 ||
        RegExp(
          r'[,;&/]|\b(?:feat\.?|ft\.?|featuring|and|with)\b',
          caseSensitive: false,
        ).hasMatch(name))
      return null;
    final search = await _optionalGet(
      client,
      Uri.https('www.wikidata.org', '/w/api.php', {
        'action': 'wbsearchentities',
        'search': name,
        'language': 'en',
        'type': 'item',
        'limit': '10',
        'format': 'json',
      }),
      cancelled,
    );
    if (search is! Map ||
        search['search'] is! List ||
        search.containsKey('search-continue'))
      return null;
    final entities = <String>{};
    for (final row in (search['search'] as List).whereType<Map>()) {
      if (row['label'] is String &&
          _normalized(row['label']) == _normalized(name)) {
        final id = row['id'];
        if (id is! String || !RegExp(r'^Q[1-9][0-9]*$').hasMatch(id))
          return null;
        entities.add(id);
      }
    }
    if (entities.length != 1) return null;
    final entityId = entities.single;
    final response = await _optionalGet(
      client,
      Uri.https('www.wikidata.org', '/w/api.php', {
        'action': 'wbgetentities',
        'ids': entityId,
        'props': 'labels|claims',
        'format': 'json',
      }),
      cancelled,
    );
    final entity =
        response is Map && response['entities'] is Map
            ? response['entities'][entityId]
            : null;
    if (entity is! Map ||
        entity['id'] != entityId ||
        entity['labels'] is! Map ||
        entity['claims'] is! Map)
      return null;
    final labels = (entity['labels'] as Map).values.whereType<Map>();
    if (!labels.any(
      (label) =>
          label['value'] is String &&
          _normalized(label['value']) == _normalized(name),
    ))
      return null;
    final claims = entity['claims']['P434'];
    if (claims is! List) return null;
    final ids = <String>{};
    for (final claim in claims) {
      if (claim is! Map) return null;
      if (claim['rank'] == 'deprecated') continue;
      final snak = claim['mainsnak'];
      final value =
          snak is Map && snak['datavalue'] is Map
              ? _id(snak['datavalue']['value'])
              : null;
      if (value == null) return null;
      ids.add(value);
    }
    if (ids.length != 1 || denied()) return null;
    final id = ids.single;
    final detail = await _optionalGet(
      client,
      Uri.https('musicbrainz.org', '/ws/2/artist/$id', {
        'inc': 'url-rels',
        'fmt': 'json',
      }),
      cancelled,
    );
    if (denied() || cancelled()) return null;
    if (detail is Map && (detail['id'] != null || detail['name'] != null)) {
      if (detail['id'] != id ||
          detail['name'] is! String ||
          _normalized(detail['name']) != _normalized(name))
        return null;
      return (id, detail);
    }
    final metadata = await _optionalGet(
      client,
      Uri.https('api.listenbrainz.org', '/1/metadata/artist/', {
        'artist_mbids': id,
      }),
      cancelled,
    );
    if (denied() || cancelled() || metadata is! List || metadata.length != 1)
      return null;
    final row = metadata.single;
    if (row is Map &&
        row['artist_mbid'] == id &&
        (row['mbid'] == null || row['mbid'] == id) &&
        row['name'] is String &&
        _normalized(row['name']) == _normalized(name)) {
      return (id, null);
    }
    return null;
  }

  Future<List<Map>> _appleSongs(
    http.Client client,
    String primary,
    String name,
    bool Function() cancelled, {
    Map? verifiedDetail,
  }) async {
    final artist =
        verifiedDetail ??
        await _optionalGet(
          client,
          Uri.https('musicbrainz.org', '/ws/2/artist/$primary', {
            'inc': 'url-rels',
            'fmt': 'json',
          }),
          cancelled,
        );
    if (artist is! Map ||
        artist['id'] != primary ||
        artist['name'] is! String ||
        _normalized(artist['name']) != _normalized(name) ||
        artist['relations'] is! List)
      return [];
    final ids = <String>{};
    for (final relation in (artist['relations'] as List).whereType<Map>()) {
      if (relation['ended'] == true ||
          relation['url'] is! Map ||
          !const {
            'streaming',
            'free streaming',
            'purchase for download',
          }.contains(relation['type']))
        continue;
      final resource = relation['url']['resource'];
      final uri = resource is String ? Uri.tryParse(resource) : null;
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.port != 443 ||
          uri.userInfo.isNotEmpty ||
          !const {'music.apple.com', 'itunes.apple.com'}.contains(uri.host) ||
          uri.hasFragment)
        continue;
      final parts = uri.pathSegments;
      if (parts.length < 3 || parts.length > 4 || parts[1] != 'artist')
        continue;
      final id = parts.last.replaceFirst(RegExp(r'^id'), '');
      if (RegExp(r'^[1-9][0-9]{0,15}$').hasMatch(id)) ids.add(id);
    }
    if (ids.length != 1) return [];
    final id = ids.single;
    final lookup = await _optionalGet(
      client,
      Uri.https('itunes.apple.com', '/lookup', {
        'id': id,
        'entity': 'song',
        'limit': '20',
        'country': 'us',
      }),
      cancelled,
    );
    if (lookup is! Map || lookup['results'] is! List) return [];
    final rows = (lookup['results'] as List).whereType<Map>().toList();
    if (!rows.any(
      (row) =>
          row['wrapperType'] == 'artist' &&
          row['artistId'].toString() == id &&
          row['artistName'] is String &&
          _normalized(row['artistName']) == _normalized(name),
    ))
      return [];
    final tracks = <Object>{};
    return [
      for (final row in rows.take(21))
        if (row['wrapperType'] == 'track' &&
            row['kind'] == 'song' &&
            row['artistId'].toString() == id &&
            row['trackId'] is int &&
            row['trackName'] is String &&
            row['artistName'] is String &&
            row['trackTimeMillis'] is int &&
            row['trackTimeMillis'] > 0 &&
            tracks.add(row['trackId']))
          row,
    ];
  }

  List<String> _pages(Map data, Set<String>? allowed) {
    if (data['relations'] is! List) return [];
    final pages = <String, Set<String>>{};
    for (final relation in (data['relations'] as List).whereType<Map>()) {
      if (!const {'free streaming', 'streaming'}.contains(relation['type']) ||
          relation['ended'] == true ||
          relation['url'] is! Map)
        continue;
      final url = (relation['url'] as Map)['resource'];
      if (url is! String || url.length > 2048) continue;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443)
        continue;
      final provider = switch (uri.host) {
        'www.youtube.com' || 'youtube.com' || 'youtu.be' => 'Y',
        'music.youtube.com' => 'YM',
        'soundcloud.com' || 'www.soundcloud.com' => 'SC',
        'open.spotify.com' => 'Spotify',
        _ => null,
      };
      if (provider == null || (allowed != null && !allowed.contains(provider)))
        continue;
      if (uri.hasFragment) continue;
      String? canonical;
      if (provider == 'Y' || provider == 'YM') {
        final id =
            uri.host == 'youtu.be' && uri.pathSegments.length == 1
                ? uri.pathSegments.single
                : uri.path == '/watch' &&
                    uri.queryParametersAll['v']?.length == 1
                ? uri.queryParameters['v']
                : null;
        if (id != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) {
          canonical =
              Uri.https(
                provider == 'YM' ? 'music.youtube.com' : 'www.youtube.com',
                '/watch',
                {'v': id},
              ).toString();
        }
      } else if (provider == 'Spotify' &&
          RegExp(r'^/track/[A-Za-z0-9]{22}$').hasMatch(uri.path)) {
        canonical = 'https://open.spotify.com${uri.path}';
      } else if (provider == 'SC' &&
          RegExp(r'^/[A-Za-z0-9_-]+/[A-Za-z0-9_-]+$').hasMatch(uri.path)) {
        canonical = 'https://soundcloud.com${uri.path}';
      }
      if (canonical != null) (pages[provider] ??= {}).add(canonical);
    }
    return [
      for (final group in pages.values)
        if (group.length == 1) group.single,
    ];
  }

  int? _duration(Map data) {
    final value = data['length'];
    return value is int && value > 0 ? value : null;
  }

  // Only genuinely missing relations qualify. Disabled or conflicting page
  // relations must not be replaced by a text search.
  bool _missingPages(Map data) =>
      data['relations'] is List &&
      !(data['relations'] as List).whereType<Map>().any(
        (relation) =>
            const {'streaming', 'free streaming'}.contains(relation['type']),
      );

  bool _hasPublicSeed(MusicItem seed, Set<String>? allowed) =>
      seed.links.entries.any((entry) {
        if (allowed != null && !allowed.contains(entry.key)) return false;
        final uri = Uri.tryParse(entry.value);
        if (uri == null) return false;
        final host = switch (entry.key) {
          'Y' => 'www.youtube.com',
          'YM' => 'music.youtube.com',
          'SC' => 'soundcloud.com',
          'Spotify' => 'open.spotify.com',
          _ => null,
        };
        if (uri.host != host ||
            (entry.key == 'Y' || entry.key == 'YM'
                ? uri.queryParametersAll.length != 1
                : uri.hasQuery))
          return false;
        return _pages({
          'relations': [
            {
              'type': 'streaming',
              'url': {'resource': entry.value},
            },
          ],
        }, allowed).contains(entry.value);
      });

  @override
  Future<List<RelatedRecording>> related(
    MusicItem seed, {
    required int? durationMs,
    required bool Function() cancelled,
  }) async {
    return (await relatedWithStatus(
      seed,
      durationMs: durationMs,
      cancelled: cancelled,
    )).rows;
  }

  Future<RelatedRecordingResult> relatedWithStatus(
    MusicItem seed, {
    required int? durationMs,
    required bool Function() cancelled,
  }) async {
    const empty = (
      rows: <RelatedRecording>[],
      status: RelatedRecordingStatus.available,
    );
    const unavailable = (
      rows: <RelatedRecording>[],
      status: RelatedRecordingStatus.unavailable,
    );
    if (_busy || cancelled()) {
      _trace('gate', () => 'busy=$_busy cancelled=${cancelled()}');
      return cancelled() ? empty : unavailable;
    }
    final callerCancelled = cancelled;
    final watch = Stopwatch()..start();
    cancelled =
        () => callerCancelled() || watch.elapsed > const Duration(seconds: 12);
    final providers = seed.source['recommendation_allowed_providers'];
    final allowed =
        providers is List ? providers.whereType<String>().toSet() : null;
    _trace(
      'seed',
      () =>
          'links=${seed.links.length} duration_known=${durationMs != null && durationMs > 0} '
          'known_id=${_seedId(seed) != null} enabled_count=${allowed?.length ?? 0}',
    );
    if (seed.source['candidate'] == true ||
        (seed.matchStatus?.startsWith('possible') ?? false) ||
        (allowed != null && !allowed.any(const {'Y', 'YM', 'SC'}.contains)) ||
        !_hasPublicSeed(seed, allowed)) {
      _trace('gate', () => 'public_policy=false');
      return empty;
    }
    final cacheKey = jsonEncode([
      seed.links,
      seed.name,
      seed.artists,
      durationMs,
      seed.source['isrc'],
      _seedId(seed),
      if (allowed != null) (allowed.toList()..sort()),
    ]);
    final cached = _cache[cacheKey];
    if (cached != null &&
        _clock().difference(cached.$1) <
            (cached.$2.isEmpty
                ? const Duration(minutes: 2)
                : const Duration(hours: 6))) {
      _trace('cache', () => 'hit=true rows=${cached.$2.length}');
      return (rows: cached.$2, status: RelatedRecordingStatus.available);
    }
    _trace('cache', () => 'hit=false');
    _busy = true;
    _upstreamFailed = false;
    http.Client? client;
    try {
      client = _clientFactory();
      (String, Map?)? match;
      var ambiguous = <Map>[];
      try {
        match = await _lookup(
          client,
          seed,
          durationMs,
          cancelled,
          ambiguous: (rows) => ambiguous = rows,
        );
      } catch (_) {
        // Independent public seed search is corroborated by exact batch metadata.
      }
      _trace('seed.lookup', () => 'matched=${match != null}');
      if (ambiguous.isEmpty) {
        match ??= await _labsSeed(client, seed, durationMs, cancelled);
      }
      _trace(
        'seed.resolved',
        () => 'matched=${match != null} cancelled=${cancelled()}',
      );
      if (cancelled()) return callerCancelled() ? empty : unavailable;
      final mbid = match?.$1;
      final seedRecord = match?.$2;
      Object? rows;
      try {
        if (mbid != null)
          rows = await _get(
            client,
            Uri.https('labs.api.listenbrainz.org', '/similar-recordings/json', {
              'recording_mbids': mbid,
              'algorithm': algorithm,
            }),
            cancelled,
          );
      } catch (_) {
        /* independent official radio may still be available */
      }
      if (cancelled()) return callerCancelled() ? empty : unavailable;
      final seen = <String>{if (mbid != null) mbid};
      List<(String, String, String)> associations(
        Object? rows, {
        required num minimum,
      }) {
        final valid = <(String, String, String)>[];
        for (final row in (rows is List ? rows : const []).whereType<Map>()) {
          final id = _id(row['recording_mbid']);
          final title = row['recording_name'],
              artist = row['artist_credit_name'];
          final score = row['score'];
          if (id == null ||
              row['reference_mbid'] != mbid ||
              title is! String ||
              title.trim().isEmpty ||
              artist is! String ||
              artist.trim().isEmpty ||
              score is! num ||
              !score.isFinite ||
              score <= 0 ||
              score < minimum ||
              !seen.add(id))
            continue;
          valid.add((id, title, artist));
          if (valid.length >= 12) break;
        }
        return valid;
      }

      final valid = associations(rows, minimum: 15);
      final results = <RelatedRecording>[];
      var budget = 5;
      final metadata = <String, Map>{};
      if (mbid != null && seedRecord?['batch'] == true)
        metadata[mbid] = seedRecord!;
      Future<void> loadBatch(Iterable<String> ids) async {
        metadata.addAll(
          await _batch(
            client!,
            ids.where((id) => !metadata.containsKey(id)),
            cancelled,
          ),
        );
      }

      await loadBatch([if (mbid != null) mbid, ...valid.map((r) => r.$1)]);
      Future<void> resolve(
        String id, {
        String? expectedTitle,
        String? expectedCredit,
        String? expectedArtistId,
        required RelatedEvidence evidence,
      }) async {
        if (results.length >= 10 || cancelled()) return;
        var data = metadata[id];
        if (data == null) {
          if (budget <= 0) return;
          budget--;
          try {
            data = await _recording(client!, id, cancelled);
          } catch (_) {
            return;
          }
        }
        if (data == null) {
          _trace('candidate.metadata', () => 'present=false');
          return;
        }
        final title = data['title'];
        final artist = _credit(data);
        if (title is! String ||
            title.trim().isEmpty ||
            artist.trim().isEmpty ||
            _structuredCredits(data).isEmpty ||
            (expectedTitle != null &&
                _normalized(title) != _normalized(expectedTitle)) ||
            (expectedCredit != null &&
                _normalized(artist) != _normalized(expectedCredit)) ||
            (expectedArtistId != null &&
                _primaryId(data) != expectedArtistId)) {
          return;
        }
        // Do not recommend another version of the seed on weak radio evidence.
        if (evidence != RelatedEvidence.recordingAssociation &&
            evidence != RelatedEvidence.mlhdAssociation &&
            _normalized(title) == _normalized(seed.name) &&
            (_normalized(artist) == _normalized(seed.artists.join(', ')) ||
                _primaryArtist(data, seed) != null))
          return;
        final pages = _pages(data, allowed);
        _trace('candidate.pages', () => 'eligible=${pages.length}');
        if (pages.isNotEmpty ||
            (_duration(data) != null && _missingPages(data))) {
          results.add(
            RelatedRecording(
              id,
              title,
              artist,
              results.length,
              pages,
              evidence: evidence,
              artistCredits: _creditNames(data),
              primaryArtistId: _primaryId(data),
              durationMs: _duration(data),
              metadataSource:
                  data['batch'] == true ? 'listenbrainz_batch' : 'musicbrainz',
            ),
          );
        }
      }

      for (final (id, title, artist) in valid) {
        try {
          await resolve(
            id,
            expectedTitle: title,
            expectedCredit: artist,
            evidence: RelatedEvidence.recordingAssociation,
          );
        } catch (_) {
          break;
        }
      }
      int diverseCount() {
        final counts = <String, int>{};
        final titles = <String>{};
        for (final row in results) {
          if (row.pages.isEmpty) continue;
          final lead =
              row.primaryArtistId ??
              _normalized(row.artistCredits.firstOrNull ?? row.artist);
          if (titles.add('${_normalized(row.title)}|$lead')) {
            counts[lead] = (counts[lead] ?? 0) + 1;
          }
        }
        return counts.values.fold(
          0,
          (sum, count) => sum + (count > 2 ? 2 : count),
        );
      }

      if (mbid != null && diverseCount() < 5 && !cancelled()) {
        final mlhd = await _optionalGet(
          client,
          Uri.https(
            'labs.api.listenbrainz.org',
            '/mlhd-similar-recordings/json',
            {'recording_mbids': mbid, 'algorithm': mlhdAlgorithm},
          ),
          cancelled,
        );
        final candidates = associations(mlhd, minimum: 0);
        await loadBatch(candidates.map((r) => r.$1));
        for (final (id, title, artist) in candidates) {
          await resolve(
            id,
            expectedTitle: title,
            expectedCredit: artist,
            evidence: RelatedEvidence.mlhdAssociation,
          );
        }
      }
      if (diverseCount() < 5 && !cancelled()) {
        var anchor = metadata[mbid];
        if (anchor == null || !_exactSeed(anchor, seed)) anchor = seedRecord;
        if (mbid != null &&
            budget > 0 &&
            (anchor == null || _structuredCredits(anchor).isEmpty)) {
          budget--;
          try {
            anchor = await _recording(client, mbid, cancelled) ?? anchor;
          } catch (_) {
            // No primary artist can be inferred from a name alone.
          }
        }
        var primary =
            anchor != null && _exactSeed(anchor, seed)
                ? _primaryArtist(anchor, seed)
                : null;
        // Ambiguous editions can still identify an artist if every exact
        // recording match agrees and an exact public page corroborates a row.
        if (primary == null && ambiguous.isNotEmpty && ambiguous.length <= 5) {
          final ids = ambiguous.map((row) => _primaryArtist(row, seed)).toSet();
          if (ids.length == 1 && ids.single != null) {
            await loadBatch(ambiguous.map((row) => _id(row['id'])!));
            for (final row in ambiguous) {
              var data = metadata[row['id']];
              if (data == null && budget > 0 && !cancelled()) {
                budget--;
                try {
                  data = await _recording(
                    client,
                    row['id'] as String,
                    cancelled,
                  );
                } catch (_) {
                  // An unavailable recording cannot corroborate the artist.
                }
              }
              if (data != null &&
                  _exactSeed(data, seed) &&
                  _primaryArtist(data, seed) == ids.single &&
                  _pages(data, allowed).any(seed.links.values.contains)) {
                primary = ids.single;
                anchor = data;
                break;
              }
            }
          }
        }
        Map? artistDetail;
        var primaryName =
            anchor == null ? null : _creditNames(anchor).firstOrNull;
        if (primary == null && mbid == null && ambiguous.isEmpty) {
          final independent = await _independentPrimary(
            client,
            seed,
            cancelled,
          );
          primary = independent?.$1;
          artistDetail = independent?.$2;
          primaryName = seed.artists.firstOrNull;
        }
        if (primary != null && primaryName != null && !cancelled()) {
          final catalog = await _catalog(client, primary, cancelled);
          final appleIds = <String>{};
          if (diverseCount() < 5 && budget > 0 && !cancelled()) {
            final songs = await _appleSongs(
              client,
              primary,
              primaryName,
              cancelled,
              verifiedDetail: artistDetail,
            );
            // Limit additional exact recording searches and share the detail budget.
            var searches = 0;
            for (final song in songs) {
              if (searches >= 2 || budget <= 0 || cancelled()) break;
              final title = song['trackName'] as String;
              final credit = song['artistName'] as String;
              final length = song['trackTimeMillis'] as int;
              if (_normalized(title) == _normalized(seed.name) ||
                  catalog.any(
                    (row) =>
                        row['title'] is String &&
                        _normalized(row['title']) == _normalized(title) &&
                        _normalized(_credit(row)) == _normalized(credit),
                  ))
                continue;
              searches++;
              final candidate = MusicItem(
                kind: MusicKind.track,
                name: title,
                artists: [credit],
              );
              try {
                final match = await _lookup(
                  client,
                  candidate,
                  length,
                  cancelled,
                );
                if (match == null ||
                    match.$2 == null ||
                    !_artistIds(match.$2!).contains(primary) ||
                    seen.contains(match.$1))
                  continue;
                budget--;
                final data = await _recording(client, match.$1, cancelled);
                if (data == null ||
                    !_exactSeed(data, candidate) ||
                    !_artistIds(data).contains(primary) ||
                    data['length'] is! num ||
                    (data['length'] - length).abs() > 2000)
                  continue;
                catalog.add(data);
                appleIds.add(match.$1);
              } catch (_) {
                // A verified Apple artist catalogue can independently provide
                // single, exact primary credits during a metadata outage.
                if (!cancelled() &&
                    (_blockedUntil['musicbrainz.org']?.isAfter(_clock()) ??
                        false) &&
                    !(_deniedHosts['musicbrainz.org']?.isAfter(_clock()) ??
                        false) &&
                    _normalized(credit) == _normalized(primaryName) &&
                    title.trim().isNotEmpty &&
                    songs
                            .where(
                              (other) =>
                                  _normalized(other['trackName']) ==
                                      _normalized(title) &&
                                  _normalized(other['artistName']) ==
                                      _normalized(credit),
                            )
                            .length ==
                        1) {
                  results.add(
                    RelatedRecording(
                      '',
                      title,
                      credit,
                      results.length,
                      const [],
                      evidence: RelatedEvidence.appleCatalog,
                      metadataSource: 'apple_catalog',
                      artistCredits: [credit],
                      durationMs: length,
                      primaryArtistId: primary,
                    ),
                  );
                }
              }
            }
          }
          final collaborators = <String, Set<String>>{};
          final catalogIds = <String>{};
          void admitCatalog(Map track, String lead, RelatedEvidence evidence) {
            final id = _id(track['id']);
            final title = track['title'];
            if (id == null ||
                seen.contains(id) ||
                title is! String ||
                title.trim().isEmpty ||
                _primaryId(track) != lead ||
                _normalized(title) == _normalized(seed.name))
              return;
            final pages = _pages(track, allowed);
            if (pages.isEmpty &&
                (_duration(track) == null || !_missingPages(track)))
              return;
            seen.add(id);
            results.add(
              RelatedRecording(
                id,
                title,
                _credit(track),
                results.length,
                pages,
                evidence: evidence,
                artistCredits: _creditNames(track),
                primaryArtistId: lead,
                durationMs: _duration(track),
              ),
            );
          }

          for (final track in catalog) {
            final id = _id(track['id']);
            final title = track['title'];
            if (id == null ||
                title is! String ||
                title.trim().isEmpty ||
                !catalogIds.add(id) ||
                _structuredCredits(track).isEmpty ||
                !_artistIds(track).contains(primary))
              continue;
            // Count distinct titles, so reissues and alternate recording IDs
            // of one collaboration cannot establish a recurring relationship.
            for (final collaborator in _artistIds(
              track,
            ).where((a) => a != primary)) {
              (collaborators[collaborator] ??= {}).add(_normalized(title));
            }
            admitCatalog(
              track,
              primary,
              appleIds.contains(id)
                  ? RelatedEvidence.appleCatalog
                  : RelatedEvidence.artistCatalog,
            );
          }
          final verified =
              collaborators.entries
                  .where((entry) => entry.value.length >= 2)
                  .toList()
                ..sort((a, b) {
                  final count = b.value.length.compareTo(a.value.length);
                  return count == 0 ? a.key.compareTo(b.key) : count;
                });
          // A recurring co-credit is evidence of collaboration. Only tracks
          // led by the collaborator are eligible, avoiding guest drift.
          for (final collaborator in verified.take(2)) {
            if (cancelled()) break;
            for (final track in await _catalog(
              client,
              collaborator.key,
              cancelled,
            )) {
              admitCatalog(
                track,
                collaborator.key,
                RelatedEvidence.verifiedCollaborator,
              );
            }
          }

          // Artist radio is useful for additional recordings of the verified
          // primary artist or recurring collaborators only. A single listen
          // count is not evidence of artist similarity.
          if (diverseCount() < 5 && !cancelled()) {
            final radio = await _optionalGet(
              client,
              Uri.https('api.listenbrainz.org', '/1/lb-radio/artist/$primary', {
                'mode': 'easy',
                'max_similar_artists': '4',
                'max_recordings_per_artist': '3',
                'pop_begin': '0',
                'pop_end': '100',
              }),
              cancelled,
            );
            final candidates = <(String, String)>[];
            if (radio is Map) {
              for (final artistId in [
                primary,
                ...verified.take(2).map((e) => e.key),
              ]) {
                final group = radio[artistId];
                if (group is! List) continue;
                for (final row in group.whereType<Map>().take(3)) {
                  final id = _id(row['recording_mbid']);
                  if (id == null ||
                      !seen.add(id) ||
                      row['similar_artist_mbid'] != artistId ||
                      row['total_listen_count'] is! num ||
                      row['total_listen_count'] <= 0)
                    continue;
                  candidates.add((id, artistId));
                }
              }
            }
            await loadBatch(candidates.map((r) => r.$1));
            for (final (id, artistId) in candidates) {
              await resolve(
                id,
                expectedArtistId: artistId,
                evidence:
                    artistId == primary
                        ? RelatedEvidence.sharedArtist
                        : RelatedEvidence.verifiedCollaborator,
              );
            }
          }
        }
      }
      if (callerCancelled()) return empty;
      _trace(
        'admission',
        () => 'validated=${results.length} deadline=${cancelled()}',
      );
      final ordered = <RelatedRecording>[];
      final counts = <String, int>{};
      final titles = <String>{};
      for (final row in [
        ...results.where((r) => r.pages.isNotEmpty),
        ...results.where((r) => r.pages.isEmpty),
      ]) {
        final primary =
            row.primaryArtistId ??
            _normalized(row.artistCredits.firstOrNull ?? row.artist);
        if (row.pages.isEmpty &&
            results.any(
              (other) =>
                  !identical(row, other) &&
                  other.mbid != row.mbid &&
                  _normalized(other.title) == _normalized(row.title) &&
                  _normalized(other.artist) == _normalized(row.artist),
            )) {
          continue;
        }
        final titleKey = '${_normalized(row.title)}|$primary';
        if (!titles.add(titleKey) || (counts[primary] ?? 0) >= 2) continue;
        ordered.add(row);
        counts[primary] = (counts[primary] ?? 0) + 1;
        if (ordered.length == 5) break;
      }
      final result = List<RelatedRecording>.unmodifiable(ordered);
      if (result.isEmpty && (_upstreamFailed || cancelled()))
        return unavailable;
      if (_cache.length >= 64) _cache.remove(_cache.keys.first);
      if (!_upstreamFailed && !cancelled())
        _cache[cacheKey] = (_clock(), result);
      _trace('result', () => 'rows=${result.length}');
      return (rows: result, status: RelatedRecordingStatus.available);
    } catch (error) {
      _trace('error', () => 'type=${error.runtimeType}');
      // TLS failures, 401/403/429, timeouts and changed schema are unavailable,
      // not permission to use a different endpoint or relax validation.
      return callerCancelled() ? empty : unavailable;
    } finally {
      _trace(
        'finish',
        () =>
            'caller_cancelled=${callerCancelled()} deadline=${watch.elapsed > const Duration(seconds: 12)} '
            'elapsed_ms=${watch.elapsedMilliseconds}',
      );
      client?.close();
      _busy = false;
    }
  }
}

class _Abstain implements Exception {
  const _Abstain();
}
