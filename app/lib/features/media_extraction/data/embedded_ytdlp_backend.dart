import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../application/media_extractor.dart';

/// Mobile native engine. The Android service owns its native deadline and
/// process recovery; on iOS a Dart timeout cannot cancel running Python.
/// The local gate remains held until the platform call completes.
class EmbeddedYtDlpBackend implements ExtractionBackend {
  final MethodChannel channel;
  final Duration timeout;
  bool _busy = false;

  EmbeddedYtDlpBackend({
    this.channel = const MethodChannel('dev.tunehub/media_extraction'),
    this.timeout = const Duration(seconds: 60),
  });

  static const _codes = {
    'busy', 'unsupported_source', 'cookies_not_supported', 'python_init_failed',
    'engine_failed', 'engine_initialization_failed', 'version_mismatch', 'playlist_not_supported',
    'output_limit', 'invalid_json', 'timeout',
    ...ExtractionException.providerCodes,
  };
  static const _warnings = {
    'engine_warning', 'javascript_runtime_warning', 'engine_outdated',
    'ffmpeg_missing', 'impersonation_unavailable',
  };

  @override
  Future<ExtractionPayload> extract(Uri url, {String? cookieFile}) async {
    if (!['SC', 'YM', 'Y'].any((p) => isSupportedSource(url, p)) ||
        utf8.encode(url.toString()).length > 16384) {
      throw const ExtractionException('unsupported_source');
    }
    // No cookie import or silent anonymous fallback for explicit credentials.
    if (cookieFile != null) {
      throw const ExtractionException('cookies_not_supported');
    }
    if (_busy) throw const ExtractionException('busy');
    _busy = true;
    try {
      final pending = channel.invokeMethod<Object?>('extract', {'url': url.toString()});
      // Release the local gate on native completion, not on caller timeout.
      final raw = await pending.whenComplete(() => _busy = false).timeout(timeout);
      if (raw is! String) throw const ExtractionException('invalid_json');
      if (raw.length > 16 * 1024 * 1024) {
        throw const ExtractionException('output_limit');
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw const ExtractionException('invalid_json');
      }
      if (decoded['ok'] == false) {
        final code = decoded['error'];
        throw ExtractionException(code is String && _codes.contains(code) ? code : 'engine_failed');
      }
      final info = decoded['info'];
      final warnings = decoded['warnings'];
      if (decoded['ok'] != true || info is! Map<String, dynamic> || warnings is! List) {
        throw const ExtractionException('invalid_json');
      }
      if (info['entries'] != null) throw const ExtractionException('playlist_not_supported');
      if (info['formats'] is! List) throw const ExtractionException('no_formats');
      return ExtractionPayload(info, warnings: warnings.whereType<String>().where(_warnings.contains).toList(growable: false));
    } on TimeoutException {
      throw const ExtractionException('timeout');
    } on PlatformException catch (error) {
      throw ExtractionException(_codes.contains(error.code) ? error.code : 'engine_failed');
    } on MissingPluginException {
      throw const ExtractionException('engine_failed');
    } on FormatException {
      throw const ExtractionException('invalid_json');
    }
  }
}
