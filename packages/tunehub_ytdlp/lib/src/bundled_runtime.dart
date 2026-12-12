import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// A stable, non-sensitive runtime error code (no paths or credentials).
class RuntimeException implements Exception {
  final String code;
  const RuntimeException(this.code);
  @override
  String toString() => 'Bundled runtime unavailable ($code)';
}

/// Verified installed files. The build system validates upstream downloads;
/// these hashes detect accidental corruption of the installed bundle. They
/// are not a signature against an attacker who can replace the whole app.
class BundledRuntime {
  final String directory;
  final String executable;
  final String denoExecutable;
  final String ytDlpVersion;
  final String denoVersion;
  final String target;

  const BundledRuntime._({
    required this.directory,
    required this.executable,
    required this.denoExecutable,
    required this.ytDlpVersion,
    required this.denoVersion,
    required this.target,
  });

  /// Use a fixed executable path and a private PATH. Preserve only OS
  /// environment needed for networking, locale and temporary files.
  /// Proxy variables remain supported; future player must use same route.
  Map<String, String> childEnvironment(Map<String, String> parent) => {
    for (final entry in parent.entries)
      if (const {
        'HOME', 'TMPDIR', 'TMP', 'TEMP', 'LANG', 'LANGUAGE', 'TZ',
        'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy',
        'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY',
      }.contains(entry.key) || entry.key.startsWith('LC_'))
        entry.key: entry.value,
    'PATH': directory,
  };

  static String currentTarget() {
    if (!Platform.isLinux) {
      throw const RuntimeException('runtime_platform_not_supported');
    }
    return switch (Abi.current()) {
      Abi.linuxX64 => 'linux-x64',
      Abi.linuxArm64 => 'linux-arm64',
      _ => throw const RuntimeException('runtime_arch_not_supported'),
    };
  }

  /// Release: resolve relative to the actual app executable, never CWD or PATH.
  /// Explicit directory is for trusted developer tools and tests only.
  static Future<BundledRuntime> load({Directory? directory}) async {
    final target = currentTarget();
    final root = directory ?? Directory(
      '${File(Platform.resolvedExecutable).parent.path}/runtime',
    );
    try {
      if (!await root.exists()) {
        throw const RuntimeException('runtime_missing');
      }
      final absolute = await root.resolveSymbolicLinks();
      final manifest = File('$absolute/manifest.json');
      if (!await manifest.exists()) {
        throw const RuntimeException('runtime_missing');
      }
      if (await manifest.length() > 16384) {
        throw const RuntimeException('runtime_manifest_invalid');
      }
      final json = jsonDecode(await manifest.readAsString());
      if (json is! Map<String, dynamic> || json['schema'] != 1 ||
          json['target'] != target || json['files'] is! Map ||
          json['yt_dlp_version'] is! String || json['deno_version'] is! String) {
        throw const RuntimeException('runtime_manifest_invalid');
      }
      final hashes = json['files'] as Map;
      for (final name in ['yt-dlp', 'deno']) {
        final file = File('$absolute/$name');
        final expected = hashes[name];
        if (expected is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(expected)) {
          throw const RuntimeException('runtime_manifest_invalid');
        }
        if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file) {
          throw const RuntimeException('runtime_missing');
        }
        if (((await file.stat()).mode & 0x49) == 0) {
          throw const RuntimeException('runtime_not_executable');
        }
        final digest = await sha256.bind(file.openRead()).first;
        if (digest.toString() != expected) {
          throw const RuntimeException('runtime_integrity_failed');
        }
      }
      return BundledRuntime._(
        directory: absolute,
        executable: '$absolute/yt-dlp',
        denoExecutable: '$absolute/deno',
        ytDlpVersion: json['yt_dlp_version'] as String,
        denoVersion: json['deno_version'] as String,
        target: target,
      );
    } on FormatException {
      throw const RuntimeException('runtime_manifest_invalid');
    } on FileSystemException {
      throw const RuntimeException('runtime_io_failed');
    }
  }
}
