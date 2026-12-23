part of 'providers.dart';

void _radioTrace(String stage, String detail) {
  if (const bool.fromEnvironment('TUNEHUB_RECOMMENDATION_TRACE')) {
    print('[TuneHubRecommendation] native_radio.$stage $detail');
  }
}

final _radioArtistId = RegExp(r'^UC[A-Za-z0-9_-]{22}$');
String _radioName(Object? value) =>
    value is String
        ? value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')
        : '';

String? _radioId(Object? value, RegExp pattern) =>
    value is String && pattern.hasMatch(value) ? value : null;

String? _radioSeedId(MusicItem seed) {
  final allowed = seed.source['recommendation_allowed_providers'];
  if (allowed is! List ||
      !allowed.contains('YM') ||
      seed.kind != MusicKind.track ||
      seed.artists.isEmpty ||
      _radioName(seed.artists.first).isEmpty ||
      seed.source['candidate'] == true ||
      (seed.matchStatus?.startsWith('possible') ?? false))
    return null;
  for (final provider in ['YM', 'Y']) {
    if (!allowed.contains(provider)) continue;
    final url = seed.links[provider];
    if (url == null) continue;
    final host = provider == 'YM' ? 'music.youtube.com' : 'www.youtube.com';
    final prefix = 'https://$host/watch?v=';
    final id = url.startsWith(prefix) ? url.substring(prefix.length) : null;
    if (id != null &&
        _videoIdPattern.hasMatch(id) &&
        url == 'https://$host/watch?v=$id')
      return id;
  }
  return null;
}

Future<List<RelatedRecording>> _ymRadio(
  YouTubeMusicProvider provider,
  MusicItem seed,
  bool Function() cancelled,
) async {
  final id = _radioSeedId(seed);
  if (id == null ||
      cancelled() ||
      provider._radioBusy ||
      (provider._radioBlockedUntil?.isAfter(DateTime.now()) ?? false))
    return [];
  provider._radioBusy = true;
  ym.YTMusic? client;
  const deadline = Duration(seconds: 3);
  try {
    // Close a client even if its bootstrap completes after the deadline.
    var abandoned = false;
    client = await provider
        ._clientFactory()
        .then((created) {
          if (abandoned) created.close();
          return created;
        })
        .timeout(
          deadline,
          onTimeout: () {
            abandoned = true;
            throw TimeoutException('Radio client');
          },
        );
    if (cancelled()) return [];
    final watch = await client
        .getWatchPlaylist(videoId: id, limit: 15, radio: true)
        .timeout(deadline);
    if (cancelled()) return [];
    final tracks = list(watch['tracks']).take(50).map(map).toList();
    _radioTrace('watch', 'rows=${tracks.length}');
    if (tracks.isEmpty) return [];
    final anchor = tracks.first;
    final name = _radioName(seed.artists.first);
    Map primary(Json row) => map(list(row['artists']).firstOrNull);
    if (anchor['videoId'] != id ||
        anchor['isAvailable'] == false ||
        anchor['tentative'] == true ||
        _radioName(primary(anchor)['name']) != name ||
        _radioName(anchor['title']) != _radioName(seed.name)) {
      _radioTrace('seed', 'matched=false');
      return [];
    }

    // The watch seed can lack a primary browse ID. Only consistent exact
    // structured credits in this same radio response can supply it. The
    // already verified seed primary may be a co-artist on another track;
    // its ID still establishes identity, not affinity for its other guests.
    final ids = <String>{};
    for (final track in tracks) {
      if (_radioId(track['videoId'], _videoIdPattern) == null) continue;
      for (final artist in list(track['artists']).map(map)) {
        if (_radioName(artist['name']) != name) continue;
        final artistId = _radioId(artist['id'], _radioArtistId);
        if (artistId != null) ids.add(artistId);
      }
    }
    _radioTrace('anchor', 'ids=${ids.length}');
    if (ids.length != 1) return [];
    final primaryId = ids.single;
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (cancelled()) return [];
    final artist = await client.getArtist(primaryId).timeout(deadline);
    if (cancelled() || _radioName(artist['name']) != name) {
      _radioTrace('artist', 'matched=false');
      return [];
    }
    final related = <String, String>{primaryId: name};
    List<Json> artistImages(String id, String title, Map raw) =>
        observedArtwork(
          Hit(
            kind: 'artists',
            platform: 'YM',
            id: id,
            title: title,
            url: 'https://music.youtube.com/channel/$id',
            artwork: googleArtworkVariants(
              _artwork([raw['thumbnail'], raw['thumbnails']]),
            ),
          ),
        );
    final relatedArtwork = <String, List<Json>>{
      primaryId: artistImages(primaryId, name, artist),
    };
    final conflicting = <String>{};
    for (final row in list(
      map(artist['related'])['results'],
    ).take(30).map(map)) {
      final artistId = _radioId(row['browseId'], _radioArtistId);
      final title = _radioName(row['title']);
      if (artistId == null || title.isEmpty) continue;
      if (related.containsKey(artistId) && related[artistId] != title) {
        conflicting.add(artistId);
      }
      related[artistId] = title;
      relatedArtwork[artistId] = artistImages(artistId, title, row);
    }
    if (conflicting.contains(primaryId)) return [];
    for (final artistId in conflicting) {
      related.remove(artistId);
      relatedArtwork.remove(artistId);
    }
    final seenIds = <String>{id};
    final seenTitles = <String>{};
    final groups = <String, List<RelatedRecording>>{};
    for (final track in tracks.skip(1)) {
      final videoId = _radioId(track['videoId'], _videoIdPattern);
      final title = track['title'];
      final lead = primary(track);
      final leadId = _radioId(lead['id'], _radioArtistId);
      final leadName = _radioName(lead['name']);
      final credits = list(track['artists']).map(map).toList();
      final duration = millis(track['length'] ?? track['duration_seconds']);
      if (videoId == null ||
          title is! String ||
          title.trim().isEmpty ||
          isExcludedMusicUpload(title) ||
          _radioName(title) == _radioName(seed.name) ||
          leadId == null ||
          related[leadId] != leadName ||
          track['isAvailable'] == false ||
          track['tentative'] == true ||
          !const {
            'MUSIC_VIDEO_TYPE_ATV',
            'MUSIC_VIDEO_TYPE_OMV',
          }.contains(track['videoType']) ||
          duration == null ||
          duration <= 0 ||
          credits.any(
            (credit) =>
                _radioName(credit['name']).isEmpty ||
                _radioId(credit['id'], _radioArtistId) == null,
          ) ||
          !seenIds.add(videoId) ||
          !seenTitles.add('$leadId|${_radioName(title)}'))
        continue;
      (groups[leadId] ??= []).add(
        RelatedRecording(
          '',
          title,
          credits.map((credit) => credit['name'] as String).join(', '),
          0,
          ['https://music.youtube.com/watch?v=$videoId'],
          evidence: RelatedEvidence.nativeRadio,
          metadataSource: 'youtube_music_radio',
          artistCredits: credits.map((credit) => credit['name'] as String),
          durationMs: duration,
          nativeArtistPage: 'https://music.youtube.com/channel/$leadId',
          nativeArtistArtwork: relatedArtwork[leadId] ?? const [],
          artwork: observedArtwork(
            Hit(
              kind: 'tracks',
              platform: 'YM',
              id: videoId,
              title: title,
              url: 'https://music.youtube.com/watch?v=$videoId',
              videoType: track['videoType'] as String,
              artwork: googleArtworkVariants(
                _artwork([track['thumbnail'], track['thumbnails']]),
              ),
            ),
          ),
        ),
      );
    }
    _radioTrace(
      'candidates',
      'groups=${groups.length} rows=${groups.values.fold<int>(0, (n, list) => n + list.length)}',
    );
    // Prioritize distinct cross-primary artists before repeat artists.
    final order = [
      ...groups.keys.where((key) => key != primaryId),
      if (groups.containsKey(primaryId)) primaryId,
    ];
    final results = <RelatedRecording>[];
    for (var round = 0; round < 2; round++) {
      for (final key in order) {
        final rows = groups[key]!;
        if (rows.length <= round) continue;
        final row = rows[round];
        results.add(
          RelatedRecording(
            '',
            row.title,
            row.artist,
            results.length,
            row.pages,
            evidence: row.evidence,
            metadataSource: row.metadataSource,
            artistCredits: row.artistCredits,
            durationMs: row.durationMs,
            nativeArtistPage: row.nativeArtistPage,
            nativeArtistArtwork: row.nativeArtistArtwork,
            artwork: row.artwork,
          ),
        );
        if (results.length == 10) break;
      }
      if (results.length >= 10) break;
    }
    return cancelled() ? [] : results;
  } catch (error) {
    _radioTrace('error', 'type=${error.runtimeType}');
    provider._radioBlockedUntil = DateTime.now().add(
      const Duration(minutes: 2),
    );
    return [];
  } finally {
    client?.close();
    provider._radioBusy = false;
    if (!(provider._radioBlockedUntil?.isAfter(DateTime.now()) ?? false)) {
      provider._radioBlockedUntil = DateTime.now().add(
        const Duration(seconds: 1),
      );
    }
  }
}
