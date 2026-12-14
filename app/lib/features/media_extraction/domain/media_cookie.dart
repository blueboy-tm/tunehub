/// The origin check also applies when a cookie permits a wider DNS domain.
bool sameMediaOrigin(Uri a, Uri b) =>
    a.scheme == b.scheme && a.host == b.host && a.port == b.port;

class MediaCookie {
  final String name, value, domain, path;
  final bool hostOnly, secure;
  final DateTime? expiresAt;

  MediaCookie._(
    this.name,
    this.value,
    this.domain,
    this.path,
    this.hostOnly,
    this.secure,
    this.expiresAt,
  );

  (String, String, String) get key => (name, domain, path);

  static final _name = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
  static final _value = RegExp(
    r'^[\x21\x23-\x2b\x2d-\x3a\x3c-\x5b\x5d-\x7e]*$',
  );
  static final _domain = RegExp(r'^[a-z0-9-]+(?:\.[a-z0-9-]+)*$');
  static final _part = RegExp(r'(?:[^;"\\]|"(?:[^"\\]|\\.)*")+(?:;|$)');
  static const _attributes = {'domain', 'path', 'secure', 'expires', 'version'};

  static MediaCookie? scoped({
    required Uri source,
    required String name,
    required String value,
    String? domain,
    required String path,
    required bool secure,
    DateTime? expiresAt,
  }) {
    final hostOnly = domain == null || !domain.startsWith('.');
    final normalized = (domain ?? source.host).toLowerCase().replaceFirst(
      RegExp(r'^\.'),
      '',
    );
    if (!_name.hasMatch(name) ||
        !_value.hasMatch(value) ||
        !_domain.hasMatch(normalized) ||
        !path.startsWith('/') ||
        !_domainMatches(source.host, normalized, hostOnly)) {
      return null;
    }
    return MediaCookie._(
      name,
      value,
      normalized,
      path,
      hostOnly,
      secure,
      expiresAt,
    );
  }

  /// yt-dlp exports scoped cookies separately from its HTTP headers. Each
  /// cookie's attributes follow it in a semicolon-separated sequence.
  static Iterable<MediaCookie> fromYtDlp(Object? serialized, Uri source) sync* {
    if (serialized is! String || serialized.length > 65536) return;
    String? name;
    var value = '';
    final attrs = <String, String>{};
    MediaCookie? finish() {
      final cookieName = name;
      final domain = attrs['domain'];
      final path = attrs['path'];
      if (cookieName == null || domain == null || path == null) return null;
      final expires = attrs['expires'];
      final seconds = int.tryParse(expires ?? '');
      if (expires != null &&
          (seconds == null || seconds < 0 || seconds > 253402300799)) {
        return null;
      }
      return scoped(
        source: source,
        name: cookieName,
        value: value,
        domain: domain,
        path: path,
        secure: attrs.containsKey('secure'),
        expiresAt: seconds == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true),
      );
    }

    for (var offset = 0; offset < serialized.length;) {
      final match = _part.matchAsPrefix(serialized, offset);
      if (match == null) return;
      offset = match.end;
      final part = match[0]!.replaceFirst(RegExp(r';$'), '').trim();
      final equals = part.indexOf('=');
      final key = (equals < 0 ? part : part.substring(0, equals)).trim();
      var field = equals < 0 ? '' : part.substring(equals + 1).trim();
      if (field.length >= 2 && field.startsWith('"') && field.endsWith('"')) {
        field = field.substring(1, field.length - 1);
      }
      final lower = key.toLowerCase();
      if (_attributes.contains(lower)) {
        attrs[lower] = field;
      } else {
        final cookie = finish();
        if (cookie != null) yield cookie;
        attrs.clear();
        name = equals < 0 ? null : key;
        value = field;
      }
    }
    final cookie = finish();
    if (cookie != null) yield cookie;
  }

  static bool _domainMatches(String host, String domain, bool hostOnly) =>
      host == domain || (!hostOnly && host.endsWith('.$domain'));

  bool matches(Uri uri, DateTime now) {
    final requestPath = uri.path.isEmpty ? '/' : uri.path;
    return (!secure || uri.scheme == 'https') &&
        (expiresAt == null || expiresAt!.isAfter(now)) &&
        _domainMatches(uri.host, domain, hostOnly) &&
        (requestPath == path ||
            requestPath.startsWith(path.endsWith('/') ? path : '$path/'));
  }
}
