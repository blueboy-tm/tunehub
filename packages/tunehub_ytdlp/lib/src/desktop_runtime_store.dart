import 'dart:convert';
import 'dart:io';

import 'bundled_runtime.dart';
import 'desktop_runtime_approval.dart';
import 'runtime_inventory.dart';

typedef RuntimeSelection = ({BundledRuntime runtime, bool recovered});
typedef _Installed = ({String? id, BundledRuntime? runtime, bool recovered});
typedef _SignedProgress = ({int sequence, String ytDlp});
typedef _Activation = ({
  String? active,
  String? previous,
  _SignedProgress? signed,
});
typedef _JournalRecord = ({int generation, String path, bool signed});

/// Uses immutable directories and a rename to an unused journal filename for
/// publication, including on Windows. The journal and OS lease share one root
/// in application support, outside the installed application.
class DesktopRuntimeStore {
  DesktopRuntimeStore({
    required this.directory,
    required this.catalog,
    Future<BundledRuntime> Function()? loadBundled,
    DesktopRuntimeTrust? signedTrust,
  }) : _loadBundled = loadBundled ?? BundledRuntime.load,
       _signedTrust = signedTrust ?? DesktopRuntimeTrust.fromBuild();

  final Directory directory;
  final RuntimeCatalog catalog;
  final Future<BundledRuntime> Function() _loadBundled;
  final DesktopRuntimeTrust _signedTrust;
  BundledRuntime? _bundled;
  BundledRuntime? _verifiedRuntime;
  Future<void>? _preparing;

  Future<BundledRuntime> bundled() async => _bundled ??= await _loadBundled();
  bool get signedUpdatesEnabled => _signedTrust.canVerify;

  /// Check release authenticity and the current installation floor.
  /// Publication repeats these checks under its own exclusive lease.
  Future<SignedDesktopRuntimeApproval> checkSignedUpdate(
    List<int> approval,
    List<int> signature,
  ) async {
    if (_preparing != null) await _waitForPreparation();
    return _exclusive(() async {
      final verified = await _verifyApproval(approval, signature);
      await _planInstall(verified.versions, verified, checking: true);
      return verified;
    });
  }

  Future<SignedDesktopRuntimeApproval> _verifyApproval(
    List<int> approval,
    List<int> signature,
  ) => _signedTrust.verify(
    approval,
    signature,
    hostTarget: BundledRuntime.currentTarget(),
  );

  // POSIX file locks are process-scoped. All production users also share one
  // store on the main Dart isolate, where this gate covers asynchronous work.
  static bool _busy = false;
  // The tag distinguishes an unreadable signed commit from a legacy record.
  static final _journalName = RegExp(r'^activation-(\d{12})(-signed)?\.json$');
  static final _installationName = RegExp(
    r'^([a-f0-9]{64})-([a-zA-Z0-9_-]{1,40})$',
  );
  static final _stagingName = RegExp(r'^\.stage-[a-zA-Z0-9_-]{1,40}$');
  static const _signedPrefix = 'signed-';
  static const _approvalFilename = 'runtime-approval.json';
  static const _signatureFilename = 'runtime-approval.sig';
  static const _quarantineAttribute = 'com.apple.quarantine';
  static const _cleanupPrefix = '.managed-';
  static const _inUsePrefix = '.in-use-';
  String _path(String name) =>
      '${directory.path}${Platform.pathSeparator}$name';

  Future<T> _exclusive<T>(Future<T> Function() operation) async {
    if (_busy) throw const RuntimeException('runtime_busy');
    _busy = true;
    RandomAccessFile? lease;
    try {
      await directory.create(recursive: true);
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const RuntimeException('runtime_store_invalid');
      }
      final lock = File(_path('.lock'));
      final type = await FileSystemEntity.type(lock.path, followLinks: false);
      if (type != FileSystemEntityType.file &&
          type != FileSystemEntityType.notFound) {
        throw const RuntimeException('runtime_store_invalid');
      }
      lease = await lock.open(mode: FileMode.append);
      try {
        await lease.lock(FileLock.exclusive);
      } on FileSystemException {
        throw const RuntimeException('runtime_busy');
      }
      return await operation();
    } on FileSystemException {
      throw const RuntimeException('runtime_io_failed');
    } finally {
      try {
        await lease?.close();
      } finally {
        _busy = false;
      }
    }
  }

  /// Start local verification before playback. A concurrent extraction waits
  /// for this attempt, then takes its own normal execution lease.
  Future<void> prepare() {
    if (_preparing case final pending?) return pending;
    final pending = _withSelection<void>((_) async {}, execution: false);
    _preparing = pending;
    return pending.whenComplete(() {
      _preparing = null;
    });
  }

  Future<void> _waitForPreparation() async {
    final pending = _preparing;
    if (pending == null) return;
    try {
      await pending;
    } on RuntimeException {
      // Retry normal selection; startup failure must not poison the session.
    }
  }

  Future<T> use<T>(Future<T> Function(RuntimeSelection) run) async {
    if (_preparing != null) await _waitForPreparation();
    return _withSelection(run, execution: true);
  }

  Future<T> _withSelection<T>(
    Future<T> Function(RuntimeSelection) run, {
    required bool execution,
  }) async {
    var started = false;
    try {
      return await _exclusive(() async {
        final current = await _current(await _records(), reuseVerified: true);
        if (current.runtime == null) _verifiedRuntime = null;
        final selection = (
          runtime: current.runtime ?? await bundled(),
          recovered: current.recovered,
        );
        final id = current.id;
        final marker = execution && id != null ? await _pinExecution(id) : null;
        try {
          started = true;
          return await run(selection);
        } finally {
          if (marker != null) {
            try {
              await marker.delete();
            } on FileSystemException {
              // A leftover marker conservatively prevents pruning.
            }
          }
        }
      });
    } on RuntimeException catch (failure) {
      if (started ||
          (failure.code != 'runtime_io_failed' &&
              failure.code != 'runtime_store_invalid')) {
        rethrow;
      }
      // An inaccessible managed store cannot change the installed app bundle.
      _verifiedRuntime = null;
      return run((runtime: await bundled(), recovered: true));
    }
  }

  Future<RuntimeSelection> inspect() async {
    if (_preparing != null) await _waitForPreparation();
    return _withSelection((selection) async => selection, execution: false);
  }

  Future<File?> _pinExecution(String id) async {
    if (await FileSystemEntity.type(
          _path('$_cleanupPrefix$id'),
          followLinks: false,
        ) !=
        FileSystemEntityType.file)
      return null;
    final marker = File(_path('$_inUsePrefix$id'));
    if (await FileSystemEntity.type(marker.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      // A child from an interrupted process may still be using the runtime.
      return null;
    }
    return marker.create(exclusive: true);
  }

  Future<List<_JournalRecord>> _records() async {
    final records = <_JournalRecord>[];
    final generations = <int>{};
    await for (final entity in directory.list(followLinks: false)) {
      final name = entity.uri.pathSegments
          .where((part) => part.isNotEmpty)
          .last;
      final match = _journalName.firstMatch(name);
      if (match != null) {
        final generation = int.parse(match[1]!);
        if (!generations.add(generation)) {
          throw const RuntimeException('runtime_store_invalid');
        }
        records.add((
          generation: generation,
          path: entity.path,
          signed: match[2] != null,
        ));
      }
    }
    return records..sort((a, b) => b.generation.compareTo(a.generation));
  }

  Future<List<int>?> _readBounded(File file, int limit) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file)
      return null;
    final bytes = await file
        .openRead(0, limit + 1)
        .expand((chunk) => chunk)
        .toList();
    return bytes.length <= limit ? bytes : null;
  }

  // Keep quarantine on executable entry points when the bounded Dart copy
  // creates new files. OS policy still governs launching the resulting code.
  Future<String?> _macQuarantine(String path) async {
    final attributes = await Process.run('/usr/bin/xattr', [
      '-s',
      path,
    ], includeParentEnvironment: false);
    if (attributes.exitCode != 0) {
      throw const RuntimeException('runtime_quarantine_failed');
    }
    if (!(attributes.stdout as String)
        .split('\n')
        .contains(_quarantineAttribute)) {
      return null;
    }
    final result = await Process.run('/usr/bin/xattr', [
      '-s',
      '-px',
      _quarantineAttribute,
      path,
    ], includeParentEnvironment: false);
    final hex = (result.stdout as String).replaceAll(RegExp(r'\s+'), '');
    if (result.exitCode != 0 ||
        hex.isEmpty ||
        hex.length > 4096 ||
        hex.length.isOdd ||
        !RegExp(r'^[a-fA-F0-9]+$').hasMatch(hex)) {
      throw const RuntimeException('runtime_quarantine_failed');
    }
    return hex;
  }

  Future<_Activation?> _read(_JournalRecord record) async {
    try {
      final bytes = await _readBounded(File(record.path), 512);
      if (bytes == null) return null;
      final data = jsonDecode(utf8.decode(bytes));
      if (data is! Map<String, dynamic> ||
          data['schema'] != (record.signed ? 2 : 1) ||
          !data.containsKey('active') ||
          !data.containsKey('previous'))
        return null;
      final active = data['active'];
      final previous = data['previous'];
      final sequence = data['signed_sequence'];
      final ytDlp = data['signed_yt_dlp'];
      _SignedProgress? signed;
      if (record.signed) {
        if (sequence is! int ||
            sequence < 1 ||
            sequence > DesktopRuntimeTrust.maxSequence ||
            !isRuntimeVersion(ytDlp))
          return null;
        signed = (sequence: sequence, ytDlp: ytDlp as String);
      }
      bool valid(Object? value) =>
          value == null ||
          value is String &&
              (_installationName.hasMatch(value) ||
                  signed != null &&
                      value.startsWith(_signedPrefix) &&
                      _installationName.hasMatch(
                        value.substring(_signedPrefix.length),
                      ));
      if (!valid(active) || !valid(previous)) return null;
      return (
        active: active as String?,
        previous: previous as String?,
        signed: signed,
      );
    } on FormatException {
      return null;
    }
  }

  Future<_SignedProgress?> _signedProgress(List<_JournalRecord> records) async {
    _SignedProgress? progress;
    for (final record in records.where((record) => record.signed)) {
      final candidate = (await _read(record))?.signed;
      if (progress == null) {
        if (candidate == null) {
          // A damaged newest signed commit may have raised the floor. Selection
          // can recover from an earlier commit, but mutations must preserve it.
          throw const RuntimeException('runtime_store_invalid');
        }
        progress = candidate;
      } else if (candidate != null &&
          (candidate.sequence > progress.sequence ||
              compareRuntimeVersions(candidate.ytDlp, progress.ytDlp) > 0)) {
        throw const RuntimeException('runtime_store_invalid');
      }
    }
    return progress;
  }

  Future<BundledRuntime> _verify(
    Directory root, {
    required String manifestDigest,
    required String target,
    required RuntimeVersions versions,
    bool reuseVerified = false,
  }) async {
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const RuntimeException('runtime_missing');
    }
    final runtime = await BundledRuntime.load(
      directory: root,
      expectedManifestDigest: manifestDigest,
      previouslyVerified: reuseVerified ? _verifiedRuntime : null,
    );
    if (runtime.manifestTarget != target || runtime.versions != versions) {
      throw const RuntimeException('runtime_incompatible');
    }
    if (reuseVerified) _verifiedRuntime = runtime;
    return runtime;
  }

  Future<BundledRuntime?> _installed(
    String id,
    _SignedProgress? progress, {
    bool reuseVerified = false,
  }) async {
    final signed = id.startsWith(_signedPrefix);
    final digest = _installationName.firstMatch(
      signed ? id.substring(_signedPrefix.length) : id,
    )?[1];
    if (digest == null || _signedTrust.isDigestRevoked(digest)) return null;
    try {
      if (signed) {
        if (progress == null ||
            await FileSystemEntity.type(_path(id), followLinks: false) !=
                FileSystemEntityType.directory)
          return null;
        final root = _path(id);
        final separator = Platform.pathSeparator;
        final raw = await _readBounded(
          File('$root$separator$_approvalFilename'),
          DesktopRuntimeTrust.maxApprovalBytes,
        );
        final signature = await _readBounded(
          File('$root$separator$_signatureFilename'),
          DesktopRuntimeTrust.signatureBytes,
        );
        if (raw == null || signature == null) return null;
        final approval = await _signedTrust.verify(
          raw,
          signature,
          hostTarget: BundledRuntime.currentTarget(),
        );
        if (approval.manifestDigest != digest ||
            approval.sequence > progress.sequence ||
            compareRuntimeVersions(approval.versions.ytDlp, progress.ytDlp) >
                0 ||
            compareRuntimeVersions(
                  approval.versions.ytDlp,
                  catalog.desktop.ytDlp,
                ) <=
                0) {
          return null;
        }
        return await _verify(
          Directory('$root${separator}runtime'),
          manifestDigest: digest,
          target: approval.target,
          versions: approval.versions,
          reuseVerified: reuseVerified,
        );
      }
      final approval = catalog.approved[digest];
      if (approval == null) return null;
      return await _verify(
        Directory(_path(id)),
        manifestDigest: digest,
        target: approval.target,
        versions: approval.versions,
        reuseVerified: reuseVerified,
      );
    } on RuntimeException {
      if (reuseVerified) _verifiedRuntime = null;
      return null;
    }
  }

  Future<_Installed> _current(
    List<_JournalRecord> records, {
    bool reuseVerified = false,
  }) async {
    var recovered = false;
    for (final record in records) {
      final activation = await _read(record);
      if (activation == null) {
        recovered = true;
        continue;
      }
      final active = activation.active;
      if (active == null)
        return (id: null, runtime: null, recovered: recovered);
      final selected = await _installed(
        active,
        activation.signed,
        reuseVerified: reuseVerified,
      );
      if (selected != null)
        return (id: active, runtime: selected, recovered: recovered);
      final previous = activation.previous;
      final fallback = previous == null
          ? null
          : await _installed(
              previous,
              activation.signed,
              reuseVerified: reuseVerified,
            );
      return (
        id: fallback == null ? null : previous,
        runtime: fallback,
        recovered: true,
      );
    }
    return (id: null, runtime: null, recovered: recovered);
  }

  Future<void> _removeStages() async {
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is Directory &&
          _stagingName.hasMatch(
            entity.uri.pathSegments.where((part) => part.isNotEmpty).last,
          )) {
        await entity.delete(recursive: true);
      }
    }
  }

  Future<void> _publish(
    Directory stage,
    List<_JournalRecord> records,
    _Activation state,
  ) async {
    final generation = (records.isEmpty ? 1 : records.first.generation + 1)
        .toString()
        .padLeft(12, '0');
    if (generation.length != 12)
      throw const RuntimeException('runtime_store_invalid');
    final record = File(
      '${stage.path}${Platform.pathSeparator}activation.json',
    );
    final signed = state.signed;
    await record.writeAsString(
      jsonEncode({
        'schema': signed == null ? 1 : 2,
        'active': state.active,
        'previous': state.previous,
        if (signed != null) ...{
          'signed_sequence': signed.sequence,
          'signed_yt_dlp': signed.ytDlp,
        },
      }),
      flush: true,
    );
    final suffix = signed == null ? '' : '-signed';
    await record.rename(_path('activation-$generation$suffix.json'));
    _verifiedRuntime = null;
    // Publication already succeeded. Failure to prune a journal is harmless.
    for (final entry in records.skip(1)) {
      try {
        await File(entry.path).delete();
      } on FileSystemException {
        // The next successful publication can retry.
      }
    }
    await _pruneObsolete();
  }

  /// Called after publication, with the same lease used for child execution.
  Future<void> _pruneObsolete() async {
    try {
      final retained = <String>{};
      for (final record in await _records()) {
        final activation = await _read(record);
        if (activation == null) return;
        if (activation.active case final id?) retained.add(id);
        if (activation.previous case final id?) retained.add(id);
      }
      await for (final entity in directory.list(followLinks: false)) {
        final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (entity is! File || !name.startsWith(_cleanupPrefix)) continue;
        final id = name.substring(_cleanupPrefix.length);
        final payloadId = id.startsWith(_signedPrefix)
            ? id.substring(_signedPrefix.length)
            : id;
        if (!_installationName.hasMatch(payloadId) || retained.contains(id))
          continue;
        try {
          if (await FileSystemEntity.type(
                _path('$_inUsePrefix$id'),
                followLinks: false,
              ) !=
              FileSystemEntityType.notFound)
            continue;
          final path = _path(id);
          final type = await FileSystemEntity.type(path, followLinks: false);
          if (type == FileSystemEntityType.directory) {
            await Directory(path).delete(recursive: true);
          } else if (type != FileSystemEntityType.notFound) {
            continue;
          }
          await entity.delete();
        } on FileSystemException {
          // Leave the marker for the next successful publication.
        }
      }
    } on FileSystemException {
      // Garbage collection cannot invalidate an already published selection.
    } on RuntimeException {
      // Uncertain journal state must not authorize deletion.
    }
  }

  /// Import a locally prepared runtime tree approved by the installed app.
  /// The source is never run. All files are copied and reverified before
  /// publication. Existing runtime directories are immutable.
  Future<void> install(Directory source, String manifestDigest) =>
      _exclusive(() async {
        final approval = catalog.approved[manifestDigest];
        if (approval == null || _signedTrust.isDigestRevoked(manifestDigest))
          throw const RuntimeException('runtime_manifest_untrusted');
        await _install(
          source,
          manifestDigest: manifestDigest,
          target: approval.target,
          versions: approval.versions,
        );
      });

  /// Import an already prepared tree using a detached TuneHub release approval.
  /// The evidence stays outside the executable tree and is checked on selection.
  Future<void> installSigned(
    Directory source, {
    required List<int> approval,
    required List<int> signature,
  }) => _exclusive(() async {
    final verified = await _verifyApproval(approval, signature);
    await _install(
      source,
      manifestDigest: verified.manifestDigest,
      target: verified.target,
      versions: verified.versions,
      signed: verified,
    );
  });

  Future<
    ({
      List<_JournalRecord> records,
      _SignedProgress? progress,
      _Installed current,
    })
  >
  _planInstall(
    RuntimeVersions versions,
    SignedDesktopRuntimeApproval? signed, {
    bool checking = false,
  }) async {
    final records = await _records();
    final progress = await _signedProgress(records);
    if (signed != null && signed.sequence <= (progress?.sequence ?? 0)) {
      throw const RuntimeException('runtime_release_obsolete');
    }
    final current = await _current(records, reuseVerified: checking);
    if (compareRuntimeVersions(
              versions.ytDlp,
              current.runtime?.ytDlpVersion ?? catalog.desktop.ytDlp,
            ) <=
            0 ||
        signed != null &&
            (compareRuntimeVersions(versions.ytDlp, catalog.desktop.ytDlp) <=
                    0 ||
                progress != null &&
                    compareRuntimeVersions(versions.ytDlp, progress.ytDlp) <=
                        0)) {
      throw RuntimeException(
        checking ? 'runtime_version_obsolete' : 'runtime_incompatible',
      );
    }
    return (records: records, progress: progress, current: current);
  }

  Future<void> _install(
    Directory source, {
    required String manifestDigest,
    required String target,
    required RuntimeVersions versions,
    SignedDesktopRuntimeApproval? signed,
  }) async {
    final (:records, :progress, :current) = await _planInstall(
      versions,
      signed,
    );
    final runtime = await _verify(
      source,
      manifestDigest: manifestDigest,
      target: target,
      versions: versions,
    );
    // Reject an import from inside our own staging tree before recovery.
    final root = await directory.resolveSymbolicLinks();
    if (runtime.directory == root ||
        runtime.directory.startsWith('$root${Platform.pathSeparator}')) {
      throw const RuntimeException('runtime_store_invalid');
    }
    await _removeStages();
    final stage = await directory.createTemp('.stage-');
    try {
      final separator = Platform.pathSeparator;
      final installation = await Directory(
        '${stage.path}${separator}payload',
      ).create();
      final payload = signed == null
          ? installation
          : await Directory('${installation.path}${separator}runtime').create();
      final prefix = stage.uri.pathSegments
          .where((part) => part.isNotEmpty)
          .last;
      final layout = signed == null ? '' : _signedPrefix;
      final id = '$layout$manifestDigest-${prefix.substring('.stage-'.length)}';
      final preserveQuarantine = signed != null && Platform.isMacOS;
      final rootQuarantine = preserveQuarantine
          ? await _macQuarantine(runtime.directory)
          : null;
      var remaining =
          BundledRuntime.maxManagedBytes + BundledRuntime.maxManifestBytes;
      for (final name in ['manifest.json', ...runtime.files]) {
        final relative = name.replaceAll('/', Platform.pathSeparator);
        final file = File('${payload.path}${Platform.pathSeparator}$relative');
        await file.parent.create(recursive: true);
        final input = File(
          '${runtime.directory}${Platform.pathSeparator}$relative',
        );
        if (await FileSystemEntity.type(input.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw const RuntimeException('runtime_integrity_failed');
        }
        final output = await file.open(mode: FileMode.write);
        try {
          await for (final chunk in input.openRead(0, remaining + 1)) {
            remaining -= chunk.length;
            if (remaining < 0)
              throw const RuntimeException('runtime_size_limit');
            await output.writeFrom(chunk);
          }
          await output.flush();
        } finally {
          await output.close();
        }
        if (!Platform.isWindows &&
            (input.path == runtime.executable ||
                input.path == runtime.denoExecutable ||
                (Platform.isMacOS &&
                    (name == 'deno-arm64' || name == 'deno-x64')))) {
          final chmod = await Process.run('/bin/chmod', [
            '755',
            file.path,
          ], includeParentEnvironment: false);
          if (chmod.exitCode != 0)
            throw const RuntimeException('runtime_not_executable');
          if (preserveQuarantine) {
            final quarantine =
                await _macQuarantine(input.path) ??
                (input.parent.path == runtime.directory
                    ? null
                    : await _macQuarantine(input.parent.path)) ??
                rootQuarantine;
            if (quarantine != null) {
              final result = await Process.run('/usr/bin/xattr', [
                '-wx',
                _quarantineAttribute,
                quarantine,
                file.path,
              ], includeParentEnvironment: false);
              if (result.exitCode != 0) {
                throw const RuntimeException('runtime_quarantine_failed');
              }
            }
          }
        }
      }
      await _verify(
        payload,
        manifestDigest: manifestDigest,
        target: target,
        versions: versions,
      );
      if (signed != null) {
        await File(
          '${installation.path}$separator$_approvalFilename',
        ).writeAsBytes(signed.bytes, flush: true);
        await File(
          '${installation.path}$separator$_signatureFilename',
        ).writeAsBytes(signed.signature, flush: true);
      }
      // Record ownership before renaming the immutable payload. Old runtime
      // directories without this marker may have children from older builds.
      await File(_path('$_cleanupPrefix$id')).create(exclusive: true);
      await installation.rename(_path(id));
      await _publish(stage, records, (
        active: id,
        previous: current.id,
        signed: signed == null
            ? progress
            : (sequence: signed.sequence, ytDlp: versions.ytDlp),
      ));
    } finally {
      await _deleteStage(stage);
    }
  }

  Future<void> rollback() => _exclusive(() async {
    final records = await _records();
    if (records.isEmpty) return;
    final progress = await _signedProgress(records);
    final latest = await _read(records.first);
    final current = await _current(records);
    final previous = current.recovered ? current.id : latest?.previous;
    final verified = previous == null
        ? null
        : await _installed(previous, progress);
    await _removeStages();
    final stage = await directory.createTemp('.stage-');
    try {
      await _publish(stage, records, (
        active: verified == null ? null : previous,
        previous: null,
        signed: progress,
      ));
    } finally {
      await _deleteStage(stage);
    }
  });

  Future<void> _deleteStage(Directory stage) async {
    try {
      await stage.delete(recursive: true);
    } on FileSystemException {
      // Retry on the next maintenance operation.
    }
  }
}
