import 'package:tunehub_core/tunehub_core.dart';

import 'library_entry.dart';

/// Convert supported share links to an exact track page. Never follow an
/// arbitrary redirect, keep tracking parameters, or treat a stream as a page.
LibraryReference? parsePastedTrackLink(String input) {
  final text = input.trim();
  if (text.isEmpty ||
      text.length > 2048 ||
      text.runes.any((c) => c <= 32 || c == 127) ||
      text.contains('\\')) {
    return null;
  }
  try {
    final link = Uri.parse(text);
    if (!link.isScheme('https') ||
        !link.hasAuthority ||
        link.authority.contains('@') ||
        link.port != 443) {
      return null;
    }
    final path = link.pathSegments;
    final host = link.host;
    if (const {
      'youtube.com',
      'www.youtube.com',
      'm.youtube.com',
      'music.youtube.com',
      'youtu.be',
    }.contains(host)) {
      final videos = link.queryParametersAll['v'];
      String? id;
      if (host == 'youtu.be') {
        if (path.length == 1 && videos == null) id = path.single;
      } else if (link.path == '/watch' && videos?.length == 1) {
        id = videos!.single;
      } else if (path.length == 2 &&
          videos == null &&
          const {'shorts', 'live'}.contains(path.first)) {
        id = path.last;
      }
      if (id == null) return null;
      final music = host == 'music.youtube.com';
      return LibraryReference(
        MusicKind.track,
        music ? 'YM' : 'Y',
        Uri.https(music ? host : 'www.youtube.com', '/watch', {
          'v': id,
        }).toString(),
      );
    }
    if (host == 'open.spotify.com') {
      final parts =
          path.isNotEmpty &&
              RegExp(
                r'^intl-[a-z]{2}(-[a-z]{2})?$',
                caseSensitive: false,
              ).hasMatch(path.first)
          ? path.skip(1).toList()
          : path;
      if (parts.length != 2 || parts.first != 'track') return null;
      return LibraryReference(
        MusicKind.track,
        'Spotify',
        Uri.https(host, '/track/${parts.last}').toString(),
      );
    }
    if (host == 'soundcloud.com' ||
        host == 'www.soundcloud.com' ||
        host == 'm.soundcloud.com') {
      if (path.length != 2 ||
          const {
            'discover',
            'search',
            'stream',
            'charts',
            'stations',
            'you',
            'upload',
            'settings',
          }.contains(path.first)) {
        return null;
      }
      // Rebuild using segments so an escaped slash cannot become a separator.
      return LibraryReference(
        MusicKind.track,
        'SC',
        Uri(
          scheme: 'https',
          host: 'soundcloud.com',
          pathSegments: path,
        ).toString(),
      );
    }
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
  return null;
}
