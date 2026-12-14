import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/desktop_ytdlp_backend.dart';

// SHA-256 of the empty file, so no real executable is needed for integrity tests.
const emptyHash = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

void main() {
  group('bundled desktop runtime', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('tunehub-runtime-');
    });
    tearDown(() async => root.delete(recursive: true));

    final oneFolder = Platform.isWindows || Platform.isMacOS;
    final ytName = Platform.isWindows ? 'yt-dlp/official/yt-dlp.exe'
        : Platform.isMacOS ? 'yt-dlp/yt-dlp_macos' : 'yt-dlp';
    final denoName = Platform.isWindows ? 'deno.exe' : Platform.isMacOS
        ? (BundledRuntime.currentTarget() == 'macos-arm64' ? 'deno-arm64' : 'deno-x64')
        : 'deno';
    final dependency = Platform.isMacOS ? 'yt-dlp/_internal/certifi/cacert.pem'
        : 'yt-dlp/official/_internal/python.dll';

    Future<void> fixture({String? target}) async {
      final names = {ytName, denoName, if (oneFolder) dependency,
        if (target == 'macos-universal') ...['deno-arm64', 'deno-x64']};
      for (final name in names) {
        final file = await File('${root.path}/$name').create(recursive: true);
        if (!Platform.isWindows) {
          final result = await Process.run('/bin/chmod', [name == dependency ? '644' : '755', file.path]);
          expect(result.exitCode, 0);
        }
      }
      await File('${root.path}/manifest.json').writeAsString(jsonEncode({
        'schema': oneFolder ? 2 : 1,
        if (oneFolder) 'yt_dlp_executable': ytName,
        'target': target ?? BundledRuntime.currentTarget(),
        'yt_dlp_version': 'fixture',
        'deno_version': 'fixture',
        'files': {for (final name in names) name: emptyHash},
      }));
    }

    test('missing bundle fails closed, never starts a system executable', () async {
      final backend = DesktopYtDlpBackend(runtimeDirectory: root);
      await expectLater(
        backend.extract(Uri.parse('https://soundcloud.com/a/b')),
        throwsA(isA<ExtractionException>().having((e) => e.code, 'code', 'runtime_missing')),
      );
    });

    test('resolves absolute files and filters inherited runtime environment', () async {
      await fixture();
      final runtime = await BundledRuntime.load(directory: root);
      expect(runtime.executable, '${await root.resolveSymbolicLinks()}${Platform.pathSeparator}${ytName.replaceAll('/', Platform.pathSeparator)}');
      expect(runtime.denoVersion, 'fixture');
      expect(runtime.childEnvironment({
        'PATH': '/usr/bin', 'PYTHONPATH': '/untrusted', 'LD_PRELOAD': 'bad',
        'https_proxy': 'http://localhost:8080', 'LANG': 'C.UTF-8',
      }), {
        'PATH': runtime.directory,
        (Platform.isWindows ? 'HTTPS_PROXY' : 'https_proxy'): 'http://localhost:8080',
        'LANG': 'C.UTF-8',
      });
    });

    test('Windows environment is case insensitive and keeps OS essentials', () async {
      await fixture();
      final runtime = await BundledRuntime.load(directory: root);
      expect(runtime.childEnvironment({
        'Path': r'C:\untrusted',
        'SystemRoot': r'C:\Windows',
        'UserProfile': r'C:\Users\Example',
        'Temp': r'C:\Temp',
        'https_proxy': 'http://localhost:8080',
        'PYTHONHOME': 'untrusted',
        'DENO_DIR': 'untrusted',
      }), {
        'PATH': runtime.directory,
        'SYSTEMROOT': r'C:\Windows',
        'USERPROFILE': r'C:\Users\Example',
        'TEMP': r'C:\Temp',
        'HTTPS_PROXY': 'http://localhost:8080',
      });
    }, skip: !Platform.isWindows);

    test('large Linux executable fails verification after tampering', () async {
      await fixture();
      final file = await File('${root.path}/$denoName').open(mode: FileMode.write);
      await file.truncate(8 * 1024 * 1024);
      await file.close();
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    }, skip: !Platform.isLinux);

    test('tampered executable fails integrity check', () async {
      await fixture();
      await File('${root.path}/$denoName').writeAsString('changed');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    });

    test('One-folder rejects tampered dependency', () async {
      await fixture();
      await File('${root.path}/$dependency')
          .writeAsString('changed');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    }, skip: !oneFolder);

    test('One-folder rejects unlisted dependency', () async {
      await fixture();
      await File('${root.path}/yt-dlp/extra.dll').create();
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    }, skip: !oneFolder);

    test('One-folder rejects traversal in manifest', () async {
      await fixture();
      final manifest = File('${root.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      (json['files'] as Map)['yt-dlp/../evil.dll'] = emptyHash;
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_manifest_invalid')));
    }, skip: !oneFolder);

    test('macOS universal selects native Deno and validates both engines', () async {
      await fixture(target: 'macos-universal');
      final runtime = await BundledRuntime.load(directory: root);
      expect(runtime.denoExecutable, endsWith('/$denoName'));
      expect(runtime.target, BundledRuntime.currentTarget());
      final other = denoName == 'deno-arm64' ? 'deno-x64' : 'deno-arm64';
      await File('${root.path}/$other').writeAsString('tampered');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    }, skip: !Platform.isMacOS);

    test('macOS non-executable helper rejected', () async {
      await fixture();
      final result = await Process.run('/bin/chmod', ['644', '${root.path}/$denoName']);
      expect(result.exitCode, 0);
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_not_executable')));
    }, skip: !Platform.isMacOS);

    test('wrong architecture rejected', () async {
      await fixture(target: 'linux-other');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_manifest_invalid')));
    });
  }, skip: !Platform.isLinux && !Platform.isWindows && !Platform.isMacOS);
}
