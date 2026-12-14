import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_providers.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_service.dart';
import 'package:tunehub_app/features/media_extraction/data/desktop_ytdlp_backend.dart';
import 'package:tunehub_app/features/settings/data/settings_storage.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

typedef _TarEntry = ({String name, List<int> bytes, int type});

Matcher _failure(String code) => throwsA(
  isA<RuntimeException>().having((error) => error.code, 'code', code),
);

Future<String> _sha(List<int> data) async => (await Sha256().hash(
  data,
)).bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

List<int> _tar(Iterable<_TarEntry> entries) {
  final archive = BytesBuilder();
  for (final entry in entries) {
    final header = Uint8List(512);
    void field(int offset, String value) {
      final bytes = ascii.encode(value);
      header.setRange(offset, offset + bytes.length, bytes);
    }

    field(0, entry.name);
    field(100, '0000644');
    field(108, '0000000');
    field(116, '0000000');
    field(124, entry.bytes.length.toRadixString(8).padLeft(11, '0'));
    field(136, '00000000000');
    field(148, '        ');
    header[156] = entry.type;
    field(257, 'ustar\x0000');
    final checksum = header.fold<int>(0, (sum, byte) => sum + byte);
    field(148, '${checksum.toRadixString(8).padLeft(6, '0')}\x00 ');
    archive.add(header);
    archive.add(entry.bytes);
    archive.add(Uint8List((-entry.bytes.length) & 511));
  }
  archive.add(Uint8List(1024));
  return archive.takeBytes();
}

class _RuntimeFixture {
  _RuntimeFixture(this.entries, this.version);
  final List<_TarEntry> entries;
  final String version;
  List<int> get archive => _tar(entries);

  static Future<_RuntimeFixture> make(String target, String version) async {
    final mac = target.startsWith('macos-');
    final windows = target.startsWith('windows-');
    final executable = mac
        ? 'yt-dlp/yt-dlp_macos'
        : windows
        ? 'yt-dlp/yt-dlp.exe'
        : 'yt-dlp';
    final denos = [
      if (target == 'macos-universal') ...[
        'deno-arm64',
        'deno-x64',
      ] else if (mac)
        'deno-${target.substring(6)}'
      else if (windows)
        'deno.exe'
      else
        'deno',
    ];
    final output = jsonEncode({'id': version, 'formats': []});
    final files = [
      (
        name: executable,
        bytes: utf8.encode("#!/bin/sh\nprintf '%s\\n' '$output'\n"),
        type: 48,
      ),
      for (final name in denos)
        (name: name, bytes: utf8.encode('#!/bin/sh\nexit 0\n'), type: 48),
    ];
    final manifest = utf8.encode(
      jsonEncode({
        'schema': mac || windows ? 2 : 1,
        'target': target,
        if (mac || windows) 'yt_dlp_executable': executable,
        'yt_dlp_version': version,
        'deno_version': '2.0.0',
        'ejs_version': '0.9.0',
        'files': {for (final file in files) file.name: await _sha(file.bytes)},
      }),
    );
    return _RuntimeFixture([
      (name: 'manifest.json', bytes: manifest, type: 48),
      ...files,
    ], version);
  }

  Future<void> writeBundle(Directory directory) async {
    for (final entry in entries) {
      final file = File('${directory.path}/${entry.name}');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(entry.bytes);
      if (entry.name != 'manifest.json') {
        expect(
          (await Process.run('/bin/chmod', ['755', file.path])).exitCode,
          0,
        );
      }
    }
  }
}

void main() {
  group('desktop signed downloads over HTTPS', () {
    late Directory certDirectory;
    late SimpleKeyPair signingKey;
    late List<int> publicKey;
    late Directory temp;
    late HttpServer server;
    late DesktopRuntimeStore store;
    late DesktopRuntimeDownloader downloader;
    late DesktopYtDlpBackend backend;
    late _RuntimeFixture successor;
    late List<int> metadata;
    late List<int> signature;
    late List<int> payload;
    late Future<void> Function(HttpResponse)? sendPayload;
    late int requests;
    late String target;

    Future<void> sign({
      List<int>? archive,
      String? approvedTarget,
      int seq = 1,
      String? manifestDigest,
    }) async {
      payload = archive ?? successor.archive;
      final declaredTarget = approvedTarget ?? target;
      // Canonical field order.
      metadata = utf8.encode(
        '${jsonEncode({'archive_bytes': payload.length, 'archive_sha256': await _sha(payload), 'channel': 'desktop-stable', 'deno_version': '2.0.0', 'ejs_version': '0.9.0', 'key_id': await _sha(publicKey), 'kind': 'tunehub.desktop-runtime-approval', 'manifest_schema': declaredTarget.startsWith('linux') ? 1 : 2, 'manifest_sha256': manifestDigest ?? await _sha(successor.entries.first.bytes), 'runtime_protocol': 'desktop-cli-v1', 'schema': 2, 'sequence': seq, 'target': declaredTarget, 'yt_dlp_version': successor.version})}\n',
      );
      signature = (await Ed25519().sign(metadata, keyPair: signingKey)).bytes;
    }

    setUpAll(() async {
      certDirectory = await Directory.systemTemp.createTemp('tunehub-tls-');
      Future<void> openssl(List<String> args) async {
        final result = await Process.run(
          'openssl',
          args,
          workingDirectory: certDirectory.path,
        );
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await File('${certDirectory.path}/openssl.cnf').writeAsString('''
[req]
distinguished_name = subject
x509_extensions = ca
prompt = no
[subject]
CN = TuneHub Test CA
[ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost,IP:127.0.0.1
''');
      await openssl([
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-sha256',
        '-days',
        '2',
        '-config',
        'openssl.cnf',
        '-out',
        'ca.pem',
        '-keyout',
        'ca.key',
      ]);
      await openssl([
        'req',
        '-new',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-sha256',
        '-config',
        'openssl.cnf',
        '-subj',
        '/CN=localhost',
        '-out',
        'server.csr',
        '-keyout',
        'key.pem',
      ]);
      await openssl([
        'x509',
        '-req',
        '-sha256',
        '-days',
        '2',
        '-in',
        'server.csr',
        '-CA',
        'ca.pem',
        '-CAkey',
        'ca.key',
        '-CAcreateserial',
        '-extfile',
        'openssl.cnf',
        '-extensions',
        'server',
        '-out',
        'cert.pem',
      ]);
      signingKey = await Ed25519().newKeyPair();
      publicKey = (await signingKey.extractPublicKey()).bytes;
      target = BundledRuntime.currentTarget();
    });

    tearDownAll(() => certDirectory.delete(recursive: true));

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('tunehub-download-');
      final bundled = await _RuntimeFixture.make(target, '2026.01.01');
      final bundle = Directory('${temp.path}/bundle');
      await bundled.writeBundle(bundle);
      successor = await _RuntimeFixture.make(target, '2026.02.01');
      await sign();
      requests = 0;
      sendPayload = null;
      final cert = '${certDirectory.path}/cert.pem';
      final serverTls = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey('${certDirectory.path}/key.pem');
      server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverTls,
      );
      server.listen((request) async {
        final response = request.response;
        try {
          switch (request.uri.path) {
            case final path when path == '/release/runtime-$target.json':
              response.add(metadata);
            case final path when path == '/release/runtime-$target.sig':
              response.add(signature);
            case final path when path == '/release/runtime-$target.tar':
              requests++;
              final send = sendPayload;
              if (send != null) {
                await send(response);
              } else {
                response.contentLength = payload.length;
                response.add(payload);
              }
            case '/cdn/payload.tar':
              response.add(payload);
            default:
              response.statusCode = HttpStatus.notFound;
          }
          await response.close();
        } on Exception {
          // Cancellation intentionally closes the receiving socket.
        } on StateError catch (failure) {
          if (failure.message != 'Cannot add event after closing') rethrow;
          // A cancelled client can close the server sink before teardown.
        }
      });

      final catalog = RuntimeCatalog.parse(
        jsonEncode({
          'schema': 1,
          'yt_dlp_version': '2026.01.01',
          'deno_version': '2.0.0',
          'ejs_version': '0.9.0',
          'mobile': {'python_version': '3.14.10', 'ios_jsc_adapter_version': '1.0.0'},
          'desktop_updates': [],
          'targets': {target: {}},
        }),
      );
      store = DesktopRuntimeStore(
        directory: Directory('${temp.path}/store'),
        catalog: catalog,
        signedTrust: DesktopRuntimeTrust(publicKeys: [base64Encode(publicKey)]),
        loadBundled: () => BundledRuntime.load(directory: bundle),
      );
      backend = DesktopYtDlpBackend(runtimeStore: () async => store);
      downloader = DesktopRuntimeDownloader(
        store,
        assets: DesktopReleaseAssets(
          base: Uri.parse('https://localhost:${server.port}/release/'),
          redirectHosts: {'localhost': server.port},
          createClient: () => HttpClient(
            context: SecurityContext()
              ..setTrustedCertificates('${certDirectory.path}/ca.pem'),
          )..findProxy = (_) => 'DIRECT',
          idleTimeout: const Duration(seconds: 2),
          transferTimeout: const Duration(seconds: 5),
        ),
      );
    });

    tearDown(() async {
      await downloader.cancel();
      await server.close(force: true);
      await temp.delete(recursive: true);
    });

    Future<String> active() async => (await backend.runtimeInfo()).ytDlpVersion;
    Future<bool> install() async =>
        downloader.install((await downloader.check())!, progress: (_) {});

    Future<ProviderContainer> settings({
      bool? automatic,
      List<Duration> retries = const [
        Duration(milliseconds: 150),
        Duration(milliseconds: 250),
      ],
    }) async {
      final repository = LocalRepository(MemoryIdentityCacheStore());
      if (automatic != null) {
        await SettingsStorage(repository).writeEngineUpdates((
          automatic: automatic,
          interval: const Duration(hours: 12),
        ));
      }
      final discovery = Discovery(repository, MemoryIdentityCacheStore(), []);
      addTearDown(discovery.dispose);
      final scope = ProviderContainer(
        overrides: [
          discoveryProvider.overrideWithValue(discovery),
          desktopRuntimeDownloaderProvider.overrideWithValue(
            () async => downloader,
          ),
          desktopUpdateRetryDelaysProvider.overrideWithValue(retries),
          engineUpdateServiceProvider.overrideWithValue(
            EngineUpdateService(
              catalog: () async => store.catalog,
              target: target,
              readLatest: () async => '2026.04.01',
              desktop: () async => store,
            ),
          ),
        ],
      );
      addTearDown(scope.dispose);
      await scope.read(engineUpdatesProvider.future);
      return scope;
    }

    Future<DesktopEngineStatus> waitFor(
      ProviderContainer scope,
      DesktopEngineStep step,
    ) async {
      final found = Completer<DesktopEngineStatus>();
      final subscription = scope.listen(engineUpdatesProvider, (_, next) {
        final desktop = next.value?.desktop;
        if (desktop?.step == step && !found.isCompleted) {
          found.complete(desktop!);
        }
      }, fireImmediately: true);
      try {
        return await found.future.timeout(const Duration(seconds: 10));
      } finally {
        subscription.close();
      }
    }

    test(
      'downloads a verified offer, executes via the native desktop backend, and rolls back',
      () async {
        final offer = (await downloader.check())!;
        expect(offer.versions.ytDlp, successor.version);
        expect(offer.archive!.bytes, payload.length);
        expect(requests, 0);
        final events = <DesktopDownloadProgress>[];
        expect(await downloader.install(offer, progress: events.add), isTrue);
        expect(
          events.map((event) => event.phase),
          containsAllInOrder([
            DesktopDownloadPhase.downloading,
            DesktopDownloadPhase.verifying,
            DesktopDownloadPhase.installing,
          ]),
        );
        final result = await backend.extract(
          Uri.parse('https://example.invalid/offline'),
        );
        expect(result.json['id'], successor.version);
        if (Platform.isMacOS) {
          final runtime = await backend.runtimeInfo();
          final mark = await Process.run('/usr/bin/xattr', [
            '-p',
            'com.apple.quarantine',
            runtime.executable,
          ]);
          expect(mark.exitCode, 0);
          expect(mark.stdout, contains('TuneHub'));
        }
        await store.rollback();
        expect(await active(), '2026.01.01');
        expect(await downloader.check(), isNull);
        await expectLater(
          downloader.install(offer, progress: (_) {}),
          _failure('runtime_release_obsolete'),
        );
        expect(requests, 1);
      },
    );

    test(
      'rejects invalid signature and incorrect target before calling the payload route',
      () async {
        signature = List.of(signature)..[0] ^= 1;
        await expectLater(
          downloader.check(),
          _failure('runtime_approval_untrusted'),
        );
        await sign(approvedTarget: 'windows-arm64');
        await expectLater(downloader.check(), _failure('runtime_incompatible'));
        expect(requests, 0);
      },
    );

    test('rejects hash mismatch and preserves the working engine', () async {
      expect(await install(), isTrue);
      successor = await _RuntimeFixture.make(target, '2026.03.01');
      await sign(seq: 2);
      payload = List.of(payload)..[512] ^= 1;
      await expectLater(install(), _failure('runtime_archive_untrusted'));
      expect(await active(), '2026.02.01');
    });

    test(
      'rejects oversized metadata and a payload with an oversized response',
      () async {
        final valid = metadata;
        metadata = Uint8List(4097);
        await expectLater(
          downloader.check(),
          _failure('runtime_download_size'),
        );
        metadata = valid;
        payload = [...payload, 0];
        await expectLater(install(), _failure('runtime_download_size'));
        expect(await active(), '2026.01.01');
      },
    );

    test('rejects redirects outside the trusted asset origin', () async {
      sendPayload = (response) async {
        response.statusCode = HttpStatus.found;
        response.headers.set(
          HttpHeaders.locationHeader,
          'https://unapproved.invalid/private',
        );
      };
      await expectLater(install(), _failure('runtime_download_redirect'));
      expect(requests, 1);
      expect(await active(), '2026.01.01');
    });

    test(
      'Settings controller checks approval separately and activates on manual install',
      () async {
        final scope = await settings(automatic: false);
        expect(scope.read(engineUpdatesProvider).requireValue.preferences, (
          automatic: false,
          interval: const Duration(hours: 12),
        ));
        final controller = scope.read(engineUpdatesProvider.notifier);
        await controller.checkNow();
        final checked = scope.read(engineUpdatesProvider).requireValue;
        expect(checked.check?.latest, '2026.04.01');
        expect(checked.desktop?.step, DesktopEngineStep.available);
        expect(checked.desktop?.offer?.versions.ytDlp, '2026.02.01');
        expect(requests, 0);
        sendPayload = (response) async {
          response.statusCode = HttpStatus.found;
          response.headers.set(
            HttpHeaders.locationHeader,
            'https://localhost:${server.port}/cdn/payload.tar',
          );
        };
        final abandoned = await Directory(
          '${store.directory.path}-downloads/.download-abandoned',
        ).create(recursive: true);
        await controller.installDesktopUpdate();
        expect(await abandoned.exists(), isFalse);
        expect(
          scope.read(engineUpdatesProvider).requireValue.desktop?.step,
          DesktopEngineStep.installed,
        );
        expect(
          (await scope.read(engineInventoryProvider.future)).active?.ytDlp,
          '2026.02.01',
        );
        await controller.rollback();
        expect(scope.read(engineUpdatesProvider).requireValue.desktop, isNull);
      },
    );

    test(
      'automatically retries a transient fetch, then activates after extraction releases the lease',
      () async {
        final release = Completer<void>();
        Future<void>? extraction;
        sendPayload = (response) async {
          if (requests == 1) {
            response.statusCode = HttpStatus.serviceUnavailable;
            return;
          }
          final entered = Completer<void>();
          extraction = store.use((selection) async {
            expect(selection.runtime.ytDlpVersion, '2026.01.01');
            entered.complete();
            await release.future;
          });
          await entered.future;
          response.add(payload);
        };
        try {
          final scope = await settings();
          expect(
            scope
                .read(engineUpdatesProvider)
                .requireValue
                .preferences
                .automatic,
            isTrue,
          );
          // Observe the deferred retry after the transient request has already
          // retried, without ever invoking a manual update action.
          final waiting = Completer<void>();
          final subscription = scope.listen(engineUpdatesProvider, (_, next) {
            if (next.value?.desktop?.step == DesktopEngineStep.retrying &&
                next.value?.desktop?.error == 'runtime_busy' &&
                !waiting.isCompleted) {
              waiting.complete();
            }
          }, fireImmediately: true);
          try {
            await waiting.future.timeout(const Duration(seconds: 10));
          } finally {
            subscription.close();
          }
          release.complete();
          await extraction;
          await waitFor(scope, DesktopEngineStep.installed);
          final result = await backend.extract(
            Uri.parse('https://example.invalid/offline'),
          );
          expect(result.json['id'], '2026.02.01');
          expect(requests, 2);
          await scope.read(engineUpdatesProvider.notifier).rollback();
          expect(await active(), '2026.01.01');
          expect(await downloader.check(), isNull);
        } finally {
          if (!release.isCompleted) release.complete();
          await extraction;
        }
      },
    );

    test(
      'bounds transient retries and leaves the active runtime selected',
      () async {
        sendPayload = (response) async {
          response.statusCode = HttpStatus.serviceUnavailable;
        };
        final scope = await settings(
          automatic: true,
          retries: const [Duration.zero, Duration.zero],
        );
        expect(
          scope.read(engineUpdatesProvider).requireValue.preferences.interval,
          const Duration(hours: 12),
        );
        final failed = await waitFor(scope, DesktopEngineStep.failed);
        expect(failed.error, 'runtime_download_failed');
        expect(requests, 3);
        expect(await active(), '2026.01.01');
      },
    );

    test('turning off automatic updates cancels the scheduled retry', () async {
      sendPayload = (response) async {
        response.statusCode = HttpStatus.serviceUnavailable;
      };
      final scope = await settings(
        retries: const [Duration(milliseconds: 250)],
      );
      await waitFor(scope, DesktopEngineStep.retrying);
      await scope.read(engineUpdatesProvider.notifier).setPreferences((
        automatic: false,
        interval: const Duration(hours: 24),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(requests, 1);
      expect(await active(), '2026.01.01');
    });

    test(
      'integrity failures end the automatic cycle without a retry',
      () async {
        payload = List.of(payload)..[512] ^= 1;
        final scope = await settings(
          retries: const [Duration.zero, Duration.zero],
        );
        expect(
          (await waitFor(scope, DesktopEngineStep.failed)).error,
          'runtime_archive_untrusted',
        );
        expect(requests, 1);
        expect(await active(), '2026.01.01');
      },
    );

    test('a release server rate limit waits for the normal schedule', () async {
      sendPayload = (response) async {
        response.statusCode = HttpStatus.tooManyRequests;
        response.headers.set('Retry-After', '60');
      };
      final scope = await settings(
        retries: const [Duration.zero, Duration.zero],
      );
      expect(
        (await waitFor(scope, DesktopEngineStep.failed)).error,
        'runtime_download_response',
      );
      expect(requests, 1);
    });

    test(
      'manual rollback cancels an automatic transfer before it can activate',
      () async {
        expect(await install(), isTrue);
        successor = await _RuntimeFixture.make(target, '2026.03.01');
        await sign(seq: 2);
        final downloading = Completer<void>();
        final finish = Completer<void>();
        sendPayload = (response) async {
          response.add(payload.take(512).toList());
          await response.flush();
          downloading.complete();
          await finish.future;
        };
        try {
          final scope = await settings();
          await downloading.future.timeout(const Duration(seconds: 10));
          await scope.read(engineUpdatesProvider.notifier).rollback();
          expect(await active(), '2026.01.01');
          expect(
            scope.read(engineUpdatesProvider).requireValue.desktop,
            isNull,
          );
          expect(requests, 2);
        } finally {
          finish.complete();
        }
      },
    );

    test(
      'times out a stalled transfer and leaves the bundle selected',
      () async {
        final finish = Completer<void>();
        sendPayload = (response) async {
          response.add(payload.take(512).toList());
          await response.flush();
          await finish.future;
        };
        try {
          await expectLater(install(), _failure('runtime_download_timeout'));
          expect(await active(), '2026.01.01');
        } finally {
          finish.complete();
        }
      },
    );

    test(
      'cleans interrupted and cancelled downloads without touching the active runtime',
      () async {
        sendPayload = (response) async {
          response.add(payload.take(512).toList());
        };
        await expectLater(install(), _failure('runtime_download_size'));
        final offer = (await downloader.check())!;
        final sent = Completer<void>();
        final finish = Completer<void>();
        sendPayload = (response) async {
          response.add(payload.take(512).toList());
          await response.flush();
          sent.complete();
          await finish.future;
        };
        final running = downloader.install(offer, progress: (_) {});
        final failed = expectLater(
          running,
          _failure('runtime_download_cancelled'),
        );
        await sent.future;
        await downloader.cancel();
        finish.complete();
        await failed;
        expect(await active(), '2026.01.01');
        expect(
          await Directory(
            '${store.directory.path}-downloads',
          ).list().where((entry) => entry is Directory).isEmpty,
          isTrue,
        );
      },
    );

    test(
      'rejects an authenticated archive with links, unsafe paths, duplicates or extra files',
      () async {
        for (final entries in <List<_TarEntry>>[
          [
            ...successor.entries.take(1),
            (name: successor.entries[1].name, bytes: <int>[], type: 50),
            ...successor.entries.skip(2),
          ],
          [
            ...successor.entries.take(1),
            (name: '../escape', bytes: <int>[1], type: 48),
            ...successor.entries.skip(1),
          ],
          [...successor.entries.take(2), ...successor.entries.skip(1)],
          [
            ...successor.entries,
            (name: 'extra', bytes: <int>[1], type: 48),
          ],
        ]) {
          await sign(archive: _tar(entries));
          await expectLater(install(), _failure('runtime_archive_invalid'));
        }
        expect(await File('${temp.path}/escape').exists(), isFalse);
        expect(await active(), '2026.01.01');
      },
    );

    test(
      'defers installation under an extraction lease and reuses verified staging',
      () async {
        final offered = (await downloader.check())!;
        final requested = Completer<void>();
        final deliver = Completer<void>();
        sendPayload = (response) async {
          requested.complete();
          await deliver.future;
          response.add(payload);
        };
        final running = downloader.install(offered, progress: (_) {});
        await requested.future;
        final started = Completer<void>();
        final released = Completer<void>();
        final leased = store.use((selection) async {
          expect(selection.runtime.ytDlpVersion, '2026.01.01');
          started.complete();
          await released.future;
        });
        await started.future;
        deliver.complete();
        try {
          expect(await running, isFalse);
        } finally {
          released.complete();
          await leased;
        }
        expect(await active(), '2026.01.01');
        expect(await downloader.install(offered, progress: (_) {}), isTrue);
        expect(requests, 1);
        expect(await active(), successor.version);
      },
    );

    test(
      'a valid archive with edited runtime bytes fails the existing file verifier',
      () async {
        final entries = [...successor.entries];
        entries[1] = (
          name: entries[1].name,
          bytes: utf8.encode('wrong bytes'),
          type: 48,
        );
        await sign(archive: _tar(entries));
        await expectLater(install(), _failure('runtime_integrity_failed'));
        expect(await active(), '2026.01.01');
      },
    );
  }, skip: Platform.isWindows ? 'Native POSIX executable fixtures' : false);
}
