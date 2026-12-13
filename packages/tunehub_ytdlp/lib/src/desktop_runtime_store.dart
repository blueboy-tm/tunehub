import 'dart:convert';
import 'dart:io';

import 'bundled_runtime.dart';
import 'runtime_inventory.dart';

typedef RuntimeSelection = ({BundledRuntime runtime, bool recovered});
typedef _Installed = ({String? id, BundledRuntime? runtime, bool recovered});
typedef _Activation = ({String? active, String? previous});

/// Uses immutable directories and a rename to an unused journal filename for
/// publication, including on Windows. The journal and OS lease share one root
/// in application support, outside the installed application.
class DesktopRuntimeStore {
  DesktopRuntimeStore({
    required this.directory,
    required this.catalog,
    Future<BundledRuntime> Function()? loadBundled,
  }) : _loadBundled = loadBundled ?? BundledRuntime.load;

  final Directory directory;
  final RuntimeCatalog catalog;
  final Future<BundledRuntime> Function() _loadBundled;
  BundledRuntime? _bundled;

  Future<BundledRuntime> bundled() async => _bundled ??= await _loadBundled();

  // POSIX file locks are process-scoped. All production users also share one
  // store on the main Dart isolate, where this gate covers asynchronous work.
  static bool _busy = false;
  static final _journalName = RegExp(r'^activation-(\d{12})\.json$');
  static final _installationName = RegExp(
    r'^([a-f0-9]{64})-([a-zA-Z0-9_-]{1,40})$',
  );
  static final _stagingName = RegExp(r'^\.stage-[a-zA-Z0-9_-]{1,40}$');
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

  Future<T> use<T>(Future<T> Function(RuntimeSelection) run) async {
    var started = false;
    try {
      return await _exclusive(() async {
        final selection = await _select(await _records());
        started = true;
        return run(selection);
      });
    } on RuntimeException catch (failure) {
      if (started ||
          (failure.code != 'runtime_io_failed' &&
              failure.code != 'runtime_store_invalid')) {
        rethrow;
      }
      // An inaccessible managed store cannot change the installed app bundle.
      return run((runtime: await bundled(), recovered: true));
    }
  }

  Future<RuntimeSelection> inspect() => use((selection) async => selection);

  Future<List<({int generation, String path})>> _records() async {
    final records = <({int generation, String path})>[];
    await for (final entity in directory.list(followLinks: false)) {
      final name =
          entity.uri.pathSegments.where((part) => part.isNotEmpty).last;
      final match = _journalName.firstMatch(name);
      if (match != null) {
        records.add((generation: int.parse(match[1]!), path: entity.path));
      }
    }
    return records..sort((a, b) => b.generation.compareTo(a.generation));
  }

  Future<_Activation?> _read(String path) async {
    final file = File(path);
    if (await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() > 512)
      return null;
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is! Map<String, dynamic> ||
          data['schema'] != 1 ||
          !data.containsKey('active') ||
          !data.containsKey('previous'))
        return null;
      final active = data['active'];
      final previous = data['previous'];
      bool valid(Object? value) =>
          value == null || value is String && _installationName.hasMatch(value);
      if (!valid(active) || !valid(previous)) return null;
      return (active: active as String?, previous: previous as String?);
    } on FormatException {
      return null;
    }
  }

  Future<BundledRuntime> _verify(
    Directory root,
    ApprovedRuntime approval,
  ) async {
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const RuntimeException('runtime_missing');
    }
    final runtime = await BundledRuntime.load(
      directory: root,
      expectedManifestDigest: approval.manifestDigest,
    );
    if (runtime.manifestTarget != approval.target ||
        runtime.versions != approval.versions) {
      throw const RuntimeException('runtime_incompatible');
    }
    return runtime;
  }

  Future<BundledRuntime?> _installed(String id) async {
    final digest = _installationName.firstMatch(id)?[1];
    final approval = catalog.approved[digest];
    if (approval == null) return null;
    try {
      return await _verify(Directory(_path(id)), approval);
    } on RuntimeException {
      return null;
    }
  }

  Future<_Installed> _current(
    List<({int generation, String path})> records,
  ) async {
    var recovered = false;
    for (final record in records) {
      final activation = await _read(record.path);
      if (activation == null) {
        recovered = true;
        continue;
      }
      final active = activation.active;
      if (active == null)
        return (id: null, runtime: null, recovered: recovered);
      final selected = await _installed(active);
      if (selected != null)
        return (id: active, runtime: selected, recovered: recovered);
      final previous = activation.previous;
      final fallback = previous == null ? null : await _installed(previous);
      return (
        id: fallback == null ? null : previous,
        runtime: fallback,
        recovered: true,
      );
    }
    return (id: null, runtime: null, recovered: recovered);
  }

  Future<RuntimeSelection> _select(
    List<({int generation, String path})> records,
  ) async {
    final current = await _current(records);
    return (
      runtime: current.runtime ?? await bundled(),
      recovered: current.recovered,
    );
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
    List<({int generation, String path})> records,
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
    await record.writeAsString(
      jsonEncode({
        'schema': 1,
        'active': state.active,
        'previous': state.previous,
      }),
      flush: true,
    );
    await record.rename(_path('activation-$generation.json'));
    // Publication already succeeded. Failure to prune a journal is harmless.
    for (final entry in records.skip(1)) {
      try {
        await File(entry.path).delete();
      } on FileSystemException {
        // The next successful publication can retry.
      }
    }
  }

  /// Import a locally prepared runtime tree approved by the installed app.
  /// The source is never run. All files are copied and reverified before
  /// publication. Existing runtime directories are immutable.
  Future<void> install(Directory source, String manifestDigest) =>
      _exclusive(() async {
        final approval = catalog.approved[manifestDigest];
        if (approval == null)
          throw const RuntimeException('runtime_manifest_untrusted');
        final runtime = await _verify(source, approval);
        final records = await _records();
        final current = await _current(records);
        if (compareRuntimeVersions(
              runtime.ytDlpVersion,
              current.runtime?.ytDlpVersion ?? catalog.desktop.ytDlp,
            ) <=
            0) {
          throw const RuntimeException('runtime_incompatible');
        }
        // Reject an import from inside our own staging tree before recovery.
        final root = await directory.resolveSymbolicLinks();
        if (runtime.directory == root ||
            runtime.directory.startsWith('$root${Platform.pathSeparator}')) {
          throw const RuntimeException('runtime_store_invalid');
        }
        await _removeStages();
        final stage = await directory.createTemp('.stage-');
        try {
          final payload =
              await Directory(
                '${stage.path}${Platform.pathSeparator}payload',
              ).create();
          final prefix =
              stage.uri.pathSegments.where((part) => part.isNotEmpty).last;
          final id = '$manifestDigest-${prefix.substring('.stage-'.length)}';
          var remaining =
              BundledRuntime.maxManagedBytes + BundledRuntime.maxManifestBytes;
          for (final name in ['manifest.json', ...runtime.files]) {
            final relative = name.replaceAll('/', Platform.pathSeparator);
            final file = File(
              '${payload.path}${Platform.pathSeparator}$relative',
            );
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
            }
          }
          await _verify(payload, approval);
          await payload.rename(_path(id));
          await _publish(stage, records, (active: id, previous: current.id));
        } finally {
          await _deleteStage(stage);
        }
      });

  Future<void> rollback() => _exclusive(() async {
    final records = await _records();
    if (records.isEmpty) return;
    final latest = await _read(records.first.path);
    final current = await _current(records);
    final previous = current.recovered ? current.id : latest?.previous;
    final verified = previous == null ? null : await _installed(previous);
    await _removeStages();
    final stage = await directory.createTemp('.stage-');
    try {
      await _publish(stage, records, (
        active: verified == null ? null : previous,
        previous: null,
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
