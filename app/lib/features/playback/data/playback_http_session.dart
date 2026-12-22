import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../../core/diagnostics/debug_diagnostics.dart';
import '../../media_extraction/domain/extracted_media.dart';
import '../../media_extraction/domain/media_cookie.dart';

/// Streams one extracted format to the native player through loopback.
/// Only opaque local URLs enter libmpv. Every upstream hop is checked here,
/// including requests initiated by the HLS demuxer.
class PlaybackHttpSession {
  static const _timeout = Duration(seconds: 20);
  static const _playlistLimit = 2 * 1024 * 1024;
  static final _range = RegExp(r'^bytes=(?:[0-9]+-[0-9]*|-[0-9]+)$');
  static final _extension = RegExp(r'\.[a-zA-Z0-9]{1,8}$');
  static final _attribute = RegExp(r'(?:^|,)([A-Z0-9-]+)=("[^"]*"|[^,]*)');

  final HttpServer _server;
  final HttpClient _client;
  final MediaFormat _format;
  final String _token;
  final _resources = <String, Uri>{};
  final _paths = <Uri, String>{};
  final _diagnosticResources = kDebugMode ? <String, String>{} : null;
  final _cookies = <(String, (String, String, String)), MediaCookie>{};
  final _activeBodies = <StreamIterator<List<int>>>{};
  bool _closed = false;
  bool _requestedInitialMedia = false;
  bool _initialFormatForbidden = false;
  bool _upstreamAccessDenied = false;
  DateTime? _transientUpstreamAt;
  bool takeTransientUpstream() {
    final at = _transientUpstreamAt;
    _transientUpstreamAt = null;
    return at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 3);
  }

  late final Uri playerUrl;

  bool get initialFormatForbidden => _initialFormatForbidden;
  bool get upstreamAccessDenied => _upstreamAccessDenied;

  /// The injected client is owned by the session, including on startup failure.
  static Future<PlaybackHttpSession> start(
    MediaFormat format, {
    HttpClient? client,
  }) async {
    final upstream = client ?? HttpClient();
    HttpServer? server;
    try {
      final random = Random.secure();
      final token = base64UrlEncode(
        List.generate(24, (_) => random.nextInt(256)),
      );
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final session = PlaybackHttpSession._(server, upstream, format, token);
      if (client == null) upstream.connectionFactory = session._connect;
      debugDiagnostic(
        'relay.session',
        () =>
            'created resource=${format.isHls ? 'hls_manifest' : 'media'} cookies=${format.cookies.length}',
      );
      return session;
    } catch (error, stack) {
      debugDiagnosticError(
        'relay.session',
        error,
        stack,
        category: 'relay_start_error',
      );
      upstream.close(force: true);
      await server?.close(force: true);
      throw const PlaybackHttpException();
    }
  }

  PlaybackHttpSession._(this._server, this._client, this._format, this._token) {
    _client.findProxy = (_) => 'DIRECT';
    _client.connectionTimeout = _timeout;
    _client.maxConnectionsPerHost = 8;
    for (final cookie in _format.cookies) {
      _cookies[(_format.url.origin, cookie.key)] = cookie;
    }
    playerUrl = _register(_format.url, playlist: _format.isHls);
    _server.listen(_serve);
  }

  Future<ConnectionTask<Socket>> _connect(Uri uri, String? _, int? _) async {
    // HLS and redirects can supply new hosts. Connect only to the address
    // validated here, preserving the lookup hostname for certificate checks.
    final addresses = await InternetAddress.lookup(uri.host).timeout(_timeout);
    final address = addresses.where(_publicAddress).firstOrNull;
    if (_closed || address == null) {
      debugDiagnostic(
        'relay.connect',
        () =>
            'failure=relay_error reason=${_closed ? 'session_closed' : 'no_public_address'}',
      );
      throw const PlaybackHttpException();
    }
    return connectUpstreamTls(address, uri.port);
  }

  // A direct HttpClient connection factory must perform TLS itself.
  // The resolved InternetAddress pins the connection to that IP and retains
  // its lookup hostname for SNI and certificate verification.
  @visibleForTesting
  static Future<ConnectionTask<SecureSocket>> connectUpstreamTls(
    InternetAddress address,
    int port, {
    SecurityContext? context,
  }) => SecureSocket.startConnect(address, port, context: context);

  static bool _publicAddress(InternetAddress address) {
    final b = address.rawAddress;
    if (address.type == InternetAddressType.IPv6) {
      return (b[0] & 0xe0) == 0x20 &&
          !(b[0] == 0x20 && (b[1] == 2 || (b[1] == 1 && b[2] < 2)));
    }
    return b[0] > 0 &&
        b[0] < 224 &&
        b[0] != 10 &&
        b[0] != 127 &&
        !(b[0] == 100 && b[1] >= 64 && b[1] < 128) &&
        !(b[0] == 169 && b[1] == 254) &&
        !(b[0] == 172 && b[1] >= 16 && b[1] <= 31) &&
        !(b[0] == 192 && (b[1] == 0 || b[1] == 168)) &&
        !(b[0] == 198 && (b[1] == 18 || b[1] == 19));
  }

  Uri _register(Uri uri, {bool playlist = false, bool segment = false}) {
    if (_closed || !_isUpstream(uri)) throw const PlaybackHttpException();
    final target = uri.removeFragment();
    final path = _paths.putIfAbsent(target, () {
      if (_resources.length >= 16384) throw const PlaybackHttpException();
      final suffix = playlist
          ? '.m3u8'
          : _extension.stringMatch(target.path) ?? '';
      final path = '/$_token/${_resources.length}$suffix';
      _resources[path] = target;
      return path;
    });
    if (kDebugMode) {
      if (playlist || path.toLowerCase().endsWith('.m3u8')) {
        _diagnosticResources![path] = 'hls_manifest';
      } else if (segment) {
        _diagnosticResources!.putIfAbsent(path, () => 'hls_segment');
      }
    }
    return Uri.http('127.0.0.1:${_server.port}', path);
  }

  static bool _isUpstream(Uri uri) =>
      uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      uri.toString().length <= 16384;

  Future<void> _serve(HttpRequest incoming) async {
    final outgoing = incoming.response;
    var resource = 'unknown';
    var servingMedia = false;
    try {
      final target = _resources[incoming.uri.path];
      if (target == null ||
          incoming.uri.hasQuery ||
          incoming.headers.value(HttpHeaders.hostHeader) !=
              playerUrl.authority ||
          (incoming.method != 'GET' && incoming.method != 'HEAD')) {
        outgoing.statusCode = HttpStatus.notFound;
        return;
      }
      final range = incoming.headers.value(HttpHeaders.rangeHeader);
      if (kDebugMode) {
        resource =
            _diagnosticResources![incoming.uri.path] ??
            (target == _format.url.removeFragment() ? 'media' : 'hls_resource');
        debugDiagnostic(
          'relay.request',
          () =>
              'method=${incoming.method} resource=$resource range=${range != null}',
        );
      }
      if (range != null && !_range.hasMatch(range)) {
        outgoing.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        return;
      }
      final initialMedia =
          !_requestedInitialMedia &&
          incoming.method == 'GET' &&
          incoming.uri.path == playerUrl.path;
      if (initialMedia) _requestedInitialMedia = true;
      servingMedia = true;
      await _serveMedia(
        incoming,
        target,
        range,
        resource,
        initialMedia: initialMedia,
      );
    } catch (error, stack) {
      if (!servingMedia) {
        _logRelayError('relay.request resource=$resource', error, stack);
      }
      try {
        outgoing.statusCode = HttpStatus.badGateway;
      } on StateError {
        // Streaming already began. Close the response below.
      }
    } finally {
      debugDiagnostic(
        'relay.response',
        () => 'resource=$resource status=${outgoing.statusCode}',
      );
      try {
        await outgoing.close();
      } catch (error, stack) {
        _logRelayError('relay.response_close resource=$resource', error, stack);
      }
    }
  }

  /// A plain rejection of the very first direct media GET is distinct
  /// from an authentication or human-verification challenge. Inspect only a
  /// bounded error prefix in memory; never log or forward the error payload.
  Future<bool> _isPlainMediaRejection(HttpClientResponse response) async {
    final stream = StreamIterator<List<int>>(response);
    const limit = 8 * 1024;
    try {
      if (response.headers['www-authenticate']?.isNotEmpty == true ||
          response.headers['proxy-authenticate']?.isNotEmpty == true ||
          response.headers['cf-mitigated']?.any(
                (h) => h.toLowerCase().contains('challenge'),
              ) ==
              true ||
          response.contentLength > limit) {
        return false;
      }
      final data = BytesBuilder(copy: false);
      final timer = Stopwatch()..start();
      while (true) {
        final remaining = const Duration(seconds: 2) - timer.elapsed;
        if (remaining <= Duration.zero) return false;
        if (!await stream.moveNext().timeout(remaining)) break;
        final chunk = stream.current;
        if (chunk.length + data.length > limit) return false;
        data.add(chunk);
      }
      final value = utf8
          .decode(data.takeBytes(), allowMalformed: true)
          .toLowerCase();
      const challenges = [
        'captcha',
        'not a bot',
        'not a robot',
        'verify you are human',
        'bot verification',
        'confirm your age',
        'age verification',
        'authentication required',
        'sign in to confirm',
        'sign in to continue',
        'challenge-platform',
        'cf-chl-',
        'account verification',
        'please log in',
        'please login',
        'log in to',
        'login required',
        'sign in required',
        'not authorized',
        'not authorised',
        'permission denied',
        'access restricted',
        'ip blocked',
        'rate limit',
      ];
      if (challenges.any(value.contains)) return false;
      // A readable 403 is not proof that media credentials are stale. Only
      // explicit expiry messages or a bare rejection of an identified signed media URL qualify.
      const expiration = [
        'url has expired',
        'url expired',
        'signature has expired',
        'signature expired',
        'token has expired',
        'token expired',
        'request has expired',
        'request expired',
        'expired signature',
        'expired url',
        'expired token',
      ];
      if (expiration.any(value.contains)) return true;
      final url = _format.url;
      final host = url.host.toLowerCase();
      final expires = int.tryParse(url.queryParameters['expire'] ?? '');
      final signed = url.queryParameters.keys.any(
        const {'sig', 'lsig', 'signature'}.contains,
      );
      return (value.trim().isEmpty || value.trim() == 'forbidden') &&
          (host == 'googlevideo.com' || host.endsWith('.googlevideo.com')) &&
          url.path == '/videoplayback' &&
          signed &&
          expires != null &&
          expires > 0;
    } on Exception {
      // Do not guess that an uninspectable denial is refreshable.
      return false;
    } finally {
      await stream.cancel();
    }
  }

  Future<void> _serveMedia(
    HttpRequest incoming,
    Uri target,
    String? range,
    String resource, {
    required bool initialMedia,
  }) async {
    var stage = 'relay.upstream_request';
    try {
      final (response, resolved) = await _fetch(
        incoming.method,
        target,
        _format.isHls && target == _format.url.removeFragment() ? null : range,
        resource,
      );
      stage = 'relay.upstream_response';
      if (_closed) {
        await response.listen(null).cancel();
        return;
      }
      if (initialMedia) {
        switchTrace(
          'relay_initial_response',
          () => 'status=${response.statusCode} hls=${_format.isHls}',
        );
        _initialFormatForbidden = false;
      }
      final outgoing = incoming.response;
      // Only explicit temporary server failures qualify for automatic recovery.
      // Never classify authorization, rate limits or access denial as transient.
      _transientUpstreamAt = const {502, 503, 504}.contains(response.statusCode)
          ? DateTime.now()
          : null;
      outgoing.statusCode = response.statusCode;
      if (!const {200, 206}.contains(response.statusCode)) {
        switchTrace(
          'relay_http_failure',
          () => 'status=${response.statusCode} initial=$initialMedia',
        );
        debugDiagnostic(
          'relay.upstream_response',
          () =>
              'failure=upstream_http_error resource=$resource status=${response.statusCode}',
        );
        // Preserve status and the range size hint without relaying server errors.
        if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
          _copyHeader(response, outgoing, HttpHeaders.contentRangeHeader);
        }
        if (response.statusCode == HttpStatus.forbidden &&
            initialMedia &&
            !_format.isHls) {
          _initialFormatForbidden = await _isPlainMediaRejection(response);
          _upstreamAccessDenied = !_initialFormatForbidden;
          switchTrace(
            'relay_403_classification',
            () => 'initial_media=true refreshable=$_initialFormatForbidden',
          );
        } else {
          if (const {401, 403, 407}.contains(response.statusCode)) {
            _upstreamAccessDenied = true;
          }
          await response.listen(null).cancel();
        }
        return;
      }
      final contentType =
          response.headers.contentType?.mimeType.toLowerCase() ?? '';
      final playlist =
          (_format.isHls && target == _format.url.removeFragment()) ||
          resolved.path.toLowerCase().endsWith('.m3u8') ||
          contentType.contains('mpegurl');
      if (incoming.method == 'HEAD') {
        if (!playlist) _copyMediaHeaders(response, outgoing);
        await response.listen(null).cancel();
        return;
      }

      stage = 'relay.upstream_body';
      final body = response.timeout(_timeout);
      final stream = StreamIterator(body);
      _activeBodies.add(stream);
      try {
        // Some CDNs redirect to a manifest without a filename or HLS MIME type.
        final prefix = <int>[];
        while (prefix.length < 10 && await stream.moveNext()) {
          prefix.addAll(stream.current);
        }
        final sniffedPlaylist = utf8
            .decode(prefix.take(10).toList(), allowMalformed: true)
            .startsWith('#EXTM3U');
        if (playlist || sniffedPlaylist) {
          debugDiagnostic(
            'relay.hls_manifest',
            () => 'received method=${incoming.method}',
          );
          stage = 'relay.hls_manifest_body';
          final bytes = BytesBuilder(copy: false)..add(prefix);
          while (await stream.moveNext()) {
            if (bytes.length + stream.current.length > _playlistLimit) {
              throw const PlaybackHttpException();
            }
            bytes.add(stream.current);
          }
          stage = 'relay.hls_manifest_rewrite';
          if (bytes.length > _playlistLimit) {
            throw const PlaybackHttpException();
          }
          final manifest = _rewriteManifest(
            utf8.decode(bytes.takeBytes()),
            resolved,
          );
          outgoing.statusCode = HttpStatus.ok;
          outgoing.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          );
          final encoded = utf8.encode(manifest);
          outgoing.contentLength = encoded.length;
          outgoing.add(encoded);
        } else {
          stage = 'relay.media_body';
          _copyMediaHeaders(response, outgoing);
          outgoing.bufferOutput = false;
          outgoing.add(prefix);
          await outgoing.flush();
          await outgoing.addStream(_remaining(stream));
        }
      } finally {
        _activeBodies.remove(stream);
        await stream.cancel();
      }
    } catch (error, stack) {
      _logRelayError('$stage resource=$resource', error, stack, upstream: true);
      rethrow;
    }
  }

  static Stream<List<int>> _remaining(StreamIterator<List<int>> stream) async* {
    while (await stream.moveNext()) {
      yield stream.current;
    }
  }

  String _rewriteManifest(String manifest, Uri base) {
    final lines = const LineSplitter().convert(
      manifest.replaceFirst('\ufeff', ''),
    );
    if (lines.firstOrNull != '#EXTM3U') throw const PlaybackHttpException();
    var variant = false;
    final rewritten = lines
        .map((source) {
          final line = source.trim();
          if (line.isEmpty) return line;
          if (!line.startsWith('#')) {
            final uri = _manifestUri(
              base,
              line,
              playlist: variant,
              segment: !variant,
            );
            variant = false;
            return uri;
          }
          if (line.startsWith('#EXT-X-STREAM-INF:')) variant = true;
          if (line.startsWith('#EXT-X-DEFINE:') ||
              line.startsWith('#EXT-X-CONTENT-STEERING:')) {
            throw const PlaybackHttpException();
          }
          final colon = line.indexOf(':');
          if (colon < 0 || !line.startsWith('#EXT-X-')) return line;
          final tag = line.substring(0, colon);
          final attributes = line.substring(colon + 1);
          if (tag == '#EXT-X-KEY' || tag == '#EXT-X-SESSION-KEY') {
            final params = {
              for (final match in _attribute.allMatches(attributes))
                match[1]: match[2],
            };
            if (!const {'NONE', 'AES-128'}.contains(params['METHOD']) ||
                (params['KEYFORMAT'] != null &&
                    params['KEYFORMAT'] != '"identity"')) {
              throw const PlaybackHttpException();
            }
          }
          final playlist = const {
            '#EXT-X-MEDIA',
            '#EXT-X-I-FRAME-STREAM-INF',
            '#EXT-X-RENDITION-REPORT',
          }.contains(tag);
          return '$tag:${attributes.replaceAllMapped(_attribute, (match) {
            if (match[1] != 'URI') return match[0]!;
            final value = match[2]!;
            if (!value.startsWith('"') || !value.endsWith('"') || value.length < 3) {
              throw const PlaybackHttpException();
            }
            final local = _manifestUri(base, value.substring(1, value.length - 1), playlist: playlist, segment: tag == '#EXT-X-PART');
            return '${match[0]!.startsWith(',') ? ',' : ''}URI="$local"';
          })}';
        })
        .join('\n');
    return '$rewritten\n';
  }

  String _manifestUri(
    Uri base,
    String reference, {
    required bool playlist,
    required bool segment,
  }) {
    if (reference.contains(r'{$')) throw const PlaybackHttpException();
    return _register(
      base.resolve(reference),
      playlist: playlist,
      segment: segment,
    ).toString();
  }

  Future<(HttpClientResponse, Uri)> _fetch(
    String method,
    Uri uri,
    String? range,
    String resource,
  ) async {
    for (var hop = 0; hop <= 5 && !_closed; hop++) {
      debugDiagnostic(
        'relay.upstream_request',
        () =>
            'method=$method resource=$resource hop=$hop range=${range != null}',
      );
      final request = await _client.openUrl(method, uri).timeout(_timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
      if (sameMediaOrigin(_format.url, uri)) {
        _format.httpHeaders.forEach(request.headers.set);
      }
      final now = DateTime.now().toUtc();
      final origin = uri.origin;
      final cookies = [
        for (final entry in _cookies.entries)
          if (entry.key.$1 == origin && entry.value.matches(uri, now))
            entry.value,
      ]..sort((a, b) => b.path.length.compareTo(a.path.length));
      if (cookies.isNotEmpty) {
        request.headers.set(
          HttpHeaders.cookieHeader,
          cookies.map((cookie) => '${cookie.name}=${cookie.value}').join('; '),
        );
      }
      debugDiagnostic(
        'relay.upstream_headers',
        () =>
            'resource=$resource headers=[${_headerNames(request.headers)}] cookies=${cookies.length}',
      );
      final response = await request.close().timeout(
        _timeout,
        onTimeout: () {
          debugDiagnosticError(
            'relay.upstream_response resource=$resource',
            TimeoutException('Upstream response timed out'),
            StackTrace.current,
            category: 'network_timeout',
          );
          request.abort();
          throw const PlaybackHttpException();
        },
      );
      debugDiagnostic(
        'relay.upstream_response',
        () =>
            'resource=$resource hop=$hop status=${response.statusCode} '
            'headers=[${_headerNames(response.headers)}] '
            'set_cookies=${response.headers[HttpHeaders.setCookieHeader]?.length ?? 0}',
      );
      _rememberCookies(response, uri);
      if (!const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        return (response, uri);
      }
      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.listen(null).cancel();
      if (location == null) {
        debugDiagnostic(
          'relay.redirect',
          () => 'resource=$resource hop=$hop decision=missing_location',
        );
        break;
      }
      final next = uri.resolve(location).removeFragment();
      debugDiagnostic(
        'relay.redirect',
        () =>
            'resource=$resource hop=$hop status=${response.statusCode} '
            'decision=${!_isUpstream(next)
                ? 'blocked'
                : hop == 5
                ? 'hop_limit'
                : 'follow'} '
            'same_origin=${sameMediaOrigin(uri, next)}',
      );
      if (!_isUpstream(next)) break;
      uri = next;
    }
    throw const PlaybackHttpException();
  }

  void _rememberCookies(HttpClientResponse response, Uri uri) {
    if (_closed) return;
    final requestPath = uri.path;
    final slash = requestPath.lastIndexOf('/');
    final defaultPath = slash > 0 ? requestPath.substring(0, slash) : '/';
    final now = DateTime.now().toUtc();
    _cookies.removeWhere(
      (_, cookie) => cookie.expiresAt?.isAfter(now) == false,
    );
    for (final header
        in response.headers[HttpHeaders.setCookieHeader] ?? const <String>[]) {
      try {
        if (header.length > 4096) continue;
        final parsed = Cookie.fromSetCookieValue(header);
        final domain = parsed.domain;
        final maxAge = parsed.maxAge;
        final cookie = MediaCookie.scoped(
          source: uri,
          name: parsed.name,
          value: parsed.value,
          domain: domain == null || domain.startsWith('.')
              ? domain
              : '.$domain',
          path: parsed.path?.startsWith('/') == true
              ? parsed.path!
              : defaultPath,
          secure: parsed.secure,
          expiresAt: maxAge == null
              ? parsed.expires
              : now.add(Duration(seconds: max(0, min(maxAge, 34560000)))),
        );
        if (cookie == null) continue;
        final key = (uri.origin, cookie.key);
        if (cookie.expiresAt?.isAfter(now) == false) {
          _cookies.remove(key);
        } else if (_cookies.length < 256 || _cookies.containsKey(key)) {
          _cookies[key] = cookie;
        }
      } on FormatException catch (error, stack) {
        debugDiagnosticError(
          'relay.set_cookie',
          error,
          stack,
          category: 'invalid_cookie',
        );
      }
    }
  }

  static void _copyMediaHeaders(HttpClientResponse source, HttpResponse dest) {
    for (final name in [
      HttpHeaders.contentTypeHeader,
      HttpHeaders.contentRangeHeader,
      HttpHeaders.acceptRangesHeader,
      HttpHeaders.contentEncodingHeader,
      HttpHeaders.contentLengthHeader,
    ]) {
      if ((name == HttpHeaders.contentLengthHeader ||
              name == HttpHeaders.contentEncodingHeader) &&
          source.compressionState ==
              HttpClientResponseCompressionState.decompressed) {
        continue;
      }
      _copyHeader(source, dest, name);
    }
  }

  static void _copyHeader(
    HttpClientResponse source,
    HttpResponse dest,
    String name,
  ) {
    final value = source.headers[name];
    if (value != null) dest.headers.set(name, value);
  }

  Future<void> close() async {
    _closed = true;
    try {
      await _server.close(force: true);
      // Cancel HLS reads before aborting their sockets. Otherwise Dart can
      // forward an in-flight upstream HTTP error through the player response.
      await Future.wait(_activeBodies.toList().map((body) => body.cancel()));
    } finally {
      _client.close(force: true);
      _cookies.clear();
      _resources.clear();
      _paths.clear();
      _diagnosticResources?.clear();
    }
  }

  static String _headerNames(HttpHeaders headers) {
    // Response header names are also upstream-controlled.
    const known = {
      'accept',
      'accept-encoding',
      'accept-language',
      'accept-ranges',
      'age',
      'cache-control',
      'connection',
      'content-encoding',
      'content-length',
      'content-range',
      'content-type',
      'cookie',
      'date',
      'etag',
      'expires',
      'host',
      'last-modified',
      'location',
      'origin',
      'range',
      'referer',
      'sec-fetch-dest',
      'sec-fetch-mode',
      'sec-fetch-site',
      'sec-fetch-user',
      'server',
      'set-cookie',
      'transfer-encoding',
      'user-agent',
      'vary',
    };
    final names = <String>[];
    var other = 0;
    headers.forEach((name, _) {
      final normalized = name.toLowerCase();
      if (known.contains(normalized)) {
        names.add(normalized);
      } else {
        other++;
      }
    });
    names.sort();
    if (other > 0) names.add('other=$other');
    return names.join(', ');
  }

  static void _logRelayError(
    String stage,
    Object error,
    StackTrace stack, {
    bool upstream = false,
  }) {
    if (!kDebugMode) return;
    final category = switch (error) {
      TimeoutException() => 'network_timeout',
      SocketException() || TlsException() => 'network_error',
      HttpException() when upstream => 'network_error',
      _ => 'relay_error',
    };
    debugDiagnosticError(stage, error, stack, category: category);
  }
}

class PlaybackHttpException implements Exception {
  const PlaybackHttpException();
  @override
  String toString() => 'Could not stream the selected media.';
}
