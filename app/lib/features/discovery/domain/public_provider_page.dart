/// Allow only known public provider page shapes. Do not expose signed media,
/// credentials, fragments, unknown query parameters, or arbitrary redirects.
Uri? publicProviderPage(String provider, String? link) {
  final uri = link == null ? null : Uri.tryParse(link);
  if (uri == null || uri.scheme != 'https' || uri.port != 443 ||
      uri.userInfo.isNotEmpty || uri.hasFragment) {
    return null;
  }
  final parts = uri.pathSegments;
  bool token(String s) => RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(s);
  bool onlyQuery(Set<String> keys) => uri.queryParametersAll.entries.every(
      (entry) => keys.contains(entry.key) && entry.value.length == 1 &&
          token(entry.value.single));
  final valid = switch (provider) {
    'Spotify' => uri.host == 'open.spotify.com' && !uri.hasQuery &&
        parts.length == 2 &&
        const {'artist', 'album', 'track', 'playlist'}.contains(parts.first) &&
        token(parts.last),
    'SC' => const {'soundcloud.com', 'www.soundcloud.com'}.contains(uri.host) &&
        !uri.hasQuery && parts.isNotEmpty && parts.length <= 3 &&
        parts.every(token) &&
        (parts.length < 3 || parts[1] == 'sets'),
    'Y' || 'YM' =>
        (provider == 'YM' ? uri.host == 'music.youtube.com' :
            const {'youtube.com', 'www.youtube.com', 'm.youtube.com'}.contains(uri.host)) &&
        ((uri.path == '/watch' && onlyQuery({'v', 'list'}) &&
            (uri.queryParameters['v']?.length ?? 0) == 11) ||
         (uri.path == '/playlist' && onlyQuery({'list'}) &&
            (uri.queryParameters['list']?.isNotEmpty ?? false)) ||
         (!uri.hasQuery &&
             ((parts.length == 2 && const {'channel', 'c', 'user', 'browse'}.contains(parts.first) &&
                 token(parts.last)) ||
              (parts.length == 1 && parts.first.startsWith('@') &&
                 token(parts.first.substring(1)))))),
    _ => false,
  };
  return valid ? uri : null;
}
