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
  static const maxManifestBytes = 1024 * 1024;
  static const maxManagedBytes = 512 * 1024 * 1024;

  final String directory;
  final String executable;
  final String denoExecutable;
  final String ytDlpVersion;
  final String denoVersion;
  final String? ejsVersion;
  final String target;
  final String manifestTarget;
  final String manifestDigest;
  final List<String> files;
  final Map<String, FileStat> _fileStats;

  const BundledRuntime._({
    required this.directory,
    required this.executable,
    required this.denoExecutable,
    required this.ytDlpVersion,
    required this.denoVersion,
    required this.ejsVersion,
    required this.target,
    required this.manifestTarget,
    required this.manifestDigest,
    required this.files,
    required Map<String, FileStat> fileStats,
  }) : _fileStats = fileStats;

  /// Use a fixed executable path and a private PATH. Preserve only OS
  /// environment needed for networking, locale and temporary files.
  /// Proxy variables remain supported; future player must use same route.
  Map<String, String> childEnvironment(Map<String, String> parent) {
    const common = {
      'HOME',
      'TMPDIR',
      'TMP',
      'TEMP',
      'LANG',
      'LANGUAGE',
      'TZ',
      'http_proxy',
      'https_proxy',
      'all_proxy',
      'no_proxy',
      'HTTP_PROXY',
      'HTTPS_PROXY',
      'ALL_PROXY',
      'NO_PROXY',
    };
    const windows = {
      'SYSTEMROOT',
      'WINDIR',
      'SYSTEMDRIVE',
      'USERPROFILE',
      'HOMEDRIVE',
      'HOMEPATH',
      'APPDATA',
      'LOCALAPPDATA',
      'PROGRAMDATA',
    };
    final isWindows = target.startsWith('windows-');
    return {
      for (final entry in parent.entries)
        if (common.contains(isWindows ? entry.key.toUpperCase() : entry.key) ||
            (isWindows ? entry.key.toUpperCase() : entry.key).startsWith(
              'LC_',
            ) ||
            (isWindows && windows.contains(entry.key.toUpperCase())))
          (isWindows ? entry.key.toUpperCase() : entry.key): entry.value,
      'PATH': directory,
    };
  }

  static String currentTarget() {
    if (!Platform.isLinux && !Platform.isWindows && !Platform.isMacOS) {
      throw const RuntimeException('runtime_platform_not_supported');
    }
    return switch (Abi.current()) {
      Abi.linuxX64 => 'linux-x64',
      Abi.linuxArm64 => 'linux-arm64',
      Abi.windowsX64 => 'windows-x64',
      Abi.windowsArm64 => 'windows-arm64',
      Abi.macosArm64 => 'macos-arm64',
      Abi.macosX64 => 'macos-x64',
      _ => throw const RuntimeException('runtime_arch_not_supported'),
    };
  }

  static bool isPortableRuntimePath(String name) {
    final invalid = RegExp(r'[<>:"\\|?*\x00-\x1f]');
    final reserved = RegExp(
      r'^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9¹²³]|LPT[1-9¹²³])$',
      caseSensitive: false,
    );
    return name
        .split('/')
        .every(
          (part) =>
              part.isNotEmpty &&
              part != '.' &&
              part != '..' &&
              !part.endsWith('.') &&
              !part.endsWith(' ') &&
              !invalid.hasMatch(part) &&
              !reserved.hasMatch(part.split('.').first),
        );
  }

  // Keep verification on every load. Linux bundles contain two large binaries;
  // use the system SHA-256 implementation for those when available.
  static Future<String?> _systemDigest(File file) async {
    try {
      final result = await Process.run(
        '/usr/bin/sha256sum',
        ['--zero', '--', file.path],
        includeParentEnvironment: false,
        stdoutEncoding: null,
        stderrEncoding: null,
      );
      if (result.exitCode == 0) {
        // Read only the digest; the rest of the record is a filesystem path.
        return ascii.decode((result.stdout as List<int>).take(64).toList());
      }
    } on ProcessException {
      // Minimal installations can use the portable verifier.
    }
    return null;
  }

  static bool _sameFileStat(FileStat a, FileStat b) =>
      a.type == b.type &&
      a.size == b.size &&
      a.mode == b.mode &&
      a.modified == b.modified &&
      a.changed == b.changed;

  /// Release: resolve relative to the actual app executable, never CWD or PATH.
  /// A previously verified managed runtime may be reused only within the same
  /// session, with an unchanged manifest, file set and filesystem metadata.
  /// This detects ordinary modifications, not a local attacker able to forge
  /// metadata or replace files between verification and execution.
  /// Explicit directory is for trusted developer tools and tests only.
  static Future<BundledRuntime> load({
    Directory? directory,
    String? expectedManifestDigest,
    void Function()? checkCancelled,
    BundledRuntime? previouslyVerified,
  }) async {
    final target = currentTarget();
    final suffix = Platform.isWindows ? '.exe' : '';
    final oneFolder = Platform.isWindows || Platform.isMacOS;
    final denoName = Platform.isMacOS
        ? (target == 'macos-arm64' ? 'deno-arm64' : 'deno-x64')
        : 'deno$suffix';
    final separator = Platform.pathSeparator;
    final executableDir = File(Platform.resolvedExecutable).parent;
    final root =
        directory ??
        (Platform.isMacOS
            ? Directory(
                '${executableDir.parent.path}/Resources/tunehub-runtime',
              )
            : Directory('${executableDir.path}${separator}runtime'));
    try {
      if (!await root.exists()) {
        throw const RuntimeException('runtime_missing');
      }
      final absolute = await root.resolveSymbolicLinks();
      final manifest = File('$absolute${separator}manifest.json');
      if (await FileSystemEntity.type(manifest.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw const RuntimeException('runtime_missing');
      }
      final manifestLimit = oneFolder ? maxManifestBytes : 16384;
      final manifestBytes = await manifest
          .openRead(0, manifestLimit + 1)
          .expand((chunk) => chunk)
          .toList();
      if (manifestBytes.length > manifestLimit) {
        throw const RuntimeException('runtime_manifest_invalid');
      }
      final manifestDigest = sha256.convert(manifestBytes).toString();
      if (expectedManifestDigest != null &&
          expectedManifestDigest != manifestDigest) {
        throw const RuntimeException('runtime_manifest_untrusted');
      }
      final json = jsonDecode(utf8.decode(manifestBytes));
      if (json is! Map<String, dynamic> ||
          json['schema'] != (oneFolder ? 2 : 1) ||
          (json['target'] != target &&
              !(Platform.isMacOS && json['target'] == 'macos-universal')) ||
          json['files'] is! Map ||
          json['yt_dlp_version'] is! String ||
          json['deno_version'] is! String ||
          (json['ejs_version'] != null && json['ejs_version'] is! String)) {
        throw const RuntimeException('runtime_manifest_invalid');
      }
      final hashes = json['files'] as Map;
      final ytName = oneFolder ? json['yt_dlp_executable'] : 'yt-dlp';
      final denoNames = <String>{
        denoName,
        if (Platform.isMacOS && json['target'] == 'macos-universal') ...[
          'deno-arm64',
          'deno-x64',
        ],
      };
      if (ytName is! String ||
          !hashes.containsKey(ytName) ||
          !denoNames.every(hashes.containsKey) ||
          (Platform.isMacOS && ytName != 'yt-dlp/yt-dlp_macos') ||
          (Platform.isWindows &&
              (!ytName.startsWith('yt-dlp/') ||
                  ytName.split('/').last.toLowerCase() != 'yt-dlp.exe')) ||
          hashes.length > (Platform.isMacOS ? 4098 : 4097)) {
        throw const RuntimeException('runtime_manifest_invalid');
      }
      final names = <String>{};
      for (final entry in hashes.entries) {
        final name = entry.key;
        final expected = entry.value;
        if (name is! String ||
            expected is! String ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(expected) ||
            (oneFolder
                ? (!denoNames.contains(name) && !name.startsWith('yt-dlp/')) ||
                      !isPortableRuntimePath(name)
                : name != ytName && name != denoName) ||
            !names.add(oneFolder ? name.toLowerCase() : name)) {
          throw const RuntimeException('runtime_manifest_invalid');
        }
      }
      if (oneFolder || expectedManifestDigest != null) {
        // Reject unexpected files (including an obsolete one-file executable)
        // and links before loading any executable or dependency.
        final actual = <String>{};
        await for (final entity in Directory(
          absolute,
        ).list(recursive: true, followLinks: false)) {
          checkCancelled?.call();
          final name = entity.path
              .substring(absolute.length + 1)
              .replaceAll(separator, '/');
          if (entity is Directory) {
            if (expectedManifestDigest != null &&
                !hashes.keys.cast<String>().any(
                  (file) => file.startsWith('$name/'),
                )) {
              throw const RuntimeException('runtime_integrity_failed');
            }
            continue;
          }
          if (entity is! File) {
            throw const RuntimeException('runtime_integrity_failed');
          }
          if (name != 'manifest.json' &&
              (!hashes.containsKey(name) || !actual.add(name))) {
            throw const RuntimeException('runtime_integrity_failed');
          }
        }
        if (!actual.containsAll(hashes.keys.cast<String>())) {
          throw const RuntimeException('runtime_missing');
        }
        if (actual.length != hashes.length) {
          throw const RuntimeException('runtime_integrity_failed');
        }
      }
      var totalBytes = 0;
      final fileStats = <String, FileStat>{};
      for (final name in hashes.keys.cast<String>()) {
        checkCancelled?.call();
        final file = File(
          '$absolute$separator${name.replaceAll('/', separator)}',
        );
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw const RuntimeException('runtime_missing');
        }
        final stat = await file.stat();
        totalBytes += stat.size;
        if (expectedManifestDigest != null && totalBytes > maxManagedBytes) {
          throw const RuntimeException('runtime_size_limit');
        }
        if (!Platform.isWindows &&
            (!Platform.isMacOS || name == ytName || denoNames.contains(name)) &&
            (stat.mode & 0x49) == 0) {
          throw const RuntimeException('runtime_not_executable');
        }
        fileStats[name] = stat;
      }

      final cached = previouslyVerified;
      if (expectedManifestDigest != null &&
          checkCancelled == null &&
          cached != null &&
          cached.directory == absolute &&
          cached.manifestDigest == manifestDigest &&
          cached._fileStats.length == fileStats.length &&
          fileStats.entries.every((entry) {
            final old = cached._fileStats[entry.key];
            return old != null && _sameFileStat(old, entry.value);
          })) {
        return cached;
      }

      // A cold selection or any observed change requires all hashes again.
      for (final entry in fileStats.entries) {
        checkCancelled?.call();
        final name = entry.key;
        final stat = entry.value;
        final file = File(
          '$absolute$separator${name.replaceAll('/', separator)}',
        );
        final bytes = file
            .openRead(0, expectedManifestDigest == null ? null : stat.size + 1)
            .map((chunk) {
              checkCancelled?.call();
              return chunk;
            });
        final useSystemDigest =
            Platform.isLinux &&
            stat.size >= 8 * 1024 * 1024 &&
            expectedManifestDigest == null &&
            checkCancelled == null;
        final native = useSystemDigest ? await _systemDigest(file) : null;
        final digest = native ?? (await sha256.bind(bytes).first).toString();
        if (digest != hashes[name] ||
            await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            !_sameFileStat(stat, await file.stat())) {
          throw const RuntimeException('runtime_integrity_failed');
        }
      }
      return BundledRuntime._(
        directory: absolute,
        executable: '$absolute$separator${ytName.replaceAll('/', separator)}',
        denoExecutable: '$absolute$separator$denoName',
        ytDlpVersion: json['yt_dlp_version'] as String,
        denoVersion: json['deno_version'] as String,
        ejsVersion: json['ejs_version'] as String?,
        target: target,
        manifestTarget: json['target'] as String,
        manifestDigest: manifestDigest,
        files: List.unmodifiable(hashes.keys.cast<String>()),
        fileStats: Map.unmodifiable(fileStats),
      );
    } on FormatException {
      throw const RuntimeException('runtime_manifest_invalid');
    } on FileSystemException {
      throw const RuntimeException('runtime_io_failed');
    }
  }
}
