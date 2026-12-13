import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import 'bundled_runtime.dart';
import 'desktop_release_assets.dart';
import 'desktop_runtime_approval.dart';
import 'desktop_runtime_archive.dart';
import 'desktop_runtime_store.dart';
import 'runtime_inventory.dart';

enum DesktopDownloadPhase { downloading, verifying, installing, deferred }

typedef DesktopDownloadProgress = ({DesktopDownloadPhase phase, int bytes});

/// Owns one pending download and its isolated stage. The store alone can
/// publish executable files and activate a different engine.
class DesktopRuntimeDownloader {
  DesktopRuntimeDownloader(this.store, {DesktopReleaseAssets? assets})
    : _assets = assets ?? DesktopReleaseAssets(),
      _root = Directory('${store.directory.path}-downloads');

  final DesktopRuntimeStore store;
  final DesktopReleaseAssets _assets;
  final Directory _root;
  static bool _stageOwned = false;
  static final _stageName = RegExp(r'^\.download-[a-zA-Z0-9_-]{1,40}$');
  RandomAccessFile? _lease;
  Directory? _stage;
  SignedDesktopRuntimeApproval? _prepared;
  bool _working = false;
  bool _cancelled = false;
  bool _committing = false;
  bool _closed = false;
  void Function()? _abort;

  bool get enabled => store.signedUpdatesEnabled;

  Future<SignedDesktopRuntimeApproval?> check() async {
    if (!enabled) return null;
    if (_closed) throw const RuntimeException('runtime_download_cancelled');
    if (_working) throw const RuntimeException('runtime_download_busy');
    _working = true;
    _cancelled = false;
    try {
      return await _findOffer();
    } on RuntimeException {
      _checkCancelled();
      rethrow;
    } finally {
      _working = false;
    }
  }

  Future<SignedDesktopRuntimeApproval?> _findOffer() async {
    final target = BundledRuntime.currentTarget();
    SignedDesktopRuntimeApproval? best;
    for (final name in [target, if (Platform.isMacOS) 'macos-universal']) {
      final raw = await _assets.metadata(
        'runtime-$name.json',
        DesktopRuntimeTrust.maxApprovalBytes,
        onAbort: (abort) => _abort = abort,
      );
      _checkCancelled();
      if (raw == null) continue;
      final signature = await _assets.metadata(
        'runtime-$name.sig',
        DesktopRuntimeTrust.signatureBytes,
        onAbort: (abort) => _abort = abort,
      );
      _checkCancelled();
      if (signature == null)
        throw const RuntimeException('runtime_approval_invalid');
      try {
        final approval = await store.checkSignedUpdate(raw, signature);
        _checkCancelled();
        if (approval.target != name || approval.archive == null) {
          throw const RuntimeException('runtime_approval_invalid');
        }
        final currentBest = best;
        if (currentBest == null ||
            compareRuntimeVersions(
                  approval.versions.ytDlp,
                  currentBest.versions.ytDlp,
                ) >
                0 ||
            (approval.versions.ytDlp == currentBest.versions.ytDlp &&
                approval.sequence > currentBest.sequence)) {
          best = approval;
        }
      } on RuntimeException catch (failure) {
        if (failure.code != 'runtime_release_obsolete' &&
            failure.code != 'runtime_version_obsolete')
          rethrow;
      }
    }
    return best;
  }

  /// Returns false if extraction still owns the runtime lease. A verified
  /// stage is retained until a retry or cancellation in the same session.
  Future<bool> install(
    SignedDesktopRuntimeApproval offer, {
    required void Function(DesktopDownloadProgress) progress,
  }) async {
    if (_closed) throw const RuntimeException('runtime_download_cancelled');
    if (_working) throw const RuntimeException('runtime_download_busy');
    _working = true;
    _cancelled = false;
    var retain = false;
    try {
      final prepared = _prepared;
      if (prepared == null) {
        final verified = await store.checkSignedUpdate(
          offer.bytes,
          offer.signature,
        );
        final expected = verified.archive;
        if (expected == null)
          throw const RuntimeException('runtime_approval_invalid');
        await _beginStage();
        _checkCancelled();
        final file = File('${_stage!.path}/runtime.tar');
        final output = await file.open(mode: FileMode.write);
        var received = 0;
        try {
          progress((phase: DesktopDownloadPhase.downloading, bytes: received));
          await _assets.read(
            'runtime-${verified.target}.tar',
            limit: expected.bytes,
            exactBytes: expected.bytes,
            onAbort: (abort) => _abort = abort,
            consume: (chunk) async {
              _checkCancelled();
              await output.writeFrom(chunk);
              received += chunk.length;
              progress((
                phase: DesktopDownloadPhase.downloading,
                bytes: received,
              ));
            },
          );
        } finally {
          await output.close();
        }
        _checkCancelled();
        progress((phase: DesktopDownloadPhase.verifying, bytes: received));
        final digest = await crypto.sha256
            .bind(
              file.openRead(0, expected.bytes + 1).map((chunk) {
                _checkCancelled();
                return chunk;
              }),
            )
            .first;
        if (digest.toString() != expected.sha256) {
          throw const RuntimeException('runtime_archive_untrusted');
        }
        final tree = await Directory('${_stage!.path}/runtime').create();
        await unpackDesktopRuntime(
          file,
          tree,
          verified,
          checkCancelled: _checkCancelled,
        );
        final runtime = await BundledRuntime.load(
          directory: tree,
          expectedManifestDigest: verified.manifestDigest,
          checkCancelled: _checkCancelled,
        );
        if (runtime.manifestTarget != verified.target ||
            runtime.versions != verified.versions) {
          throw const RuntimeException('runtime_incompatible');
        }
        if (Platform.isMacOS) {
          final seconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          final result = await Process.run('/usr/bin/xattr', [
            '-w',
            'com.apple.quarantine',
            '0081;${seconds.toRadixString(16)};TuneHub;',
            tree.path,
          ], includeParentEnvironment: false);
          if (result.exitCode != 0)
            throw const RuntimeException('runtime_quarantine_failed');
        }
        await file.delete();
        _prepared = verified;
      } else if (prepared.sequence != offer.sequence ||
          prepared.target != offer.target ||
          prepared.manifestDigest != offer.manifestDigest ||
          prepared.archive != offer.archive) {
        retain = true;
        throw const RuntimeException('runtime_download_busy');
      }

      _checkCancelled();
      final verified = _prepared!;
      _committing = true;
      progress((
        phase: DesktopDownloadPhase.installing,
        bytes: verified.archive!.bytes,
      ));
      try {
        await store.installSigned(
          Directory('${_stage!.path}/runtime'),
          approval: verified.bytes,
          signature: verified.signature,
        );
      } on RuntimeException catch (failure) {
        if (failure.code != 'runtime_busy') rethrow;
        retain = true;
        _committing = false;
        progress((
          phase: DesktopDownloadPhase.deferred,
          bytes: verified.archive!.bytes,
        ));
        return false;
      }
      return true;
    } on FileSystemException {
      _checkCancelled();
      throw const RuntimeException('runtime_download_io');
    } on ProcessException {
      _checkCancelled();
      throw const RuntimeException('runtime_download_io');
    } on RuntimeException {
      _checkCancelled();
      rethrow;
    } finally {
      try {
        if (!retain || _cancelled || _closed) await _discardStage();
      } finally {
        _committing = false;
        _working = false;
      }
    }
  }

  Future<void> cancel() async {
    if (_committing) return;
    _cancelled = true;
    _abort?.call();
    if (_working) return;
    _working = true;
    try {
      await _discardStage();
    } finally {
      _working = false;
    }
  }

  Future<void> close() async {
    _closed = true;
    await cancel();
  }

  void _checkCancelled() {
    if (_cancelled) throw const RuntimeException('runtime_download_cancelled');
  }

  Future<void> _beginStage() async {
    if (_stageOwned) throw const RuntimeException('runtime_download_busy');
    _stageOwned = true;
    try {
      await _root.create(recursive: true);
      if (await FileSystemEntity.type(_root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const RuntimeException('runtime_download_io');
      }
      final lock = File('${_root.path}/.lock');
      final type = await FileSystemEntity.type(lock.path, followLinks: false);
      if (type != FileSystemEntityType.file &&
          type != FileSystemEntityType.notFound) {
        throw const RuntimeException('runtime_download_io');
      }
      final lease = await lock.open(mode: FileMode.append);
      try {
        await lease.lock(FileLock.exclusive);
      } on FileSystemException {
        await lease.close();
        throw const RuntimeException('runtime_download_busy');
      }
      _lease = lease;
      await for (final entity in _root.list(followLinks: false)) {
        final name = entity.uri.pathSegments
            .where((segment) => segment.isNotEmpty)
            .last;
        if (entity is Directory && _stageName.hasMatch(name)) {
          await entity.delete(recursive: true);
        }
      }
      _stage = await _root.createTemp('.download-');
    } finally {
      if (_lease == null) _stageOwned = false;
    }
  }

  Future<void> _discardStage() async {
    final lease = _lease;
    if (lease == null) return;
    try {
      await _stage?.delete(recursive: true);
    } on FileSystemException {
      // The next worker prunes abandoned stages under the download lease.
    } finally {
      _stage = null;
      _prepared = null;
      _lease = null;
      try {
        await lease.close();
      } on FileSystemException {
        // A completed publication is independent of download cleanup.
      } finally {
        _stageOwned = false;
      }
    }
  }
}
