part of 'providers.dart';

// Only the standalone discography browse IDs returned by the artist page.
// They are not album IDs, playlists, or synthesized artist endpoints.
final _standaloneDiscographyId = RegExp(r'^MPAD[\w-]+$');
final _discographyReleaseId = RegExp(r'^(MPRE|OLAK5uy_)[\w-]+$');

class _YmDiscographyGrid {
  final List<Json> rows;
  final bool hasContinuation, truncated;
  final int skippedRows;

  const _YmDiscographyGrid(this.rows, this.hasContinuation, this.truncated,
      this.skippedRows);
}

String _gridText(Object? value) => list(map(value)['runs'])
    .map((run) => str(map(run)['text'])).join().trim();

String _gridBrowseId(Object? value) =>
    str(map(map(value)['browseEndpoint'])['browseId']);

Json? _gridRelease(Object? value) {
  final card = map(map(value)['musicTwoRowItemRenderer']);
  if (card.isEmpty) return null;
  final title = _gridText(card['title']);
  final ids = <String>{
    _gridBrowseId(card['navigationEndpoint']),
    for (final run in list(map(card['title'])['runs']))
      _gridBrowseId(map(run)['navigationEndpoint']),
  }..remove('');
  if (title.isEmpty || ids.length != 1) return null;
  final id = ids.single;
  if (!_discographyReleaseId.hasMatch(id)) return null;

  final artists = <Json>[];
  var type = '';
  var year = '';
  for (final value in list(map(card['subtitle'])['runs'])) {
    final run = map(value);
    final text = str(run['text']).trim();
    final artistId = _gridBrowseId(run['navigationEndpoint']);
    if (text.isEmpty) continue;
    if (RegExp(r'^UC[\w-]{22}$').hasMatch(artistId)) {
      artists.add({'name': text, 'id': artistId});
    } else if (artistId.isEmpty) {
      if (RegExp(r'^\d{4}$').hasMatch(text)) {
        year = text;
      } else if (const [ReleaseType.album, ReleaseType.single,
          ReleaseType.ep, ReleaseType.compilation]
          .contains(ReleaseType.fromProvider(text))) {
        type = text;
      } else if (ReleaseType.fromProvider(text) == ReleaseType.playlist) {
        return null;
      }
    }
  }
  return {
    'browseId': id,
    'title': title,
    'artists': artists,
    if (type.isNotEmpty) 'type': type,
    if (year.isNotEmpty) 'year': year,
    'thumbnails': list(map(map(map(card['thumbnailRenderer'])
        ['musicThumbnailRenderer'])['thumbnail'])['thumbnails']),
  };
}

/// Parse the known first-page discography grid shape. Never recursively walk
/// unrelated recommendation shelves or follow unverified continuation URLs.
_YmDiscographyGrid _parseStandaloneDiscography(Json response, int limit) {
  final column = map(map(response['contents'])['singleColumnBrowseResultsRenderer']);
  final grids = <Json>[];
  for (final value in list(column['tabs'])) {
    final tab = map(map(value)['tabRenderer']);
    final section = map(map(tab['content'])['sectionListRenderer']);
    for (final value in list(section['contents'])) {
      final grid = map(map(value)['gridRenderer']);
      if (grid['items'] is List) grids.add(grid);
    }
  }
  // The observed standalone endpoint is one grid, not a generic browse page.
  if (grids.length != 1) throw StateError('Standalone discography grid unavailable or ambiguous');
  final grid = grids.single;
  final rows = <String, Json>{};
  var skipped = 0;
  var continuation = list(grid['continuations']).isNotEmpty;
  var truncated = false;
  for (final value in list(grid['items'])) {
    if (map(value).containsKey('continuationItemRenderer')) {
      continuation = true;
      continue;
    }
    final row = _gridRelease(value);
    if (row == null) {
      skipped++;
      continue;
    }
    final id = row['browseId'] as String;
    if (rows.containsKey(id)) continue;
    if (rows.length >= limit) {
      truncated = true;
      continue;
    }
    rows[id] = row;
  }
  return _YmDiscographyGrid(rows.values.toList(), continuation, truncated, skipped);
}

/// Share the release cap across already fetched album and single sections.
/// Round robin in native order, deduplicating only exact IDs and retaining
/// metadata even for duplicates encountered after the cap. Track rows keep
/// their historical section priority instead. No new provider operations.
List<Hit> _ymFairRows(List<List<Hit>> sections, int limit) {
  final byId = <String, Hit>{};
  final longest = sections.fold<int>(0, (n, section) => math.max(n, section.length));
  for (var index = 0; index < longest; index++) {
    for (final section in sections) {
      if (index >= section.length) continue;
      final hit = section[index];
      final key = '${hit.kind}:${hit.id}';
      final old = byId[key];
      byId[key] = old == null ? hit : retainHit(old, hit);
    }
  }
  return byId.values.take(limit).toList();
}
