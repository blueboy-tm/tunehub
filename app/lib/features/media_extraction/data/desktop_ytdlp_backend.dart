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

  DesktopYtDlpBackend({this.runtimeDirectory,
    this.timeout = const Duration(seconds: 60), this.maxOutputBytes = 16 * 1024 * 1024});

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
      if (parts[2] != 0) throw const ExtractionException('engine_failed');
      final stderr = utf8.decode(parts[1] as List<int>, allowMalformed: true).toLowerCase();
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
