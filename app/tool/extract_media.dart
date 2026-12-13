import 'dart:convert';
import 'dart:io';

import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/desktop_ytdlp_backend.dart';

Future<void> main(List<String> args) async {
  if (args.length != 4 || args[0] != '--runtime-dir') {
    stderr.writeln('Usage: dart run tool/extract_media.dart --runtime-dir <directory> <YM|Y|SC> <https-url>');
    exitCode = 64;
    return;
  }
  final backend = DesktopYtDlpBackend(runtimeDirectory: Directory(args[1]));
  final extractor = MediaExtractor(
    backend: backend,
    providerEnabled: (_) => true, policyGeneration: () => 0,
  );
  try {
    final runtime = await backend.runtimeInfo();
    final result = await extractor.extractUrl(args[3], provider: args[2]);
    // Intentionally no URLs, headers, cookies, raw data or descriptions.
    stdout.writeln(const JsonEncoder.withIndent('  ').convert({
      'runtime': {
        'target': runtime.target,
        'yt_dlp_version': runtime.ytDlpVersion,
        'deno_version': runtime.denoVersion,
        'source': 'bundled',
      },
      'id': result.id, 'title': result.title, 'warnings': result.warnings,
      'formats': [for (final f in result.formats) {
        'format_id': f.id, 'kind': f.kind.name, 'ext': f.extension,
        'resolution': f.resolution, 'protocol': f.protocol,
        'abr': f.audioBitrate, 'tbr': f.bitrate, 'fps': f.fps,
        'filesize': f.fileSize, 'expires_at': f.expiresAt?.toIso8601String(),
        'has_drm': f.hasDrm,
      }],
    }));
  } on ExtractionException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}
