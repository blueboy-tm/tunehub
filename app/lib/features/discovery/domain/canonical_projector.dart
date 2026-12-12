import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/discovery/domain/row_reconciliation.dart';

/// Read-only projection of verified identity and direct artwork through an
/// active provider policy. No I/O, Flutter state, or cache mutation.
class CanonicalProjector {
  final ProviderSelection policy;
  final Map<String, String> _identityKeys;
  final Map<String, Json> _verified;
  final Map<(MusicKind, String, String), (int, List<Json>)> _directArtwork;

  const CanonicalProjector({
    required this.policy,
    required Map<String, String> identityKeys,
    required Map<String, Json> verified,
    required Map<(MusicKind, String, String), (int, List<Json>)> directArtwork,
  }) : _identityKeys = identityKeys,
       _verified = verified,
       _directArtwork = directArtwork;

  List<String> get priority => policy.priority;
  Set<String> get enabled => policy.enabled;

  MusicItem? project(MusicKind kind, Json input) {
    final direct = Map<String, String>.from(input['links'] as Map? ?? {});
    final provenance = input['link_provenance'] as Map? ?? {};
    final isTrack = kind == MusicKind.track;
    bool matchesMember(String key, MapEntry<String, String> link) {
      final links = _verified[key]?['links'] as Map?;
      if (isTrack) return links?[link.key] == link.value;
      return links?.containsValue(link.value) == true;
    }

    final keys = {
      for (final link in direct.entries)
        if (!isTrack || provenance[link.key] != 'shared_id_alias')
          if (_identityKeys['${kind.name}:${link.value}'] case final key?)
            if (matchesMember(key, link)) key,
    };
    final match = keys.length == 1 ? _verified[keys.single] : null;
    final storedLinks = match?['links'] as Map? ?? {};
    final conflicts =
        isTrack &&
        direct.entries.any(
          (link) =>
              provenance[link.key] != 'shared_id_alias' &&
              storedLinks.containsKey(link.key) &&
              storedLinks[link.key] != link.value,
        );
    final verified = conflicts ? null : match;
    final all = {...direct, ...?verified?['links'] as Map?};
    final aliasY = direct['Y'];
    final verifiedY = verified?['links']?['Y'];
    final aliasAlternative =
        verifiedY != null && aliasY != null && verifiedY != aliasY;
    final facts = preserveFields(
      verified?['source_rows'],
      input['source_rows'],
    );
    bool isVerifiedLink(String provider, String url) =>
        verified?['links']?[provider] == url;
    String linkProvenance(String provider, String url) {
      if (isTrack && isVerifiedLink(provider, url)) {
        if (verified?['source_rows']?[url]?['evidence'] ==
            'shared_youtube_resource') {
          return 'shared_youtube_resource';
        }
        if (provenance[provider] == 'shared_id_alias') return 'verified_page';
      }
      if (direct[provider] != url) return 'verified_page';
      return (provenance[provider] as String?) ?? 'direct_reference';
    }

    bool allowed(String p) {
      if (!enabled.contains(p)) return false;
      return provenance[p] != 'shared_id_alias' ||
          enabled.contains('YM') ||
          facts[all[p]] != null;
    }

    final links = {
      for (final p in priority)
        if (all[p] is String && allowed(p)) p: all[p] as String,
    };
    if (links.isEmpty) return null;
    final preferred = links.values
        .map((url) => facts[url])
        .whereType<Map>()
        .firstOrNull;
    final artwork = input['artwork'] as Map? ?? {};
    final row = <String, dynamic>{
      ...input,
      'name': preferred?['name'] ?? input['name'],
      'artists': preferred?['artists'] ?? input['artists'] ?? [],
      'links': links,
      if (preferred?['release_type'] != null &&
          preferred!['release_type'] != 'unknown')
        'release_type': preferred['release_type'],
      if (verified != null) 'canonical_id': verified['canonical_id'],
      'source_rows': {
        for (final e in facts.entries)
          if (e.value is Map && allowed(e.value['platform'] as String))
            e.key: e.value,
      },
      'link_provenance': {
        for (final link in links.entries)
          link.key: linkProvenance(link.key, link.value),
      },
      'artwork': {
        for (final link in links.entries)
          link.key: mergeArtwork([
            ...artworkList(facts[link.value]?['artwork']),
            ...artworkList(artwork[link.key]),
            ...?_directArtwork[(kind, link.key, link.value)]?.$2,
          ]),
      },
    };
    for (final field in [
      'alternatives',
      'raw_release_types',
      'selected_links',
    ]) {
      if (input[field] is Map) {
        row[field] = {
          for (final e in (input[field] as Map).entries)
            if (links.containsKey(e.key)) e.key: e.value,
        };
      }
    }
    for (final field in ['profiles', 'recordings', 'releases']) {
      if (input[field] is List) {
        row[field] = [
          for (final part in (input[field] as List).whereType<Map>())
            if ((part['links'] as Map? ?? {}).keys.any(links.containsKey))
              {
                ...part,
                'links': {
                  for (final e in (part['links'] as Map).entries)
                    if (links.containsKey(e.key)) e.key: e.value,
                },
              },
        ];
      }
    }
    if (verified == null) row.remove('canonical_id');
    if (aliasAlternative && links.containsKey('Y')) {
      final alternatives = Json.from(row['alternatives'] as Map? ?? {});
      alternatives['Y'] = {
        ...(alternatives['Y'] as List? ?? []),
        aliasY,
      }.toList();
      row['alternatives'] = alternatives;
    }
    return MusicItem.fromRow(kind, row);
  }

  List<MusicItem> visible(
    MusicKind kind,
    List<Json> rows, {
    bool preserveSlots = false,
  }) {
    final visible = <MusicItem>[], seen = <String, int>{};
    for (final outer in rows) {
      final profiles = kind == MusicKind.artist
          ? outer['profiles'] as List?
          : null;
      for (final row
          in profiles == null
              ? [outer]
              : [
                  for (final p in profiles.whereType<Map>())
                    {...outer, ...Json.from(p)}
                      ..remove('profiles')
                      ..remove('alternatives'),
                ]) {
        final item = project(kind, row);
        if (item == null) continue;
        final canonical = item.source['canonical_id'] as String?;
        if (canonical == null || preserveSlots) {
          visible.add(item);
          continue;
        }
        final index = seen[canonical];
        if (index == null) {
          seen[canonical] = visible.length;
          visible.add(item);
          continue;
        }
        final old = visible[index];
        final combined = preserveFields(old.toJson(), item.toJson());
        if (old.source['ranking'] is Map &&
            (old.source['ranking']['score'] as num) >
                (item.source['ranking']?['score'] as num? ?? -1)) {
          combined['ranking'] = old.source['ranking'];
        }
        visible[index] = MusicItem.fromRow(kind, combined);
      }
    }
    return visible;
  }
}
