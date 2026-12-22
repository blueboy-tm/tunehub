import 'dart:convert';
import 'dart:io';
import 'dart:math';
import '../../../core/storage/offline_hls_manifest.dart';

/// Keep native playback on loopback: no file protocol for network playlists.
class LocalPlaybackHttpSession {
  LocalPlaybackHttpSession._(this._server, this.playerUrl);
  final HttpServer _server;
  final Uri playerUrl;

  static Future<LocalPlaybackHttpSession> start(File file) async {
    final length = await file.length();
    if (length <= 0) throw const FileSystemException('Empty audio file');
    final random = Random.secure();
    final token = base64UrlEncode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final ext = file.uri.pathSegments.last.split('.').last;
    final path = '/$token/audio.$ext';
    final resources = <String, File>{path: file};
    if (ext == 'm3u8') {
      if (length > maxOfflineHlsManifestBytes) {
        throw const FormatException('Offline HLS manifest too large');
      }
      for (final name in await offlineHlsBundleFiles(file)) {
        final chunk = File('${file.parent.path}/$name');
        if (await FileSystemEntity.type(chunk.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw const FileSystemException('Offline HLS chunk missing');
        }
        resources['/$token/$name'] = chunk;
      }
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final session = LocalPlaybackHttpSession._(
      server,
      Uri.http('127.0.0.1:${server.port}', path),
    );
    server.listen((request) async {
      final response = request.response;
      try {
        final media = resources[request.uri.path];
        if (media == null ||
            request.uri.hasQuery ||
            request.headers.value(HttpHeaders.hostHeader) !=
                session.playerUrl.authority ||
            (request.method != 'GET' && request.method != 'HEAD')) {
          response.statusCode = HttpStatus.notFound;
          return;
        }
        final size = await media.length();
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        response.headers.contentType = media.path.endsWith('.m3u8')
            ? ContentType('application', 'vnd.apple.mpegurl')
            : ContentType.binary;
        var from = 0, to = size - 1;
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range != null) {
          final match = RegExp(
            r'^bytes=([0-9]{0,12})-([0-9]{0,12})$',
          ).firstMatch(range);
          final first = int.tryParse(match?.group(1) ?? '');
          final last = int.tryParse(match?.group(2) ?? '');
          if (match == null ||
              (first == null && (last == null || last <= 0)) ||
              (first != null &&
                  (first >= size || (last != null && last < first)))) {
            response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */$size',
            );
            return;
          }
          from = first ?? max(0, size - last!);
          to = first == null ? size - 1 : min(last ?? size - 1, size - 1);
          response.statusCode = HttpStatus.partialContent;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $from-$to/$size',
          );
        }
        response.contentLength = to - from + 1;
        if (request.method == 'GET') {
          await response.addStream(media.openRead(from, to + 1));
        }
      } on Object {
        // A seek or session change can close the reader mid-transfer.
      } finally {
        try {
          await response.close();
        } on Object {
          /* already closed */
        }
      }
    });
    return session;
  }

  Future<void> close() async {
    await _server.close(force: true);
  }
}
