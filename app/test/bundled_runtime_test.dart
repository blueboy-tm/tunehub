import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/desktop_ytdlp_backend.dart';

// SHA-256 of the empty file, so no real executable is needed for integrity tests.
const emptyHash = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

void main() {
  group('bundled Linux runtime', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('tunehub-runtime-');
    });
    tearDown(() async => root.delete(recursive: true));

    Future<void> fixture({String? target}) async {
      for (final name in ['yt-dlp', 'deno']) {
        final file = await File('${root.path}/$name').create();
        final result = await Process.run('/bin/chmod', ['755', file.path]);
        expect(result.exitCode, 0);
      }
      await File('${root.path}/manifest.json').writeAsString(jsonEncode({
        'schema': 1,
        'target': target ?? BundledRuntime.currentTarget(),
        'yt_dlp_version': 'fixture',
        'deno_version': 'fixture',
        'files': {'yt-dlp': emptyHash, 'deno': emptyHash},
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
      expect(runtime.executable, '${await root.resolveSymbolicLinks()}/yt-dlp');
      expect(runtime.denoVersion, 'fixture');
      expect(runtime.childEnvironment({
        'PATH': '/usr/bin', 'PYTHONPATH': '/untrusted', 'LD_PRELOAD': 'bad',
        'https_proxy': 'http://localhost:8080', 'LANG': 'C.UTF-8',
      }), {
        'PATH': runtime.directory, 'https_proxy': 'http://localhost:8080', 'LANG': 'C.UTF-8',
      });
    });

    test('tampered executable fails integrity check', () async {
      await fixture();
      await File('${root.path}/deno').writeAsString('changed');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_integrity_failed')));
    });

    test('wrong architecture rejected', () async {
      await fixture(target: 'linux-other');
      await expectLater(BundledRuntime.load(directory: root),
        throwsA(isA<RuntimeException>().having((e) => e.code, 'code', 'runtime_manifest_invalid')));
    });
  }, skip: !Platform.isLinux);
}
