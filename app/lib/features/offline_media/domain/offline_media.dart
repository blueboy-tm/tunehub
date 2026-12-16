import '../../library/domain/library_entry.dart';
import '../../playback/domain/playback_backend.dart';

/// A stable selection. The provider adapter must re-authorize it on each
/// attempt. An extracted playback URL is never authorization to download.
typedef OfflineSelection = ({
  LibraryReference reference,
  String title,
  String variant,
  PlaybackMode mode,
});

/// Only provider-specific adapters with explicit download authority implement
/// this capability. They own transport, policy checks, and rendition validation.
abstract interface class OfflineAuthority {
  Future<AuthorizedMedia> authorize(OfflineSelection selection);
}

enum OfflineContainer { mp4, mp3, matroska, ogg, flac }

class AuthorizedMedia {
  const AuthorizedMedia({
    required this.bytes,
    required this.length,
    required this.stillAuthorized,
    required this.container,
  });

  final Stream<List<int>> bytes;
  final int length;
  final OfflineContainer container;
  final bool Function() stillAuthorized;
}

class OfflineAsset {
  const OfflineAsset(this.id, this.selection, this.bytes, this.container);

  final String id;
  final OfflineSelection selection;
  final int bytes;
  final OfflineContainer container;
}

abstract interface class OfflineCatalog implements OfflineAuthority {
  Future<List<OfflineSelection>> availableVersions(LibraryReference reference);
}
