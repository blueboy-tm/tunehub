import 'package:tunehub_core/tunehub_core.dart';

/// Preserve values absent from a partial or sparse update.
Json preserveFields(Object? older, Object? newer) {
  final result = older is Map ? Json.from(older) : <String, dynamic>{};
  if (newer is! Map) return result;
  for (final field in newer.entries) {
    final key = field.key as String;
    final value = field.value;
    if (value == null || value == '' || (value is List && value.isEmpty)) {
      continue;
    }
    if (key == 'artwork') {
      final old = result[key];
      result[key] = value is List
          ? mergeArtwork([...artworkList(old), ...value])
          : {
              ...?old as Map?,
              if (value is Map)
                for (final e in value.entries)
                  e.key: mergeArtwork([
                    ...artworkList(old is Map ? old[e.key] : null),
                    ...artworkList(e.value),
                  ]),
            };
    } else {
      result[key] = value is Map ? preserveFields(result[key], value) : value;
    }
  }
  return result;
}

Set<String> rowUrls(Json row) => {
  ...(row['links'] as Map? ?? {}).values.whereType<String>(),
  for (final urls
      in (row['alternatives'] as Map? ?? {}).values.whereType<List>())
    ...urls.whereType<String>(),
};

/// Maintain existing slots by provider URL, even when the primary URL changes.
List<Json> reconcileRows(
  List<Json> before,
  List<Json> after, {
  bool authoritative = false,
  bool preserveOrder = false,
  bool Function(Json)? retainUnmatched,
}) {
  final byUrl = <String, List<int>>{};
  for (final (index, row) in before.indexed) {
    for (final url in rowUrls(row)) {
      (byUrl[url] ??= []).add(index);
    }
  }
  final freshUrls = after.expand(rowUrls).toSet();
  final claimed = <int>{};
  final placed = <int, Json>{};
  final appended = <Json>[];
  final sequence = <Json>[];
  for (final row in after) {
    final urls = rowUrls(row);
    final matches = {
      for (final url in urls)
        for (final index in byUrl[url] ?? const <int>[])
          if (!claimed.contains(index) &&
              (before[index]['kind'] == null ||
                  row['kind'] == null ||
                  before[index]['kind'] == row['kind']))
            index,
    }.toList()..sort();
    final index = matches.firstOrNull;
    final old = index == null ? null : before[index];
    final fresh = preserveFields(old, row);
    final predecessors = authoritative
        ? [?old]
        : matches.map((index) => before[index]);
    bool related(Object? url) => urls.contains(url) || !freshUrls.contains(url);
    final links = {
      for (final source in predecessors)
        for (final entry in (source['links'] as Map? ?? {}).entries)
          if (related(entry.value)) entry.key: entry.value,
      ...(row['links'] as Map? ?? {}),
    };
    final alternatives = <Object?, Set<String>>{};
    for (final source in [row, ...predecessors]) {
      for (final (provider, url) in (source['links'] as Map? ?? {}).entries.map(
        (e) => (e.key, e.value),
      )) {
        if (url is String && links[provider] != url && related(url)) {
          (alternatives[provider] ??= {}).add(url);
        }
      }
      for (final entry in (source['alternatives'] as Map? ?? {}).entries) {
        (alternatives[entry.key] ??= {}).addAll(
          (entry.value as List).whereType<String>().where(related),
        );
      }
    }
    for (final entry in alternatives.entries) {
      entry.value.remove(links[entry.key]);
    }
    fresh['links'] = links;
    fresh['alternatives'] = {
      for (final entry in alternatives.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value.toList(),
    };
    if ((fresh['alternatives'] as Map).isEmpty) fresh.remove('alternatives');
    fresh['presentation_id'] =
        old?['presentation_id'] ?? urls.firstOrNull ?? row['name'];
    if (index != null) {
      claimed.addAll(authoritative ? [index] : matches);
      placed[index] = fresh;
    } else {
      appended.add(fresh);
    }
    sequence.add(fresh);
  }
  final keepSlots = !authoritative || preserveOrder;
  return [
    if (!keepSlots) ...sequence,
    for (final (index, row) in before.indexed)
      if (keepSlots && placed.containsKey(index))
        placed[index]!
      else if (!claimed.contains(index) &&
          retainUnmatched?.call(row) == true &&
          (!authoritative || !rowUrls(row).any(freshUrls.contains)))
        row,
    if (keepSlots) ...appended,
  ];
}

Json displaySnapshot(Json snapshot) {
  final sources = snapshot['sources'] as Map? ?? {};
  return {
    for (final field in snapshot.entries)
      if (field.key != 'identity' && field.key != 'sources')
        field.key: field.value,
    'sources': {
      for (final source in sources.entries)
        source.key: Json.from(source.value as Map)..remove('items'),
    },
  };
}
