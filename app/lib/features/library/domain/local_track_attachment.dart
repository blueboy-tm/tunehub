import 'package:tunehub_core/tunehub_core.dart';

import 'library_entry.dart';
import 'local_track_reference.dart';

typedef TrackAttachments = Map<String, String>;

/// Local associations are explicit personal choices, not evidence supplied
/// to the service matcher. Never resolve a possible result by title.
List<LibraryReference> attachmentAnchors(MusicItem item) {
  if (item.kind != MusicKind.track ||
      item.source['candidate'] == true ||
      (item.matchStatus?.startsWith('possible') ?? false)) {
    return const [];
  }
  final provenance = item.source['link_provenance'];
  final result = <LibraryReference>[];
  for (final link in item.links.entries) {
    if (link.key == localTrackProvider ||
        (provenance is Map && provenance[link.key] == 'shared_id_alias')) {
      continue;
    }
    try {
      result.add(LibraryReference(MusicKind.track, link.key, link.value));
    } on FormatException {
      // No durable association for unsupported or temporary URLs.
    }
  }
  return result;
}

String? _unambiguousLocal(Iterable<String> keys, TrackAttachments attachments) {
  final references = keys
      .map((key) => attachments[key])
      .whereType<String>()
      .toSet();
  if (references.length != 1) return null;
  final local = references.single;
  return localTrackKey(local) == null ? null : local;
}

MusicItem withAttachedAudio(MusicItem item, TrackAttachments attachments) {
  final anchors = attachmentAnchors(item);
  if (anchors.isEmpty) return item;
  final prior = item.links[localTrackProvider];
  final local = _unambiguousLocal(
    anchors.map((reference) => reference.key),
    attachments,
  );
  if (local == prior) return item;
  final links = Map<String, String>.of(item.links)..remove(localTrackProvider);
  if (local != null) links[localTrackProvider] = local;
  return MusicItem(
    kind: item.kind,
    name: item.name,
    artists: item.artists,
    links: links,
    source: item.source,
    matchStatus: item.matchStatus,
  );
}

/// Keep a collection row playable locally even if online providers are off.
/// Include only the references already attached to this saved identity.
MusicItem? projectAttachedEntry(
  LibraryEntry entry,
  Set<String> enabled,
  Iterable<String> priority,
  TrackAttachments attachments,
) {
  final visible = entry.project(enabled, priority: priority);
  if (entry.reference.kind != MusicKind.track ||
      entry.reference.provider == localTrackProvider ||
      entry.referenceUnavailable) {
    return visible;
  }
  final local = _unambiguousLocal(entry.referenceKeys, attachments);
  if (local == null) return visible;
  return MusicItem(
    kind: MusicKind.track,
    name: entry.name,
    artists: entry.artists,
    links: {
      // Keep the original anchor for persistence, even while offline.
      entry.reference.provider: entry.reference.url,
      for (final member
          in entry.identity?.members ?? const <LibraryIdentityMember>[])
        if (attachments.containsKey(member.reference.key))
          member.reference.provider: member.reference.url,
      ...?visible?.links,
      localTrackProvider: local,
    },
    source: {'local_attachment_anchor': entry.reference.key},
  );
}

/// Details and online discovery must not index the app-private identifier.
MusicItem withoutAttachedAudio(MusicItem item) {
  if (!item.links.containsKey(localTrackProvider) || item.links.length < 2) {
    return item;
  }
  return MusicItem(
    kind: item.kind,
    name: item.name,
    artists: item.artists,
    links: Map<String, String>.of(item.links)..remove(localTrackProvider),
    source: Map<String, dynamic>.of(item.source)
      ..remove('local_attachment_anchor'),
    matchStatus: item.matchStatus,
  );
}

/// A proven enrichment adds sources without replacing the user's original
/// references or discarding artwork which is absent from the new response.
MusicItem mergeAttachedTrackDiscovery(MusicItem attached, MusicItem discovered) {
  final links = {...discovered.links, ...attached.links};
  final previous = attached.source['artwork'];
  final incoming = discovered.source['artwork'];
  final artwork = <String, List<Json>>{};
  final knownProvenance = attached.source['link_provenance'];
  final newProvenance = discovered.source['link_provenance'];
  final provenance = <String, Object?>{};
  for (final provider in links.keys) {
    final images = mergeArtwork([
      if (discovered.links[provider] == links[provider] && incoming is Map)
        ...artworkList(incoming[provider]),
      if (attached.links[provider] == links[provider] && previous is Map)
        ...artworkList(previous[provider]),
    ]);
    if (images.isNotEmpty) artwork[provider] = images;
    final fact = attached.links.containsKey(provider)
        ? (knownProvenance is Map ? knownProvenance[provider] : null)
        : (newProvenance is Map ? newProvenance[provider] : null);
    if (fact != null) provenance[provider] = fact;
  }
  return MusicItem(
    kind: attached.kind,
    name: attached.name,
    artists: attached.artists,
    links: links,
    source: {
      ...attached.source,
      if (artwork.isNotEmpty) 'artwork': artwork,
      if (provenance.isNotEmpty) 'link_provenance': provenance,
    },
    matchStatus: attached.matchStatus,
  );
}
