import 'dart:convert';

import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/discovery/domain/canonical_projector.dart';
import 'package:tunehub_app/features/discovery/domain/row_reconciliation.dart';

/// Return the direct page that backs a shared track member. Track identity
/// attempts refer to adapter reads or reuse of previously read source samples.
ResolvedPage? directSharedTrackPeer(
  ResolvedIdentity identity,
  ResolvedPage page,
) {
  if (identity.selected.kind != MusicKind.track ||
      identity.cacheHit ||
      page.evidence != 'shared_youtube_resource') {
    return null;
  }

  bool observed(ResolvedPage observedPage) {
    final root = observedPage.root;
    final host = switch (root.platform) {
      'Y' => 'www.youtube.com',
      'YM' => 'music.youtube.com',
      _ => null,
    };
    final uri = Uri.tryParse(root.url);
    if (host == null ||
        root.kind != 'tracks' ||
        root.id != root.youtubeId ||
        !_videoId.hasMatch(root.id) ||
        uri?.scheme != 'https' ||
        uri?.host != host ||
        uri?.userInfo != '' ||
        uri?.path != '/watch' ||
        uri?.queryParametersAll['v']?.singleOrNull != root.id) {
      return false;
    }
    final attempts =
        identity.providers[root.platform]?['attempts'] as List? ?? [];
    return attempts.whereType<Map>().any(
      (attempt) =>
          attempt['url'] == root.url &&
          (observedPage.sampleReused
              ? attempt['status'] == 'reused' &&
                    attempt['reason'] == 'fresh_identity_sample'
              : attempt['status'] == 'fetched' && attempt['id'] == root.id),
    );
  }

  final root = page.root;
  if (!observed(page)) return null;
  return identity.pages
      .where(
        (peer) =>
            peer.evidence != 'shared_youtube_resource' &&
            peer.root.platform != root.platform &&
            peer.root.id == root.id &&
            observed(peer) &&
            provenPagePair(page, peer),
      )
      .singleOrNull;
}

final _videoId = RegExp(r'^[\w-]{11}$');

/// A page-proven identity update. The application coordinator persists it
/// alongside its existing cancellation and invalidation transaction.
class VerifiedIdentityChange {
  final String key;
  final Json row;
  final Set<String> replacedKeys;

  VerifiedIdentityChange(this.key, this.row, Set<String> replacedKeys)
    : replacedKeys = Set.unmodifiable(replacedKeys);
}

/// Owns canonical URL aliases, verified components and exact-page artwork.
/// No Flutter, provider requests, or disk I/O; all callers share one instance.
class CanonicalRepository {
  final _verified = <String, Json>{};
  final _identityKeys = <String, String>{};
  final _directArtwork = <(MusicKind, String, String), (int, List<Json>)>{};
  int _revision = 0;

  int get revision => _revision;
  void invalidateProjection() => _revision++;

  String? verifiedKey(MusicKind kind, String url) =>
      _identityKeys['${kind.name}:$url'];

  Json? verifiedRow(String? key) => _verified[key];

  List<MapEntry<String, Json>> get verifiedEntries =>
      _verified.entries.toList(growable: false);

  void forgetVerified(String? key) {
    _identityKeys.removeWhere((_, value) => value == key);
    _verified.remove(key);
  }

  void releaseUnverifiedKey(String key) {
    _identityKeys.removeWhere(
      (_, value) => value == key && !_verified.containsKey(value),
    );
  }

  List<Json> artworkFor(MusicKind kind, String provider, String url) =>
      _directArtwork[(kind, provider, url)]?.$2 ?? const [];

  void clearArtworkWhere(
    bool Function((MusicKind, String, String), (int, List<Json>)) predicate,
  ) => _directArtwork.removeWhere(predicate);

  CanonicalProjector projector(ProviderSelection policy) => CanonicalProjector(
    policy: policy,
    identityKeys: _identityKeys,
    verified: _verified,
    directArtwork: _directArtwork,
  );

  void indexLinks(String key, String kind, Iterable<String> urls) {
    for (final url in urls) {
      _identityKeys.putIfAbsent('$kind:$url', () => key);
    }
  }

  String keyFor(MusicItem item) {
    final urls = item.links.values
        .map((link) => '${item.kind.name}:$link')
        .toList();
    final key =
        urls.map((url) => _identityKeys[url]).nonNulls.firstOrNull ??
        (urls.isEmpty
            ? '${item.kind.name}:${item.name}:${item.artists.join(',')}'
            : urls.first);
    if (urls.isNotEmpty) _identityKeys.putIfAbsent(urls.first, () => key);
    return key;
  }

  /// Remember artwork only from an existing proven direct page, keyed by the
  /// precise kind, provider and URL. Never use artwork to assert equivalence.
  void rememberArtworkSample(Json sample) {
    final raw = sample['root'];
    final saved = sample['saved_ms'];
    if (sample['proven'] != true || raw is! Map || saved is! int ||
        saved <= 0 ||
        DateTime.now().millisecondsSinceEpoch - saved >
            const Duration(hours: 24).inMilliseconds ||
        raw['artwork'] is! List) {
      return;
    }
    final kind = MusicKind.values.where((k) => k.plural == raw['kind']).firstOrNull;
    if (kind == null || raw['platform'] is! String || raw['url'] is! String) return;
    // Read only the fields needed for artwork, not a cached release's children.
    final root = Hit(
      kind: kind.plural,
      platform: raw['platform'] as String,
      url: raw['url'] as String,
      id: raw['id']?.toString() ?? '',
      title: raw['title']?.toString() ?? '',
      videoType: raw['video_type']?.toString() ?? '',
      artwork: artworkList(raw['artwork']),
    );
    final images = observedArtwork(root).where((image) =>
        image['provider'] == root.platform && image['entity_url'] == root.url);
    _rememberExactArtwork((kind, root.platform, root.url), images, saved);
  }

  /// Keep already-presented art for an exact track page in the same bounded
  /// session cache as direct detail art. This does not register identity.
  void rememberPresentedTrackArtwork(MusicItem item, String provider, String page) {
    if (item.kind != MusicKind.track || item.links[provider] != page ||
        item.source['candidate'] == true ||
        (item.matchStatus?.startsWith('possible') ?? false) ||
        (item.source['link_provenance'] as Map?)?[provider] == 'shared_id_alias') {
      return;
    }
    final candidates = selectArtwork(
      item, [provider], {provider}, 128, ArtworkContext.thumbnail,
    ).where((image) => image['entity_url'] == page);
    final images = candidates.take(8).toList();
    if (images.isEmpty) return;
    _rememberExactArtwork((MusicKind.track, provider, page), images,
        DateTime.now().millisecondsSinceEpoch);
  }

  void _rememberExactArtwork(
    (MusicKind, String, String) key, Iterable<Json> images, int saved,
  ) {
    final prior = _directArtwork[key];
    final merged = mergeArtwork([...?prior?.$2, ...images]);
    if (merged.isEmpty) return;
    final stamp = prior != null && prior.$1 > saved ? prior.$1 : saved;
    if (prior != null && prior.$1 == stamp &&
        jsonEncode(prior.$2) == jsonEncode(merged)) {
      return;
    }
    _directArtwork.remove(key);
    _directArtwork[key] = (stamp, merged);
    if (_directArtwork.length > 256) {
      _directArtwork.remove(_directArtwork.keys.first);
    }
    _revision++;
  }

  void restoreVerified(String key, Json row) {
    final kind = row['kind'];
    if (kind is! String || row['links'] is! Map) return;
    _revision++;
    _verified[key] = row;
    for (final url in rowUrls(row)) {
      _identityKeys['$kind:$url'] = key;
    }
  }

  /// Admit only page-proven relationships or explicit ID-linked search evidence.
  VerifiedIdentityChange? rememberVerified(
    MusicKind kind,
    List<Json> sources,
    String reason, {
    String? anchor,
    required bool Function(String key) hasOpenEntry,
  }) {
    if (sources.length < 2) return null;
    final knownKeys = <String>{
      for (final s in sources)
        if (_identityKeys['${kind.name}:${s['url']}'] case final k?)
          if ((_verified[k]?['links'] as Map?)?.containsValue(s['url']) == true)
            k,
    };
    final key =
        knownKeys.firstOrNull ??
        anchor ??
        '${kind.name}:${sources.first['url']}';
    final links = <String, String>{}, metadata = <String, Json>{};
    for (final prior in knownKeys) {
      for (final link in Map<String, String>.from(
        _verified[prior]!['links'] as Map,
      ).entries) {
        if (links.containsKey(link.key) && links[link.key] != link.value) {
          return null;
        }
        links[link.key] = link.value;
      }
      metadata.addAll({
        for (final e in (_verified[prior]!['source_rows'] as Map).entries)
          e.key as String: Json.from(e.value as Map),
      });
    }
    if (kind == MusicKind.track) {
      final codes = {
        for (final source in [...metadata.values, ...sources])
          if (source['isrc'] case final String code when code.isNotEmpty)
            code.toUpperCase(),
      };
      if (codes.length > 1) return null;
    }
    for (final s in sources) {
      final provider = s['platform'] as String, url = s['url'] as String;
      if (links.containsKey(provider) && links[provider] != url) return null;
      links[provider] = url;
      metadata[url] = preserveFields(metadata[url], s)
        ..remove('linked_recordings');
      if (s['evidence'] != 'shared_youtube_resource') {
        metadata[url]!.remove('shared_with');
      }
    }
    final row = <String, dynamic>{
      'kind': kind.name,
      'name': sources.first['name'],
      'links': links,
      'source_rows': metadata,
      'canonical_id': key,
      'evidence': reason,
      'saved_ms': DateTime.now().millisecondsSinceEpoch,
    };
    if (knownKeys.length == 1 &&
        jsonEncode(_verified[key]?['source_rows']) == jsonEncode(metadata)) {
      return null;
    }
    for (final old in knownKeys.where((old) => old != key)) {
      _verified.remove(old);
    }
    restoreVerified(key, row);
    while (_verified.length > 128) {
      final evicted = _verified.keys.first;
      _verified.remove(evicted);
      _identityKeys.removeWhere(
        (_, v) => v == evicted && !hasOpenEntry(v),
      );
    }
    return VerifiedIdentityChange(key, row, knownKeys);
  }

}
