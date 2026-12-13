import 'dart:async';
import 'dart:io';

import 'bundled_runtime.dart';

/// The default origin and redirect hosts are build-owned. Alternate origins
/// and TLS clients are for controlled HTTPS fixtures.
class DesktopReleaseAssets {
  DesktopReleaseAssets({
    Uri? base,
    Map<String, int> redirectHosts = const {
      'release-assets.githubusercontent.com': 443,
      'objects.githubusercontent.com': 443,
    },
    HttpClient Function()? createClient,
    this.connectionTimeout = const Duration(seconds: 10),
    this.idleTimeout = const Duration(seconds: 20),
    this.transferTimeout = const Duration(minutes: 10),
  }) : _base =
           base ??
           Uri.parse(
             'https://github.com/blueboy-tm/tunehub/releases/download/engine-desktop-stable/',
           ),
       _redirectHosts = Map.unmodifiable(redirectHosts),
       _createClient = createClient ?? HttpClient.new;

  final Uri _base;
  final Map<String, int> _redirectHosts;
  final HttpClient Function() _createClient;
  final Duration connectionTimeout;
  final Duration idleTimeout;
  final Duration transferTimeout;

  Future<List<int>?> metadata(
    String asset,
    int limit, {
    void Function(void Function()?)? onAbort,
  }) async {
    final bytes = <int>[];
    final found = await read(
      asset,
      limit: limit,
      allowMissing: true,
      onAbort: onAbort,
      consume: (chunk) async => bytes.addAll(chunk),
    );
    return found ? bytes : null;
  }

  Future<bool> read(
    String asset, {
    required int limit,
    required Future<void> Function(List<int>) consume,
    int? exactBytes,
    bool allowMissing = false,
    void Function(void Function()?)? onAbort,
  }) async {
    if (!RegExp(
      r'^runtime-(?:linux|windows|macos)-(?:x64|arm64|universal)\.(?:json|sig|tar)$',
    ).hasMatch(asset)) {
      throw const RuntimeException('runtime_download_source_invalid');
    }
    final client = _createClient()
      ..connectionTimeout = connectionTimeout
      ..autoUncompress = false;
    var timedOut = false;
    final timer = Timer(exactBytes == null ? idleTimeout : transferTimeout, () {
      timedOut = true;
      client.close(force: true);
    });
    try {
      onAbort?.call(() => client.close(force: true));
      var uri = _base.resolve(asset);
      for (var redirects = 0; ; redirects++) {
        if (uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            uri.hasFragment ||
            (redirects > 0 && _redirectHosts[uri.host] != uri.port)) {
          throw const RuntimeException('runtime_download_redirect');
        }
        final request = await client.getUrl(uri).timeout(idleTimeout);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, 'TuneHub');
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close().timeout(idleTimeout);
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers[HttpHeaders.locationHeader];
          final next = location?.length == 1
              ? Uri.tryParse(location!.single)
              : null;
          if (redirects >= 2 || next == null || !next.isAbsolute) {
            throw const RuntimeException('runtime_download_redirect');
          }
          // Discard the redirect body without draining an unbounded response.
          await response.listen(null).cancel();
          uri = next;
          continue;
        }
        if (response.statusCode == HttpStatus.notFound &&
            allowMissing &&
            redirects == 0) {
          return false;
        }
        if (response.statusCode != HttpStatus.ok ||
            (response.headers.value(HttpHeaders.contentEncodingHeader) ??
                    'identity') !=
                'identity') {
          final status = response.statusCode;
          final retryable =
              (status == 408 || status >= 500 && status <= 599) &&
              response.headers['retry-after'] == null;
          throw RuntimeException(
            retryable ? 'runtime_download_failed' : 'runtime_download_response',
          );
        }
        final declared = response.contentLength;
        if (declared > limit ||
            (declared >= 0 && exactBytes != null && declared != exactBytes)) {
          throw const RuntimeException('runtime_download_size');
        }
        var length = 0;
        await for (final chunk in response.timeout(idleTimeout)) {
          length += chunk.length;
          if (length > limit)
            throw const RuntimeException('runtime_download_size');
          await consume(chunk);
        }
        if (timedOut) throw const RuntimeException('runtime_download_timeout');
        if (exactBytes != null && length != exactBytes) {
          throw const RuntimeException('runtime_download_size');
        }
        return true;
      }
    } on RuntimeException {
      rethrow;
    } on TimeoutException {
      throw const RuntimeException('runtime_download_timeout');
    } on TlsException {
      throw const RuntimeException('runtime_download_tls');
    } on FileSystemException {
      throw const RuntimeException('runtime_download_io');
    } on Exception {
      throw RuntimeException(
        timedOut ? 'runtime_download_timeout' : 'runtime_download_failed',
      );
    } finally {
      timer.cancel();
      onAbort?.call(null);
      client.close(force: true);
    }
  }
}
