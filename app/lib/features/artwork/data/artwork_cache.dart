import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Uses the existing disk namespace so older unscoped files are manageable.
class ArtworkCache extends CacheManager with ImageCacheManager {
  static final instance = ArtworkCache.managed(DefaultCacheManager.key);
  factory ArtworkCache.managed(
    String name, {
    FileService? transport,
    int maxFiles = 200,
  }) => ArtworkCache(
    Config(
      name,
      maxNrOfCacheObjects: maxFiles,
      fileService: _ArtworkFileService(transport),
    ),
  );

  bool Function(String)? _enabled;
  final revision = ValueNotifier<int>(0);
  final _measurements = <String, (int, int, String)>{};
  (int, int)? dimensions(String url) {
    final m = _measurements[url];
    return m == null ? null : (m.$1, m.$2);
  }

  String? fingerprint(String url) => _measurements[url]?.$3;
  int requests = 0, receivedBytes = 0;
  ArtworkCache(super.config);
  final _pending = <Future<void>>{};
  bool _clearing = false;
  bool get clearing => _clearing;
  final _decoded = <(String, String?, int, int), Object>{};

  ImageProvider image(
    String url,
    String? provider,
    int width, {
    int? height,
    bool Function(String)? enabled,
  }) {
    if (enabled != null) applyPolicy(enabled);
    // Keep one downloaded file per source URL. Decode separate bounded
    // sizes in memory without making resized copies on disk.
    final image = ResizeImage(
      CachedNetworkImageProvider(
        url,
        cacheManager: this,
        cacheKey: provider == null ? url : 'art/$provider/$url',
        headers: {'X-Local-Artwork-Provider': ?provider},
      ),
      width: width,
      height: height ?? width,
      allowUpscaling: false,
      policy: ResizeImagePolicy.fit,
    );
    final id = (url, provider, width, height ?? width);
    if (!_decoded.containsKey(id)) {
      final cache = PaintingBinding.instance.imageCache;
      if (_decoded.length >= cache.maximumSize) {
        _decoded.removeWhere((_, key) => !cache.statusForKey(key).tracked);
      }
      if (_decoded.length < cache.maximumSize) {
        image.obtainKey(ImageConfiguration.empty).then((key) {
          if (!_clearing && _decoded.length < cache.maximumSize) {
            _decoded[id] = key;
          }
        });
      }
    }
    return image;
  }

  Future<void> reject(String url, String provider) async {
    if (_clearing || _enabled?.call(provider) == false) return;
    await removeFile('art/$provider/$url');
    _measurements.remove(url);
  }

  void applyPolicy(bool Function(String) enabled) {
    _enabled = enabled;
    final service = config.fileService;
    if (service is _ArtworkFileService) service.cache = this;
  }

  @override
  Stream<FileResponse> getImageFile(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
    int? maxHeight,
    int? maxWidth,
  }) async* {
    final provider = headers?['X-Local-Artwork-Provider'];
    if (_clearing || (provider != null && _enabled?.call(provider) == false)) {
      return;
    }
    final stream = StreamController<FileResponse>();
    var detached = false;
    stream.onCancel = () => detached = true;
    // Keep draining after the widget detaches. Cache maintenance must wait
    // for the underlying cache manager write, not the widget subscription.
    Future<void> drain() async {
      try {
        await for (final event in super.getImageFile(
          url,
          key: key,
          headers: headers,
          withProgress: withProgress,
          maxHeight: maxHeight,
          maxWidth: maxWidth,
        )) {
          if (event is FileInfo &&
              event.source == FileSource.Cache &&
              !_measurements.containsKey(url) &&
              config.fileService is _ArtworkFileService) {
            if (await event.file.length() > 8 * 1024 * 1024) {
              throw StateError('Cached artwork exceeds size limit');
            }
            await _inspect(url, await event.file.readAsBytes());
          }
          if (!detached) stream.add(event);
        }
      } catch (error, stack) {
        if (!detached) stream.addError(error, stack);
      } finally {
        unawaited(stream.close());
      }
    }

    final pending = drain();
    _pending.add(pending);
    unawaited(pending.whenComplete(() => _pending.remove(pending)));
    yield* stream.stream;
  }

  Future<void> _inspect(String url, Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        final w = descriptor.width, h = descriptor.height;
        final maxVariant = url.contains('/maxresdefault.');
        if (w < 24 ||
            h < 24 ||
            w * h > 36 * 1000 * 1000 ||
            (maxVariant && (w < 480 || h < 270))) {
          throw StateError(
            'Artwork response is a placeholder or exceeds decode limits',
          );
        }
        // Compare a small decoded fingerprint only for files the UI already
        // requested. Catalog and gallery construction never fetch alternates.
        final codec = await descriptor.instantiateCodec(
          targetWidth: 16,
          targetHeight: 16,
        );
        try {
          final frame = await codec.getNextFrame();
          try {
            final pixels = await frame.image.toByteData();
            {
              final measured = _measurements;
              if (!measured.containsKey(url) && measured.length >= 256) {
                measured.remove(measured.keys.first);
              }
              final observation = (
                w,
                h,
                base64Encode(pixels!.buffer.asUint8List()),
              );
              if (measured[url] != observation) {
                measured[url] = observation;
                revision.value++;
              }
            }
          } finally {
            frame.image.dispose();
          }
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  Future<List<CacheObject>> _files() async {
    // This waits for the manager's own database opening/migration future.
    await getFileFromCache('__storage_inventory__');
    return config.repo.getAllObjects();
  }

  Future<(int, int)> usage() async {
    var files = 0;
    var bytes = 0;
    for (final row in await _files()) {
      final file = await config.fileSystem.createFile(row.relativePath);
      if (await file.exists()) {
        files++;
        bytes += await file.length();
      }
    }
    return (files, bytes);
  }

  Future<void> clear({
    String? provider,
    Set<String>? urls,
    bool expiredOnly = false,
    bool files = true,
    bool decoded = true,
  }) async {
    _clearing = true;
    try {
      await Future.wait(_pending.toList());
      if (config.fileService case final _ArtworkFileService service
          when !expiredOnly) {
        service._failed.removeWhere(
          (key, _) =>
              (provider == null || key.$1 == provider) &&
              (urls == null || urls.contains(key.$2)),
        );
      }
      for (final row in files ? await _files() : const <CacheObject>[]) {
        if (provider != null && !row.key.contains('art/$provider/')) continue;
        if (urls != null &&
            !urls.contains(row.url) &&
            !urls.any(row.key.endsWith)) {
          continue;
        }
        if (expiredOnly && row.validTill.isAfter(DateTime.now())) continue;
        await removeFile(row.key);
        _measurements.remove(row.url);
      }
      if (!decoded) return;
      final memory = PaintingBinding.instance.imageCache;
      if (provider != null || urls != null) {
        if (!expiredOnly) {
          _decoded.removeWhere((id, key) {
            if ((provider != null && provider != id.$2) ||
                (urls != null && !urls.contains(id.$1))) {
              return false;
            }
            memory.evict(key);
            return true;
          });
        }
        return;
      }
      if (!expiredOnly) {
        _decoded.clear();
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
      }
    } finally {
      _clearing = false;
    }
  }
}

class _ArtworkFileService extends FileService {
  _ArtworkFileService(FileService? transport)
    : _http = transport ?? HttpFileService() {
    concurrentFetches = 4;
  }
  final FileService _http;
  final _failed = <(String?, String), DateTime>{};
  ArtworkCache? cache;

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    final forwarded = {...?headers};
    final provider = forwarded.remove('X-Local-Artwork-Provider');
    if (cache?._clearing == true ||
        (provider != null && cache?._enabled?.call(provider) == false)) {
      throw StateError(
        'Artwork request cancelled by provider policy or cache clear',
      );
    }
    final key = (provider, url);
    final now = DateTime.now();
    _failed.removeWhere((_, expiry) => !expiry.isAfter(now));
    if (_failed.containsKey(key)) {
      throw StateError('Artwork unavailable on recent request');
    }
    try {
      return await _fetch(url, forwarded);
    } catch (_) {
      if (_failed.length >= 128) _failed.remove(_failed.keys.first);
      _failed[key] = now.add(const Duration(minutes: 2));
      rethrow;
    }
  }

  Future<FileServiceResponse> _fetch(
    String url,
    Map<String, String> forwarded,
  ) async {
    const deadline = Duration(seconds: 12);
    if (cache case final owner?) owner.requests++;
    final watch = Stopwatch()..start();
    final response = await _http.get(url, headers: forwarded).timeout(deadline);
    if (response.statusCode == 304) return response;
    if (response.statusCode != 200 && response.statusCode != 202) {
      await response.content.drain<void>().timeout(deadline);
      throw StateError('Artwork returned HTTP ${response.statusCode}');
    }
    const maxBytes = 8 * 1024 * 1024;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.content.timeout(deadline)) {
      if (builder.length + chunk.length > maxBytes ||
          watch.elapsed > deadline) {
        throw StateError('Artwork exceeded size or time limit');
      }
      builder.add(chunk);
      if (cache case final owner?) owner.receivedBytes += chunk.length;
    }
    final bytes = builder.takeBytes();
    await cache?._inspect(url, bytes);
    return _ValidatedArtwork(response, bytes);
  }
}

class _ValidatedArtwork implements FileServiceResponse {
  _ValidatedArtwork(this.response, this.bytes);
  final FileServiceResponse response;
  final Uint8List bytes;
  @override
  Stream<List<int>> get content => Stream.value(bytes);
  @override
  int get contentLength => bytes.length;
  @override
  DateTime get validTill => response.validTill;
  @override
  String? get eTag => response.eTag;
  @override
  int get statusCode => response.statusCode;
  @override
  String get fileExtension => response.fileExtension;
}
