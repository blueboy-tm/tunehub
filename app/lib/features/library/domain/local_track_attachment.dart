import 'dart:convert';

import 'package:tunehub_core/tunehub_core.dart';

import 'library_entry.dart';
import 'local_track_reference.dart';

typedef TrackAttachments = Map<String, String>;

/// A quality slot belongs to the user's chosen exact track anchor, not a URL
/// supplied by the downloader. The URL is never persisted.
String attachmentQualityPrefix(String anchorKey) =>
    'quality:${base64Url.encode(utf8.encode(anchorKey))}:';

String attachmentQualityKey(String anchorKey, String slot) =>
    '${attachmentQualityPrefix(anchorKey)}${base64Url.encode(utf8.encode(slot))}';

String attachmentManualKey(String anchorKey) =>
    'manual:${base64Url.encode(utf8.encode(anchorKey))}';

class OfflineAttachmentVersion {
  const OfflineAttachmentVersion(this.anchorKey, this.reference, this.slot);
  final String anchorKey, reference;
  final AttachmentQualitySlot? slot;
  String get key => slot == null
      ? attachmentManualKey(anchorKey)
      : attachmentQualityKey(anchorKey, slot!.id);
}

/// Expose each actual slot, not the synthetic primary alias used for playback.
List<OfflineAttachmentVersion> offlineAttachmentVersions(TrackAttachments map) {
  final result = <OfflineAttachmentVersion>[];
  for (final entry in map.entries.where((e) => e.key.startsWith('quality:'))) {
    final parts = entry.key.split(':');
    if (parts.length != 3) continue;
    try {
      final anchor = utf8.decode(base64Url.decode(parts[1]));
      final slot = AttachmentQualitySlot.parse(
        utf8.decode(base64Url.decode(parts[2])),
      );
      if (slot != null) {
        result.add(OfflineAttachmentVersion(anchor, entry.value, slot));
      }
    } on FormatException {
      // Invalid metadata isn't deletable via this projection.
    }
  }
  for (final entry in map.entries.where((e) => e.key.startsWith('track:'))) {
    final manual = map[attachmentManualKey(entry.key)];
    if (manual != null ||
        !result.any(
          (v) => v.anchorKey == entry.key && v.reference == entry.value,
        )) {
      result.add(
        OfflineAttachmentVersion(entry.key, manual ?? entry.value, null),
      );
    }
  }
  return result;
}

/// Metadata describes the selected online row, not the proven origin or
/// measured bitrate of the user-supplied file.
class AttachmentQualitySlot {
  const AttachmentQualitySlot(
    this.provider,
    this.page,
    this.mode,
    this.codec,
    this.bitrate,
    this.height, {
    this.renditionId,
  });
  final String provider, page, mode;
  final String? codec;
  final num? bitrate;
  final int? height;
  final String? renditionId;
  // Legacy HLS identifiers never contain a colon. Direct IDs are namespaced.
  bool get isHls => renditionId != null && !renditionId!.startsWith('direct:');

  String get id => jsonEncode([
    provider,
    page,
    mode,
    codec,
    bitrate?.round(),
    height,
    if (renditionId != null) renditionId,
  ]);

  static AttachmentQualitySlot? parse(String value) {
    try {
      final parts = jsonDecode(value);
      if (parts is! List ||
          (parts.length != 6 && parts.length != 7) ||
          (parts.length == 7 && parts[6] is! String) ||
          parts[0] is! String ||
          parts[1] is! String ||
          !const {'audio', 'video'}.contains(parts[2]) ||
          (parts[3] != null && parts[3] is! String) ||
          (parts[4] != null && parts[4] is! num) ||
          (parts[5] != null && parts[5] is! int)) {
        return null;
      }
      return AttachmentQualitySlot(
        parts[0] as String,
        parts[1] as String,
        parts[2] as String,
        parts[3] as String?,
        parts[4] as num?,
        parts[5] as int?,
        renditionId: parts.length == 7 ? parts[6] as String : null,
      );
    } on FormatException {
      return null;
    }
  }
}

List<AttachmentQualitySlot> qualitySlotsForFile(
  MusicItem item,
  TrackAttachments map,
  String file,
) {
  final prefixes = attachmentAnchors(
    item,
  ).map((a) => attachmentQualityPrefix(a.key)).toList();
  final result = <String, AttachmentQualitySlot>{};
  for (final entry in map.entries) {
    if (entry.value != file) continue;
    for (final prefix in prefixes) {
      if (!entry.key.startsWith(prefix)) continue;
      try {
        final slot = AttachmentQualitySlot.parse(
          utf8.decode(base64Url.decode(entry.key.substring(prefix.length))),
        );
        if (slot != null) result[slot.id] = slot;
      } on FormatException {
        // Ignore malformed slot metadata.
      }
    }
  }
  return result.values.toList(growable: false);
}

List<String> attachmentQualityFiles(
  Iterable<String> keys,
  TrackAttachments map,
) {
  final prefixes = keys.map(attachmentQualityPrefix).toList();
  return {
    for (final e in map.entries)
      if (prefixes.any(e.key.startsWith) && localTrackKey(e.value) != null)
        e.value,
  }.toList(growable: false);
}

List<String> localQualityReferences(
  MusicItem item,
  TrackAttachments attachments,
) {
  final anchors = attachmentAnchors(item).map((a) => a.key).toList();
  final primary = _unambiguousLocal(anchors, attachments);
  if (primary == null) return const [];
  return [
    primary,
    ...attachmentQualityFiles(anchors, attachments).where((f) => f != primary),
  ];
}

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
MusicItem mergeAttachedTrackDiscovery(
  MusicItem attached,
  MusicItem discovered,
) {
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
