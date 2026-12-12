import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

import '../application/media_extractor.dart';

/// Desktop bundled runtime adapter. Never resolves a tool using the system PATH.
/// Does not download executables or update itself.
class DesktopYtDlpBackend implements ExtractionBackend {
  final Directory? runtimeDirectory;
  late final Future<BundledRuntime> _runtime = BundledRuntime.load(
    directory: runtimeDirectory,
  );
  final Duration timeout;
  final int maxOutputBytes;
  // Optional developer diagnostics: fixed categories only, never raw stderr.
  final void Function(int exitCode, List<String> categories)? diagnostic;

  DesktopYtDlpBackend({this.runtimeDirectory,
    this.timeout = const Duration(seconds: 60), this.maxOutputBytes = 16 * 1024 * 1024,
    this.diagnostic});

  Future<BundledRuntime> runtimeInfo() async {
    try {
      return await _runtime;
    } on RuntimeException catch (error) {
      throw ExtractionException(error.code);
    }
  }

  List<String> arguments(Uri url, {required String denoPath, String? cookieFile}) => [
    '--ignore-config', '--no-plugin-dirs', '--no-remote-components',
    '--no-update', '--no-playlist', '--playlist-end', '1',
    '--skip-download', '--dump-single-json', '--no-progress',
    '--encoding', 'utf-8',
    '--socket-timeout', '15', '--retries', '1', '--extractor-retries', '1',
    '--no-cache-dir',
    '--no-js-runtimes', '--js-runtimes', 'deno:$denoPath',
    if (cookieFile != null) ...['--cookies', cookieFile],
    '--', url.toString(),
  ];

  @override
  Future<ExtractionPayload> extract(Uri url, {String? cookieFile}) async {
    final runtime = await runtimeInfo();
    if (cookieFile != null && !await File(cookieFile).exists()) {
      throw const ExtractionException('cookie_file_missing');
    }
    final Process process;
    try {
      process = await Process.start(
        runtime.executable,
        arguments(url, denoPath: runtime.denoExecutable,
          cookieFile: cookieFile == null ? null : File(cookieFile).absolute.path),
        runInShell: false,
        workingDirectory: runtime.directory,
        environment: runtime.childEnvironment(Platform.environment),
        includeParentEnvironment: false,
      );
    } on ProcessException {
      throw const ExtractionException('engine_start_failed');
    }
    unawaited(process.stdin.close().then<void>((_) {}, onError: (Object _) {}));
    Future<List<int>> collect(Stream<List<int>> stream, int limit) async {
      final output = <int>[];
      await for (final chunk in stream) {
        if (output.length + chunk.length > limit) {
          process.kill();
          throw const ExtractionException('output_limit');
        }
        output.addAll(chunk);
      }
      return output;
    }
    try {
      // Drain both pipes concurrently. Never include raw stderr in exceptions
      // or diagnostics: it can contain signed URLs, cookies or local paths.
      final parts = await Future.wait<Object>([
        collect(process.stdout, maxOutputBytes),
        collect(process.stderr, 1024 * 1024),
        process.exitCode,
      ], eagerError: true).timeout(timeout, onTimeout: () {
        process.kill();
        throw const ExtractionException('timeout');
      });
      final code = parts[2] as int;
      final stderr = utf8.decode(parts[1] as List<int>, allowMalformed: true).toLowerCase();
      if (diagnostic != null) {
        final categories = <String>[
          if (stderr.contains('ffmpeg') && (stderr.contains('not found') ||
              stderr.contains('not installed'))) 'ffmpeg_missing',
          if (stderr.contains('http error 429') || stderr.contains('too many requests')) 'http_429',
          if (stderr.contains('http error 403') || stderr.contains('403 forbidden')) 'http_403',
          if (stderr.contains('http error 5') || stderr.contains('server error')) 'http_5xx',
          if (stderr.contains('sign in') || stderr.contains('confirm you') ||
              stderr.contains('not a bot')) 'authentication_or_challenge',
          if (stderr.contains('timed out') || stderr.contains('timeout')) 'network_timeout',
          if (stderr.contains('connection reset') || stderr.contains('connection refused') ||
              stderr.contains('network is unreachable') || stderr.contains('unable to download')) 'network_or_download',
          if (stderr.contains('certificate verify failed') || stderr.contains('sslerror') ||
              stderr.contains('tls handshake')) 'tls',
          if (stderr.contains('operation not permitted') || stderr.contains('permission denied') ||
              stderr.contains('sandbox')) 'permission_or_sandbox',
          if (stderr.contains('javascript runtime') || stderr.contains('challenge solving failed') ||
              stderr.contains('challenge solver') || stderr.contains('deno: error')) 'javascript',
          if (stderr.contains('requested format is not available') ||
              stderr.contains('no video formats') || stderr.contains('no formats')) 'no_formats',
          if (stderr.contains('video unavailable') || stderr.contains('not available in your country')) 'media_unavailable',
          if (stderr.contains('warning:')) 'warning_present',
          if (stderr.contains('error:')) 'error_present',
        ];
        diagnostic!(code, List.unmodifiable(categories));
      }
      if (code != 0) throw const ExtractionException('engine_failed');
      final warnings = <String>[
        if (stderr.contains('warning:')) 'engine_warning',
        if (stderr.contains('javascript runtime')) 'javascript_runtime_warning',
        if (stderr.contains('older than 90 days')) 'engine_outdated',
      ];
      final decoded = jsonDecode(utf8.decode(parts[0] as List<int>));
      if (decoded is! Map<String, dynamic>) throw const ExtractionException('invalid_json');
      return ExtractionPayload(decoded, warnings: warnings);
    } on FormatException {
      throw const ExtractionException('invalid_json');
    } finally {
      process.kill();
    }
  }
}
