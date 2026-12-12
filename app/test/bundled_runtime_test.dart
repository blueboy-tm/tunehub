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

    final ytName = Platform.isWindows ? 'yt-dlp/official/yt-dlp.exe' : 'yt-dlp';
    final denoName = Platform.isWindows ? 'deno.exe' : 'deno';

    Future<void> fixture({String? target}) async {
      for (final name in [ytName, denoName,
          if (Platform.isWindows) 'yt-dlp/official/_internal/python.dll']) {
        final file = await File('${root.path}/$name').create(recursive: true);
        if (!Platform.isWindows) {
          final result = await Process.run('/bin/chmod', ['755', file.path]);
          expect(result.exitCode, 0);
        }
      }
      await File('${root.path}/manifest.json').writeAsString(jsonEncode({
        'schema': Platform.isWindows ? 2 : 1,
        if (Platform.isWindows) 'yt_dlp_executable': ytName,
        'target': target ?? BundledRuntime.currentTarget(),
        'yt_dlp_version': 'fixture',
        'deno_version': 'fixture',
        'files': {ytName: emptyHash, denoName: emptyHash,
          if (Platform.isWindows) 'yt-dlp/official/_internal/python.dll': emptyHash},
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

    test('tampered executable fails integrity check', () async {
      await fixture();
      await File('${root.path}/$denoName').writeAsString('changed');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    });

    test('Windows rejects tampered dependency', () async {
      await fixture();
      await File('${root.path}/yt-dlp/official/_internal/python.dll')
          .writeAsString('changed');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    }, skip: !Platform.isWindows);

    test('Windows rejects unlisted dependency', () async {
      await fixture();
      await File('${root.path}/yt-dlp/official/_internal/extra.dll').create();
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    }, skip: !Platform.isWindows);

    test('Windows rejects traversal in manifest', () async {
      await fixture();
      final manifest = File('${root.path}/manifest.json');
      final json = jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
      (json['files'] as Map)['yt-dlp/../evil.dll'] = emptyHash;
      await manifest.writeAsString(jsonEncode(json));
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_manifest_invalid')));
    }, skip: !Platform.isWindows);

    test('wrong architecture rejected', () async {
      await fixture(target: 'linux-other');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_manifest_invalid')));
    });
  }, skip: !Platform.isLinux && !Platform.isWindows);
}
