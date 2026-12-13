import 'dart:convert';
import 'dart:io';

import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

/// Official upstream discovery only. Release payloads cannot authorize code.
class UpstreamEngineRelease {
  UpstreamEngineRelease({this.timeout = const Duration(seconds: 10)});

  final Duration timeout;
  static final uri = Uri.https(
    'api.github.com',
    '/repos/yt-dlp/yt-dlp/releases/latest',
  );
  static const maxBytes = 512 * 1024;

  Future<String> latest() async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      return await _read(client).timeout(timeout);
    } on FormatException {
      throw const RuntimeException('update_response_invalid');
    } on Exception {
      throw const RuntimeException('update_check_failed');
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _read(HttpClient client) async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/vnd.github+json',
    );
    request.headers.set(HttpHeaders.userAgentHeader, 'TuneHub');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw const RuntimeException('update_check_failed');
    }
    if (response.contentLength > maxBytes) throw const FormatException();
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > maxBytes) throw const FormatException();
      bytes.addAll(chunk);
    }
    return parse(utf8.decode(bytes));
  }

  static String parse(String body) {
    if (body.length > maxBytes) throw const FormatException();
    final data = jsonDecode(body);
    if (data is! Map<String, dynamic> ||
        data['draft'] != false ||
        data['prerelease'] != false ||
        !isRuntimeVersion(data['tag_name'])) {
      throw const FormatException();
    }
    return data['tag_name'] as String;
  }
}
