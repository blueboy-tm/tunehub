import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:test/test.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

typedef _Envelope = ({List<int> bytes, List<int> signature});
typedef _Fixture = ({Directory directory, BundledRuntime runtime});

Matcher _failure(String code) => throwsA(
  isA<RuntimeException>().having((failure) => failure.code, 'code', code),
);

String _digest(List<int> bytes) => crypto.sha256.convert(bytes).toString();

Future<_Fixture> _fixture(Directory parent, String name, String version) async {
  final root = await Directory('${parent.path}/$name').create();
  final target = BundledRuntime.currentTarget();
  final executable = Platform.isMacOS
      ? 'yt-dlp/yt-dlp_macos'
      : Platform.isWindows
      ? 'yt-dlp/yt-dlp.exe'
      : 'yt-dlp';
  final deno = Platform.isMacOS
      ? (target == 'macos-arm64' ? 'deno-arm64' : 'deno-x64')
      : Platform.isWindows
      ? 'deno.exe'
      : 'deno';
  final files = <String, String>{};
  for (final name in [executable, deno]) {
    final file = File('${root.path}/$name');
    await file.parent.create(recursive: true);
    // An inert executable for the native Darwin/POSIX invocation test.
    await file.writeAsString('#!/bin/sh\necho $version\n');
    if (!Platform.isWindows) {
      expect((await Process.run('/bin/chmod', ['755', file.path])).exitCode, 0);
    }
    files[name] = _digest(await file.readAsBytes());
  }
  await File('${root.path}/manifest.json').writeAsString(
    jsonEncode({
      'schema': Platform.isLinux ? 1 : 2,
      'target': target,
      if (!Platform.isLinux) 'yt_dlp_executable': executable,
      'yt_dlp_version': version,
      'deno_version': '2.0.0',
      'ejs_version': '0.9.0',
      'files': files,
    }),
  );
  return (directory: root, runtime: await BundledRuntime.load(directory: root));
}

void main() {
  final target = BundledRuntime.currentTarget();
  final ed25519 = Ed25519();
  late SimpleKeyPair key;
  late SimpleKeyPair outsider;
  late List<int> publicKey;
  late Directory root;
  late Directory managed;
  late _Fixture bundled;
  late _Fixture first;
  late _Fixture second;
  late RuntimeCatalog catalog;

  DesktopRuntimeTrust trust({
    Iterable<String> revokedKeys = const [],
    Iterable<String> revokedDigests = const [],
    int minimumSequence = 1,
  }) => DesktopRuntimeTrust(
    publicKeys: [base64Encode(publicKey)],
    revokedKeys: revokedKeys,
    revokedDigests: revokedDigests,
    minimumSequence: minimumSequence,
  );

  DesktopRuntimeStore store({
    DesktopRuntimeTrust? policy,
    RuntimeCatalog? pins,
  }) => DesktopRuntimeStore(
    directory: managed,
    catalog: pins ?? catalog,
    signedTrust: policy ?? trust(),
    loadBundled: () async => bundled.runtime,
  );

  Future<_Envelope> envelope(
    _Fixture fixture,
    int sequence, {
    Map<String, Object> fields = const {},
    SimpleKeyPair? signer,
    String? source,
  }) async {
    final signingKey = signer ?? key;
    final keyBytes = (await signingKey.extractPublicKey()).bytes;
    final approval = <String, Object>{
      'channel': 'desktop-stable',
      'deno_version': fixture.runtime.denoVersion,
      'ejs_version': fixture.runtime.ejsVersion!,
      'key_id': _digest(keyBytes),
      'kind': 'tunehub.desktop-runtime-approval',
      'manifest_schema': Platform.isLinux ? 1 : 2,
      'manifest_sha256': fixture.runtime.manifestDigest,
      'runtime_protocol': 'desktop-cli-v1',
      'schema': 1,
      'sequence': sequence,
      'target': target,
      'yt_dlp_version': fixture.runtime.ytDlpVersion,
      ...fields,
    };
    final keys = approval.keys.toList()..sort();
    final bytes = utf8.encode(
      source ?? '${jsonEncode({for (final key in keys) key: approval[key]})}\n',
    );
    return (
      bytes: bytes,
      signature: (await ed25519.sign(bytes, keyPair: signingKey)).bytes,
    );
  }

  Future<void> install(
    DesktopRuntimeStore engine,
    _Fixture fixture,
    _Envelope envelope,
  ) => engine.installSigned(
    fixture.directory,
    approval: envelope.bytes,
    signature: envelope.signature,
  );

  setUpAll(() async {
    key = await ed25519.newKeyPair();
    outsider = await ed25519.newKeyPair();
    publicKey = (await key.extractPublicKey()).bytes;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('tunehub-signed-runtime-');
    managed = Directory('${root.path}/managed');
    bundled = await _fixture(root, 'bundle', '2026.01.01');
    first = await _fixture(root, 'first', '2026.02.01');
    second = await _fixture(root, 'second', '2026.03.01');
    catalog = RuntimeCatalog.parse(
      jsonEncode({
        'schema': 1,
        'yt_dlp_version': bundled.runtime.ytDlpVersion,
        'deno_version': '2.0.0',
        'ejs_version': '0.9.0',
        'desktop_updates': [],
        'mobile': {'python_version': '3.14.10', 'ios_jsc_adapter_version': '1.0.0'},
        'targets': {target: {}},
      }),
    );
  });

  tearDown(() => root.delete(recursive: true));

  test('startup verification is reused under an execution lease', () async {
    final engine = store();
    await install(engine, first, await envelope(first, 1));
    final warming = engine.prepare();
    final verified = await engine.use((selection) async => selection.runtime);
    await warming;
    expect(verified.ytDlpVersion, first.runtime.ytDlpVersion);
    expect(
      await engine.use((selection) async => selection.runtime),
      same(verified),
    );
    final restarted = store();
    expect((await restarted.inspect()).runtime, isNot(same(verified)));

    // Change bytes without changing the length; an observed mtime change
    // must invalidate the entire verification snapshot.
    final executable = File(verified.executable);
    final bytes = await executable.readAsBytes();
    bytes[0] ^= 1;
    await executable.writeAsBytes(bytes, flush: true);
    await executable.setLastModified(
      DateTime.now().add(const Duration(seconds: 10)),
    );
    final recovered = await engine.use((selection) async => selection);
    expect(recovered.runtime.ytDlpVersion, bundled.runtime.ytDlpVersion);
    expect(recovered.recovered, isTrue);
  });

  test('updates and rollback invalidate the session verification', () async {
    final engine = store();
    await install(engine, first, await envelope(first, 1));
    final before = (await engine.inspect()).runtime;
    await install(engine, second, await envelope(second, 2));
    final updated = (await engine.inspect()).runtime;
    expect(updated.ytDlpVersion, second.runtime.ytDlpVersion);
    expect(updated, isNot(same(before)));
    await engine.rollback();
    final rolledBack = (await engine.inspect()).runtime;
    expect(rolledBack.ytDlpVersion, first.runtime.ytDlpVersion);
    expect(rolledBack, isNot(same(before)));

    // Cached file hashes never bypass detached signature verification.
    final signature = File(
      '${Directory(rolledBack.directory).parent.path}/runtime-approval.sig',
    );
    await signature.writeAsBytes(List.filled(64, 0), flush: true);
    final recovered = await engine.use((selection) async => selection);
    expect(recovered.runtime.ytDlpVersion, bundled.runtime.ytDlpVersion);
    expect(recovered.recovered, isTrue);
  });

  test(
    'prunes owned obsolete versions while retaining recovery and execution pins',
    () async {
      final engine = store();
      await install(engine, first, await envelope(first, 1));
      final firstTree = Directory(
        (await engine.inspect()).runtime.directory,
      ).parent;
      final firstId = firstTree.uri.pathSegments
          .where((p) => p.isNotEmpty)
          .last;
      final marker = File('${managed.path}/.in-use-$firstId');
      await engine.use((_) async {
        expect(await marker.exists(), isTrue);
        await expectLater(
          install(store(), second, await envelope(second, 2)),
          _failure('runtime_busy'),
        );
      });
      expect(await marker.exists(), isFalse);
      // Simulate the pin left by a process that exited while a child was alive.
      await marker.create();
      await install(engine, second, await envelope(second, 2));
      final secondTree = Directory(
        (await engine.inspect()).runtime.directory,
      ).parent;
      final preCleanupTree = await Directory(
        '${managed.path}/signed-${second.runtime.manifestDigest}-earlier-build',
      ).create();

      final third = await _fixture(root, 'third', '2026.04.01');
      await install(engine, third, await envelope(third, 3));
      final thirdTree = Directory(
        (await engine.inspect()).runtime.directory,
      ).parent;
      final fourth = await _fixture(root, 'fourth', '2026.05.01');
      await install(engine, fourth, await envelope(fourth, 4));
      final fourthTree = Directory(
        (await engine.inspect()).runtime.directory,
      ).parent;
      expect(
        await secondTree.exists(),
        isTrue,
        reason: 'Referenced by the recovery journal',
      );
      final fifth = await _fixture(root, 'fifth', '2026.06.01');
      await install(engine, fifth, await envelope(fifth, 5));
      expect(await secondTree.exists(), isFalse);
      expect(await firstTree.exists(), isTrue);
      expect(await preCleanupTree.exists(), isTrue);
      expect(await thirdTree.exists(), isTrue);
      expect(await fourthTree.exists(), isTrue);
      await engine.rollback();
      expect(
        (await engine.inspect()).runtime.ytDlpVersion,
        fourth.runtime.ytDlpVersion,
      );
      await expectLater(
        install(engine, fifth, await envelope(fifth, 5)),
        _failure('runtime_release_obsolete'),
      );
    },
  );

  test(
    'installs a signed successor, reopens, runs under a lease and rolls back',
    () async {
      final engine = store();
      final latest = await envelope(second, 2);
      await install(engine, first, await envelope(first, 1));
      await install(engine, second, latest);
      expect(catalog.approved, isEmpty);
      final reopened = store();
      await reopened.use((selection) async {
        expect(selection.runtime.ytDlpVersion, '2026.03.01');
        if (!Platform.isWindows) {
          final child = await Process.run(
            selection.runtime.executable,
            [],
            environment: selection.runtime.childEnvironment(
              Platform.environment,
            ),
            includeParentEnvironment: false,
          );
          expect(child.exitCode, 0);
          expect((child.stdout as String).trim(), '2026.03.01');
        }
        await expectLater(reopened.rollback(), _failure('runtime_busy'));
        await expectLater(
          install(store(), second, latest),
          _failure('runtime_busy'),
        );
      });
      await reopened.rollback();
      expect((await store().inspect()).runtime.ytDlpVersion, '2026.02.01');
      await expectLater(
        install(store(), second, latest),
        _failure('runtime_release_obsolete'),
      );
      await expectLater(
        install(store(), first, await envelope(first, 3)),
        _failure('runtime_incompatible'),
      );
      await reopened.rollback();
      expect(
        (await store().inspect()).runtime.directory,
        bundled.runtime.directory,
      );
      await expectLater(
        install(store(), first, await envelope(first, 1)),
        _failure('runtime_release_obsolete'),
      );
    },
  );

  test(
    'rejects absent, wrong, unknown or tampered signatures and malformed envelopes',
    () async {
      final valid = await envelope(first, 1);
      final wrong = await envelope(second, 1);
      final unknown = await envelope(first, 1, signer: outsider);
      final changed = utf8.encode(
        utf8.decode(valid.bytes).replaceFirst('2026.02.01', '2026.02.02'),
      );
      for (final (candidate, code) in [
        ((bytes: valid.bytes, signature: <int>[]), 'runtime_approval_invalid'),
        (
          (bytes: valid.bytes, signature: wrong.signature),
          'runtime_approval_untrusted',
        ),
        (
          (bytes: changed, signature: valid.signature),
          'runtime_approval_untrusted',
        ),
        (unknown, 'runtime_approval_untrusted'),
        (
          await envelope(first, 1, fields: {'schema': 2}),
          'runtime_approval_invalid',
        ),
        (
          await envelope(first, 1, fields: {'channel': 'android-standalone'}),
          'runtime_approval_invalid',
        ),
        (await envelope(first, 0), 'runtime_approval_invalid'),
        (await envelope(first, 9007199254740992), 'runtime_approval_invalid'),
        (
          await envelope(
            first,
            1,
            source: utf8
                .decode(valid.bytes)
                .replaceFirst('"schema":1', '"schema":1,"schema":1'),
          ),
          'runtime_approval_invalid',
        ),
        (
          await envelope(first, 1, source: ' ' * 4097),
          'runtime_approval_invalid',
        ),
        (
          await envelope(first, 1, source: utf8.decode(valid.bytes).trim()),
          'runtime_approval_invalid',
        ),
        (
          await envelope(first, 1, source: '\uFEFF${utf8.decode(valid.bytes)}'),
          'runtime_approval_invalid',
        ),
      ]) {
        await expectLater(install(store(), first, candidate), _failure(code));
      }
      expect(
        (await store().inspect()).runtime.directory,
        bundled.runtime.directory,
      );
    },
  );

  test(
    'binds target, layout, protocol, manifest bytes and all component versions',
    () async {
      for (final fields in <Map<String, Object>>[
        {'target': Platform.isWindows ? 'linux-x64' : 'windows-arm64'},
        {'manifest_schema': Platform.isLinux ? 2 : 1},
        {'runtime_protocol': 'desktop-cli-v2'},
        {'deno_version': '2.1.0'},
        {'ejs_version': '0.9.1'},
        {'yt_dlp_version': '2026.02.02'},
      ]) {
        await expectLater(
          install(store(), first, await envelope(first, 1, fields: fields)),
          _failure('runtime_incompatible'),
        );
      }
      final valid = await envelope(first, 1);
      await File(
        '${first.directory.path}/manifest.json',
      ).writeAsString('\n', mode: FileMode.append);
      await expectLater(
        install(store(), first, valid),
        _failure('runtime_manifest_untrusted'),
      );
      await File(second.runtime.executable).writeAsString('tampered');
      await expectLater(
        install(store(), second, await envelope(second, 2)),
        _failure('runtime_integrity_failed'),
      );
    },
  );

  test(
    'applies desktop target rules for both architectures and macOS universal',
    () async {
      for (final platform in ['linux', 'windows', 'macos']) {
        for (final arch in ['x64', 'arm64']) {
          final host = '$platform-$arch';
          final candidate = await envelope(
            first,
            1,
            fields: {
              'target': host,
              'manifest_schema': platform == 'linux' ? 1 : 2,
            },
          );
          final verified = await trust().verify(
            candidate.bytes,
            candidate.signature,
            hostTarget: host,
          );
          expect(verified.target, host);
          await expectLater(
            trust().verify(
              candidate.bytes,
              candidate.signature,
              hostTarget: '$platform-${arch == 'x64' ? 'arm64' : 'x64'}',
            ),
            _failure('runtime_incompatible'),
          );
        }
      }
      final universal = await envelope(
        first,
        1,
        fields: {'target': 'macos-universal', 'manifest_schema': 2},
      );
      for (final host in ['macos-x64', 'macos-arm64']) {
        expect(
          (await trust().verify(
            universal.bytes,
            universal.signature,
            hostTarget: host,
          )).target,
          'macos-universal',
        );
      }
      await expectLater(
        trust().verify(
          universal.bytes,
          universal.signature,
          hostTarget: 'linux-arm64',
        ),
        _failure('runtime_incompatible'),
      );
    },
  );

  test(
    'applies current key policy, revocations and floor to install and selection',
    () async {
      final approved = await envelope(first, 1);
      await install(store(), first, approved);
      const untrusted = 'runtime_approval_untrusted';
      for (final (policy, failure) in [
        (DesktopRuntimeTrust(), untrusted),
        (trust(revokedKeys: [_digest(publicKey)]), untrusted),
        (trust(revokedDigests: [_digest(approved.bytes)]), untrusted),
        (trust(revokedDigests: [first.runtime.manifestDigest]), untrusted),
        (trust(minimumSequence: 2), 'runtime_release_obsolete'),
      ]) {
        final engine = store(policy: policy);
        final selected = await engine.inspect();
        expect(selected.runtime.directory, bundled.runtime.directory);
        expect(selected.recovered, isTrue);
        await expectLater(install(engine, first, approved), _failure(failure));
      }
      final revoked = store(policy: trust(revokedKeys: [_digest(publicKey)]));
      await revoked.rollback();
      expect(
        (await revoked.inspect()).runtime.directory,
        bundled.runtime.directory,
      );
      await expectLater(
        install(store(), first, approved),
        _failure('runtime_release_obsolete'),
      );
    },
  );

  test(
    'reverifies persisted evidence and payload before selection or rollback',
    () async {
      final engine = store();
      await install(engine, first, await envelope(first, 1));
      final previous = (await engine.inspect()).runtime;
      final latest = await envelope(second, 2);
      await install(engine, second, latest);
      final active = (await engine.inspect()).runtime;
      final approvalPath = File(
        '${Directory(active.directory).parent.path}/runtime-approval.json',
      );
      final signaturePath = File(
        '${approvalPath.parent.path}/runtime-approval.sig',
      );
      await signaturePath.delete();
      expect((await store().inspect()).runtime.directory, previous.directory);
      await signaturePath.writeAsBytes(latest.signature);
      await approvalPath.writeAsString('{}');
      expect((await store().inspect()).runtime.directory, previous.directory);
      await approvalPath.writeAsBytes(latest.bytes);
      await File(active.executable).writeAsString('tampered');
      expect((await store().inspect()).runtime.directory, previous.directory);
      await File(previous.executable).writeAsString('tampered too');
      await engine.rollback();
      expect(
        (await store().inspect()).runtime.directory,
        bundled.runtime.directory,
      );
    },
  );

  test(
    'an interrupted publication leaves the prior selection and permits a retry',
    () async {
      final engine = store();
      await install(engine, first, await envelope(first, 1));
      final latest = await envelope(second, 2);
      final stage = await Directory(
        '${managed.path}/.stage-interrupted',
      ).create();
      await File('${stage.path}/activation.json').writeAsString('{');
      final orphan = await Directory(
        '${managed.path}/signed-${second.runtime.manifestDigest}-orphan',
      ).create();
      await File(
        '${orphan.path}/runtime-approval.json',
      ).writeAsBytes(latest.bytes);
      await File(
        '${orphan.path}/runtime-approval.sig',
      ).writeAsBytes(latest.signature);
      await second.directory.rename('${orphan.path}/runtime');
      final restored = await _fixture(root, 'retry', '2026.03.01');
      expect((await store().inspect()).runtime.ytDlpVersion, '2026.02.01');
      await install(store(), restored, latest);
      expect(await stage.exists(), isFalse);
      expect((await store().inspect()).runtime.ytDlpVersion, '2026.03.01');
    },
  );

  test(
    'a damaged signed journal recovers selection and prevents floor regression',
    () async {
      await install(store(), first, await envelope(first, 1));
      final latest = await envelope(second, 2);
      await install(store(), second, latest);
      await File(
        '${managed.path}/activation-000000000002-signed.json',
      ).writeAsString('{');
      final recovered = await store().inspect();
      expect(recovered.runtime.ytDlpVersion, '2026.02.01');
      expect(recovered.recovered, isTrue);
      await expectLater(
        install(store(), second, latest),
        _failure('runtime_store_invalid'),
      );
      await expectLater(store().rollback(), _failure('runtime_store_invalid'));
    },
  );

  test(
    'legacy approvals keep working without resetting the signed floor',
    () async {
      final legacy = await _fixture(root, 'legacy', '2026.04.01');
      final pins = RuntimeCatalog.parse(
        jsonEncode({
          'schema': 1,
          'yt_dlp_version': bundled.runtime.ytDlpVersion,
          'deno_version': '2.0.0',
          'ejs_version': '0.9.0',
          'desktop_updates': [
            for (final fixture in [first, legacy])
              {
                'target': target,
                'manifest_sha256': fixture.runtime.manifestDigest,
                'yt_dlp_version': fixture.runtime.ytDlpVersion,
                'deno_version': fixture.runtime.denoVersion,
                'ejs_version': fixture.runtime.ejsVersion,
              },
          ],
          'mobile': {'python_version': '3.14.10', 'ios_jsc_adapter_version': '1.0.0'},
          'targets': {target: {}},
        }),
      );
      final engine = store(pins: pins);
      await engine.install(first.directory, first.runtime.manifestDigest);
      final signed = await envelope(second, 2);
      await install(engine, second, signed);
      await engine.rollback();
      expect(
        (await store(pins: pins).inspect()).runtime.ytDlpVersion,
        '2026.02.01',
      );
      await engine.install(legacy.directory, legacy.runtime.manifestDigest);
      await engine.rollback();
      await engine.rollback();
      expect(
        (await store(pins: pins).inspect()).runtime.directory,
        bundled.runtime.directory,
      );
      await expectLater(
        install(store(pins: pins), second, signed),
        _failure('runtime_release_obsolete'),
      );
    },
  );

  test(
    'macOS keeps inherited and per-file quarantine on signed entry points',
    () async {
      const quarantine = 'com.apple.quarantine';
      const folderMark = '0081;67891234;TuneHubFixture;';
      const fileMark = '0083;67891234;TuneHubFixture;';
      Future<void> mark(String path, String value) async {
        final result = await Process.run('/usr/bin/xattr', [
          '-w',
          quarantine,
          value,
          path,
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      Future<String> read(String path) async {
        final result = await Process.run('/usr/bin/xattr', [
          '-p',
          quarantine,
          path,
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        return (result.stdout as String).trim();
      }

      await mark(first.directory.path, folderMark);
      await mark(first.runtime.denoExecutable, fileMark);
      await install(store(), first, await envelope(first, 1));
      final runtime = (await store().inspect()).runtime;
      expect(await read(runtime.executable), folderMark);
      expect(await read(runtime.denoExecutable), fileMark);
    },
    testOn: 'mac-os',
  );
}
