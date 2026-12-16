import 'package:tunehub_core/tunehub_core.dart';

import '../domain/library_entry.dart';

/// Accept only rows originating from CanonicalRepository's verified registry.
/// A MusicItem, possible-source list, or matching canonical_id is NOT proof.
/// Copy allowlisted fields only, never raw cached/provider/extractor payloads.
LibraryIdentity? libraryIdentityFromVerifiedRow(Json? row) {
  if (row == null) return null;
  try {
    final kind = MusicKind.values.byName(row['kind'] as String);
    final reason = row['evidence'];
    if (reason is! String || (reason != 'direct_identity' &&
        !(kind == MusicKind.artist && reason == 'search_catalog_evidence'))) {
      return null;
    }
    final links = Map<String, String>.from(row['links'] as Map);
    final sources = row['source_rows'] as Map;
    final members = <LibraryIdentityMember>[];
    for (final link in links.entries) {
      final source = sources[link.value] as Map;
      if (source['platform'] != link.key || source['url'] != link.value ||
          source['candidate'] == true ||
          (source['match_status']?.toString().startsWith('possible') ?? false)) {
        return null;
      }
      final evidence = source['evidence'] as String?;
      if (kind == MusicKind.track && !const {
        'selected_page', 'recording_metadata', 'recording_isrc',
        'shared_youtube_resource',
      }.contains(evidence)) {
        return null;
      }
      if (evidence == 'shared_youtube_resource') {
        final peer = sources[source['shared_with']] as Map?;
        if (peer == null || peer['id'] != source['id'] ||
            peer['platform'] == link.key ||
            links[peer['platform']] != source['shared_with'] ||
            !const {'Y', 'YM'}.contains(link.key) ||
            !const {'Y', 'YM'}.contains(peer['platform']) ||
            peer['evidence'] == 'shared_youtube_resource') {
          return null;
        }
      }
      final reference = LibraryReference(kind, link.key, link.value);
      final isrc = source['isrc'] as String?;
      members.add(LibraryIdentityMember(reference, source['id'] as String,
          evidence ?? reason,
          isrc: isrc == null || isrc.isEmpty ? null : isrc.toUpperCase()));
    }
    return LibraryIdentity(members);
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  } on ArgumentError {
    return null;
  }
}
