import 'package:tunehub_core/tunehub_core.dart';

import 'custom_cover.dart';
import 'local_track_reference.dart';

/// An explicit provider page, not a claim of cross-provider identity.
class LibraryReference {
  final MusicKind kind;
  final String provider;
  final String url;

  const LibraryReference._(this.kind, this.provider, this.url);

  factory LibraryReference(MusicKind kind, String provider, String link) {
    if (kind == MusicKind.track && provider == localTrackProvider &&
        localTrackKey(link) != null) {
      return LibraryReference._(kind, provider, link);
    }
    final uri = Uri.tryParse(link);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw const FormatException('Invalid library reference');
    }
    final segments = uri.pathSegments;
    final token = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
    final videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');
    bool matches(RegExp pattern, String value) =>
        pattern.matchAsPrefix(value)?.end == value.length;
    bool onlyQuery(String name, RegExp pattern) =>
        uri.queryParametersAll.length == 1 &&
        uri.queryParametersAll[name]?.length == 1 &&
        matches(pattern, uri.queryParameters[name] ?? '');
    final youtubeHost = provider == 'YM'
        ? 'music.youtube.com'
        : 'www.youtube.com';
    var valid = false;
    if ((provider == 'YM' || provider == 'Y') && uri.host == youtubeHost) {
      valid = switch (kind) {
        MusicKind.track => uri.path == '/watch' && onlyQuery('v', videoId),
        MusicKind.artist => !uri.hasQuery && segments.length == 2 &&
            segments.first == 'channel' &&
            matches(RegExp(r'^UC[A-Za-z0-9_-]{22}$'), segments.last),
        MusicKind.album => provider == 'YM'
            ? !uri.hasQuery && segments.length == 2 &&
                segments.first == 'browse' && segments.last.startsWith('MPRE') &&
                matches(token, segments.last)
            : uri.path == '/playlist' && onlyQuery('list', token),
      };
    } else if (provider == 'Spotify' && uri.host == 'open.spotify.com') {
      valid = !uri.hasQuery && segments.length == 2 &&
          segments.first == kind.name &&
          matches(RegExp(r'^[A-Za-z0-9]{22}$'), segments.last);
    } else if (provider == 'SC' && uri.host == 'soundcloud.com') {
      valid = !uri.hasQuery && segments.every((s) => matches(token, s)) &&
          (switch (kind) {
            MusicKind.artist => segments.length == 1,
            MusicKind.track => segments.length == 2 && segments.last != 'sets',
            MusicKind.album => segments.length == 3 && segments[1] == 'sets',
          });
    }
    if (!valid) throw const FormatException('Unsupported library reference');
    // Reconstruct accepted fields only; no arbitrary queries or stream URLs.
    final queryKey = kind == MusicKind.track ? 'v' : 'list';
    final canonical = Uri.https(
      uri.host,
      '/${segments.join('/')}',
      uri.hasQuery ? {queryKey: uri.queryParameters[queryKey]!} : null,
    );
    return LibraryReference._(kind, provider, canonical.toString());
  }

  String get key => '${kind.name}:$provider:$url';

  Json toJson() => {'kind': kind.name, 'provider': provider, 'url': url};

  factory LibraryReference.fromJson(Json json) => LibraryReference(
    MusicKind.values.byName(json['kind'] as String),
    json['provider'] as String,
    json['url'] as String,
  );
}

/// Minimal evidence copied only from the canonical identity registry. A native
/// ID is provenance, not by itself permission to merge unrelated provider pages.
class LibraryIdentityMember {
  final LibraryReference reference;
  final String nativeId;
  final String evidence;
  final String? isrc;

  LibraryIdentityMember(this.reference, this.nativeId, this.evidence,
      {this.isrc}) {
    bool matches(String pattern, String value) =>
        RegExp(pattern).matchAsPrefix(value)?.end == value.length;
    final code = isrc;
    if (!matches(r'[A-Za-z0-9:_-]{1,160}', nativeId) ||
        !matches(r'[a-z_]{1,64}', evidence) ||
        evidence.contains('possible') || evidence == 'shared_id_alias' ||
        (code != null && !matches(r'[A-Z0-9]{12}', code))) {
      throw const FormatException('Invalid library identity member');
    }
  }

  Json toJson() => {
    'reference': reference.toJson(),
    'native_id': nativeId,
    'evidence': evidence,
    if (isrc != null) 'isrc': isrc,
  };

  factory LibraryIdentityMember.fromJson(Json json) => LibraryIdentityMember(
    LibraryReference.fromJson(Json.from(json['reference'] as Map)),
    json['native_id'] as String, json['evidence'] as String,
    isrc: json['isrc'] as String?,
  );
}

/// A component of exact provider pages proven by the existing identity engine.
/// Never construct this from MusicItem.links or a display canonical_id.
class LibraryIdentity {
  final List<LibraryIdentityMember> members;

  LibraryIdentity(List<LibraryIdentityMember> members)
      : members = List.unmodifiable(members) {
    if (members.length < 2 ||
        members.map((m) => m.reference.kind).toSet().length != 1 ||
        members.map((m) => m.reference.provider).toSet().length != members.length ||
        members.map((m) => m.isrc).nonNulls.toSet().length > 1) {
      throw const FormatException('Conflicting library identity');
    }
  }

  MusicKind get kind => members.first.reference.kind;
  bool contains(LibraryReference reference) =>
      members.any((member) => member.reference.key == reference.key);
  bool overlaps(LibraryIdentity other) =>
      other.members.any((member) => contains(member.reference));

  /// Only bridge independently proven groups with an exact shared member,
  /// consistent native ID, no competing page on a provider, and no ISRC conflict.
  LibraryIdentity? combine(LibraryIdentity other) {
    if (!overlaps(other)) return null;
    final byProvider = {for (final m in members) m.reference.provider: m};
    for (final m in other.members) {
      final prior = byProvider[m.reference.provider];
      if (prior != null && (prior.reference.key != m.reference.key ||
          prior.nativeId != m.nativeId ||
          (prior.isrc != null && m.isrc != null && prior.isrc != m.isrc))) {
        return null;
      }
      byProvider[m.reference.provider] = prior != null && prior.isrc != null && m.isrc == null
          ? prior : m;
    }
    try {
      return LibraryIdentity(byProvider.values.toList());
    } on FormatException {
      return null;
    }
  }

  Json toJson() => {'members': members.map((m) => m.toJson()).toList()};

  factory LibraryIdentity.fromJson(Json json) => LibraryIdentity(
    (json['members'] as List).map((m) =>
        LibraryIdentityMember.fromJson(Json.from(m as Map))).toList(),
  );
}

/// A durable explicit save. A derived group can expose verified alternatives,
/// while the original save remains intact if those relationships are revoked.
class LibraryEntry {
  final int id;
  final LibraryReference reference;
  final String name;
  final List<String> artists;
  final DateTime addedAt;
  final LibraryIdentity? identity;
  final String? nativeId;
  final bool referenceUnavailable;
  final CustomCover? cover;

  LibraryEntry({
    required this.id,
    required this.reference,
    required this.name,
    required List<String> artists,
    required DateTime addedAt,
    this.identity,
    this.nativeId,
    this.referenceUnavailable = false,
    this.cover,
  }) : artists = List.unmodifiable(artists), addedAt = addedAt.toUtc() {
    final proof = identity;
    final native = nativeId;
    if (id <= 0 || name.trim().isEmpty ||
        (cover != null && reference.kind == MusicKind.artist) ||
        (proof != null && !proof.contains(reference)) ||
        (native != null && RegExp(r'^[A-Za-z0-9:_-]{1,160}$').matchAsPrefix(native)?.end != native.length) ||
        (referenceUnavailable && (native == null || proof != null))) {
      throw const FormatException('Invalid library entry');
    }
  }

  LibraryEntry withIdentity(LibraryIdentity? proof) => LibraryEntry(
    id: id, reference: reference, name: name, artists: artists,
    addedAt: addedAt, identity: proof, nativeId: nativeId,
    referenceUnavailable: referenceUnavailable, cover: cover,
  );

  LibraryEntry observeNativeId(String observed) => LibraryEntry(
    id: id, reference: reference, name: name, artists: artists, addedAt: addedAt,
    nativeId: nativeId ?? observed,
    referenceUnavailable: referenceUnavailable || (nativeId != null && nativeId != observed),
    cover: cover,
  );

  LibraryEntry withCover(CustomCover? next) => LibraryEntry(
    id: id, reference: reference, name: name, artists: artists,
    addedAt: addedAt, identity: identity, nativeId: nativeId,
    referenceUnavailable: referenceUnavailable, cover: next,
  );

  Set<String> get referenceKeys => {
    reference.key,
    for (final member in identity?.members ?? const <LibraryIdentityMember>[])
      member.reference.key,
  };

  /// Keep unavailable entries in the snapshot. Project only enabled verified
  /// references in policy order, with no network or persisted policy mutation.
  MusicItem? project(Set<String> enabled, {Iterable<String>? priority}) {
    if (referenceUnavailable) return null;
    if (reference.provider == localTrackProvider) {
      return MusicItem(kind: reference.kind, name: name, artists: artists,
          links: {localTrackProvider: reference.url});
    }
    final refs = {
      reference.provider: reference.url,
      for (final member in identity?.members ?? const <LibraryIdentityMember>[])
        member.reference.provider: member.reference.url,
    };
    final links = {
      for (final provider in {...?priority, ...enabled})
        if (enabled.contains(provider) && refs.containsKey(provider))
          provider: refs[provider]!,
    };
    if (links.isEmpty) return null;
    return MusicItem(kind: reference.kind, name: name, artists: artists,
        links: links);
  }

  // Identity components are stored once at snapshot level, not in save rows.
  Json toJson() => {
    'id': id,
    'reference': reference.toJson(),
    'name': name,
    'artists': artists,
    'added_at': addedAt.toIso8601String(),
    if (nativeId != null) 'native_id': nativeId,
    if (referenceUnavailable) 'reference_unavailable': true,
    if (cover != null) 'cover_png': cover!.encoded,
  };

  factory LibraryEntry.fromJson(Json json) => LibraryEntry(
    id: json['id'] as int,
    reference: LibraryReference.fromJson(Json.from(json['reference'] as Map)),
    name: json['name'] as String,
    artists: List<String>.from(json['artists'] as List),
    addedAt: DateTime.parse(json['added_at'] as String),
    nativeId: json['native_id'] as String?,
    referenceUnavailable: json['reference_unavailable'] as bool? ?? false,
    cover: json['reference'] is Map && (json['reference'] as Map)['kind'] != 'artist'
        ? CustomCover.read(json['cover_png']) : null,
  );
}

/// Schema 2 adds proof components without deleting or rewriting save intents.
class LibrarySnapshot {
  static const schemaVersion = 2;
  final int nextId;
  final List<LibraryEntry> savedEntries;
  final List<LibraryIdentity> identities;

  LibrarySnapshot({this.nextId = 1, List<LibraryEntry> entries = const [],
      List<LibraryIdentity> identities = const []})
      : savedEntries = List.unmodifiable(entries.map((e) => e.withIdentity(null))),
        identities = List.unmodifiable(identities) {
    final members = identities.expand((g) => g.members).map((m) => m.reference.key).toList();
    if (nextId <= 0 ||
        entries.any((entry) => entry.id >= nextId) ||
        entries.map((entry) => entry.id).toSet().length != entries.length ||
        entries.map((entry) => entry.reference.key).toSet().length != entries.length ||
        members.toSet().length != members.length ||
        identities.any((g) => !entries.any((e) => g.contains(e.reference))) ||
        entries.any((e) => identities.any((g) => g.contains(e.reference) &&
          (e.referenceUnavailable || (e.nativeId != null &&
            g.members.firstWhere((m) => m.reference.key == e.reference.key).nativeId != e.nativeId))))) {
      throw const FormatException('Invalid library snapshot');
    }
  }

  LibraryIdentity? identityFor(LibraryReference reference) =>
      identities.where((g) => g.contains(reference)).firstOrNull;

  /// The oldest assigned local ID represents a group. Explicit saves remain
  /// separate on disk so a later contradiction can split without data loss.
  late final List<LibraryEntry> entries = _projectEntries();

  List<LibraryEntry> _projectEntries() {
    final sorted = [...savedEntries]..sort((a, b) => a.id.compareTo(b.id));
    final seen = <LibraryIdentity>{};
    final result = <LibraryEntry>[];
    for (final entry in sorted) {
      final identity = identityFor(entry.reference);
      if (identity == null || seen.add(identity)) {
        result.add(entry.withIdentity(identity));
      }
    }
    return List.unmodifiable(result);
  }

  late final Map<String, LibraryEntry> _entriesByReference = {
    for (final entry in entries) ...{
      entry.reference.key: entry,
      for (final member in entry.identity?.members ?? const <LibraryIdentityMember>[])
        member.reference.key: entry,
    },
  };

  LibraryEntry? entryFor(LibraryReference reference) => _entriesByReference[reference.key];

  /// The oldest explicit covered save wins while identities are grouped.
  /// Keep each original override on its own save so a later split restores
  /// its original artwork. A cover is not proof of an identity.
  late final Map<int, CustomCover> _covers = _projectCovers();

  Map<int, CustomCover> _projectCovers() {
    final result = <int, CustomCover>{};
    final sorted = [...savedEntries]..sort((a, b) => a.id.compareTo(b.id));
    for (final entry in sorted) {
      final cover = entry.cover;
      final visible = entryFor(entry.reference);
      if (cover != null && visible != null) {
        result.putIfAbsent(visible.id, () => cover);
      }
    }
    return Map.unmodifiable(result);
  }

  CustomCover? coverFor(LibraryEntry entry) => _covers[entry.id];

  /// Merge overlapping compatible evidence. If an incoming proof conflicts,
  /// discard the old overlapping group(s), not the explicit personal saves.
  LibrarySnapshot reconcile(LibraryIdentity incoming) {
    final overlapping = identities.where((g) => g.overlaps(incoming)).toList();
    final observed = savedEntries.map((entry) {
      final member = incoming.members.where((m) =>
          m.reference.key == entry.reference.key).firstOrNull;
      return member == null ? entry : entry.observeNativeId(member.nativeId);
    }).toList();
    var combined = incoming;
    for (final old in overlapping) {
      final next = combined.combine(old);
      if (next == null) {
        combined = incoming;
        break;
      }
      combined = next;
    }
    final blocked = observed.any((e) => e.referenceUnavailable && combined.contains(e.reference));
    return LibrarySnapshot(nextId: nextId, entries: observed, identities: [
      ...identities.where((g) => !overlapping.contains(g)),
      if (!blocked && observed.any((e) => combined.contains(e.reference))) combined,
    ]);
  }

  /// A contradiction invalidates the whole affected component, conservatively.
  /// Do not infer that remaining members are still equivalent.
  LibrarySnapshot invalidate(MusicKind kind, Set<String> valid, Set<String> contradicted) =>
      LibrarySnapshot(nextId: nextId, entries: savedEntries, identities: [
        for (final group in identities)
          if (group.kind != kind ||
              !group.members.any((m) => valid.contains(m.reference.url)) ||
              !group.members.any((m) => contradicted.contains(m.reference.url))) group,
      ]);

  Json toJson() => {
    'schema': schemaVersion,
    'next_id': nextId,
    'entries': savedEntries.map((entry) => entry.toJson()).toList(),
    'identities': identities.map((g) => g.toJson()).toList(),
  };

  factory LibrarySnapshot.fromJson(Json json) {
    final version = json['schema'];
    if (version != 1 && version != schemaVersion) {
      throw const FormatException('Unsupported library schema');
    }
    return LibrarySnapshot(
      nextId: json['next_id'] as int,
      entries: (json['entries'] as List)
          .map((entry) => LibraryEntry.fromJson(Json.from(entry as Map))).toList(),
      identities: version == 1 ? const [] : (json['identities'] as List)
          .map((g) => LibraryIdentity.fromJson(Json.from(g as Map))).toList(),
    );
  }
}
