import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'bundled_runtime.dart';
import 'desktop_runtime_approval.dart';

const _invalidArchive = RuntimeException('runtime_archive_invalid');

/// Reads only the regular-file, uncompressed USTAR dialect used for releases.
Future<void> unpackDesktopRuntime(
  File archive,
  Directory destination,
  SignedDesktopRuntimeApproval approval, {
  required void Function() checkCancelled,
}) async {
  final input = await archive.open();
  final length = await input.length();
  var offset = 0;
  Future<Uint8List> read(int count) async {
    checkCancelled();
    if (offset + count > length) throw _invalidArchive;
    final bytes = await input.read(count);
    offset += bytes.length;
    if (bytes.length != count) throw _invalidArchive;
    return bytes;
  }

  try {
    if (length != approval.archive?.bytes) throw _invalidArchive;
    final manifest = _TarFile.parse(await read(512));
    if (manifest.name != 'manifest.json' ||
        manifest.size > BundledRuntime.maxManifestBytes)
      throw _invalidArchive;
    final bytes = await read(manifest.size);
    if (sha256.convert(bytes).toString() != approval.manifestDigest) {
      throw const RuntimeException('runtime_manifest_untrusted');
    }
    if (!(await read((-manifest.size) & 511)).every((byte) => byte == 0)) {
      throw _invalidArchive;
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic> ||
        decoded['target'] != approval.target ||
        decoded['files'] is! Map<String, dynamic>) {
      throw _invalidArchive;
    }
    final remaining = (decoded['files'] as Map<String, dynamic>).keys.toSet();
    if (remaining.isEmpty ||
        remaining.length > 4098 ||
        remaining.contains('manifest.json'))
      throw _invalidArchive;
    _validateNames(remaining);
    final executables = <String>{
      if (approval.target.startsWith('linux-')) 'yt-dlp',
      if (decoded['yt_dlp_executable'] case final String name) name,
      'deno',
      'deno.exe',
      'deno-arm64',
      'deno-x64',
    };
    final separator = Platform.pathSeparator;
    await File(
      '${destination.path}${separator}manifest.json',
    ).writeAsBytes(bytes);
    var total = 0;
    while (remaining.isNotEmpty) {
      final entry = _TarFile.parse(await read(512));
      total += entry.size;
      if (!remaining.remove(entry.name) ||
          total > BundledRuntime.maxManagedBytes) {
        throw _invalidArchive;
      }
      final name = entry.name.replaceAll('/', separator);
      final file = File('${destination.path}$separator$name');
      await file.parent.create(recursive: true);
      final output = await file.open(mode: FileMode.write);
      try {
        var left = entry.size;
        while (left != 0) {
          final chunk = await read(left > 65536 ? 65536 : left);
          await output.writeFrom(chunk);
          left -= chunk.length;
        }
      } finally {
        await output.close();
      }
      if (!(await read((-entry.size) & 511)).every((byte) => byte == 0)) {
        throw _invalidArchive;
      }
      if (!Platform.isWindows && executables.contains(entry.name)) {
        final result = await Process.run('/bin/chmod', [
          '755',
          file.path,
        ], includeParentEnvironment: false);
        if (result.exitCode != 0)
          throw const RuntimeException('runtime_not_executable');
      }
    }
    if (length - offset < 1024) throw _invalidArchive;
    while (offset < length) {
      final count = length - offset;
      if (!(await read(
        count > 65536 ? 65536 : count,
      )).every((byte) => byte == 0)) {
        throw _invalidArchive;
      }
    }
  } on FormatException {
    throw _invalidArchive;
  } finally {
    await input.close();
  }
}

void _validateNames(Set<String> files) {
  final paths = <String, ({String path, bool file})>{
    'manifest.json': (path: 'manifest.json', file: true),
  };
  for (final name in files) {
    if (name.length > 256 ||
        name.codeUnits.any((byte) => byte < 32 || byte > 126) ||
        !BundledRuntime.isPortableRuntimePath(name))
      throw _invalidArchive;
    final segments = name.split('/');
    var path = '';
    for (var index = 0; index < segments.length; index++) {
      path = path.isEmpty ? segments[index] : '$path/${segments[index]}';
      final key = path.toLowerCase();
      final entry = (path: path, file: index == segments.length - 1);
      final existing = paths[key];
      if (existing != null && (existing != entry || entry.file))
        throw _invalidArchive;
      paths[key] = entry;
    }
  }
}

class _TarFile {
  const _TarFile(this.name, this.size);

  static _TarFile parse(Uint8List bytes) {
    if (ascii.decode(bytes.sublist(257, 265), allowInvalid: false) !=
            'ustar\x0000' ||
        (bytes[156] != 48 && bytes[156] != 0) ||
        bytes.sublist(157, 257).any((byte) => byte != 0)) {
      throw _invalidArchive;
    }
    String field(int start, int end) {
      final data = bytes.sublist(start, end);
      final nullAt = data.indexOf(0);
      if (nullAt < 0) return ascii.decode(data);
      if (data.skip(nullAt).any((byte) => byte != 0)) throw _invalidArchive;
      return ascii.decode(data.sublist(0, nullAt));
    }

    int octal(int start, int end) {
      final data = ascii
          .decode(bytes.sublist(start, end))
          .replaceFirst(RegExp(r'[\x00 ]+$'), '')
          .trimLeft();
      if (!RegExp(r'^[0-7]+$').hasMatch(data)) throw _invalidArchive;
      return int.parse(data, radix: 8);
    }

    var checksum = 0;
    for (var index = 0; index < bytes.length; index++) {
      checksum += (index >= 148 && index < 156) ? 32 : bytes[index];
    }
    if (checksum != octal(148, 156)) throw _invalidArchive;
    final name = field(0, 100);
    final prefix = field(345, 500);
    return _TarFile(prefix.isEmpty ? name : '$prefix/$name', octal(124, 136));
  }

  final String name;
  final int size;
}
