import 'dart:convert';
import 'dart:io';
import 'dart:math';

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
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final session = LocalPlaybackHttpSession._(
      server,
      Uri.http('127.0.0.1:${server.port}', path),
    );
    server.listen((request) async {
      final response = request.response;
      try {
        if (request.uri.path != path ||
            request.uri.hasQuery ||
            (request.method != 'GET' && request.method != 'HEAD')) {
          response.statusCode = HttpStatus.notFound;
          return;
        }
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        response.headers.contentType = ContentType.binary;
        var from = 0, to = length - 1;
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
                  (first >= length || (last != null && last < first)))) {
            response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */$length',
            );
            return;
          }
          from = first ?? max(0, length - last!);
          to = first == null ? length - 1 : min(last ?? length - 1, length - 1);
          response.statusCode = HttpStatus.partialContent;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $from-$to/$length',
          );
        }
        response.contentLength = to - from + 1;
        if (request.method == 'GET') {
          await response.addStream(file.openRead(from, to + 1));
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
