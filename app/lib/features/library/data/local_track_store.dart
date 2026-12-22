import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:tunehub_core/tunehub_core.dart';

import '../domain/local_track_reference.dart';
import 'custom_cover_import.dart';
import 'local_mp4_probe.dart';
import 'local_audio_probe.dart';
import 'offline_hls_download.dart';
import '../../../core/storage/offline_hls_manifest.dart';

const localAudioExtensions = [
  'mp3',
  'm4a',
  'm4b',
  'aac',
  'flac',
  'wav',
  'ogg',
  'oga',
  'opus',
  'aif',
  'aiff',
  'caf',
  'webm',
];

enum LocalImportIssue { unsupported, tooLarge, readFailed }

class LocalImportException implements Exception {
  const LocalImportException(this.issue);
  final LocalImportIssue issue;
}

class LocalTrackDraft {
  LocalTrackDraft(
    this._staging,
    this.item,
    this._key,
    this.cover,
    this._release,
  );
  final void Function() _release;
  bool _disposed = false;
  final Directory _staging;
  final MusicItem item;
  final String _key;
  final Uint8List? cover;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      if (await _staging.exists()) await _staging.delete(recursive: true);
    } finally {
      _release();
    }
  }
}

/// Import writes an app-owned copy and a private tag sidecar. Collection
/// references never reveal the original picker path or image bytes.
class LocalTrackStore {
  LocalTrackStore(this.root);
  final Directory root;
  final _drafts = <String, int>{};

  /// Reclaim interrupted operations at app startup. Names are generated
  /// internally; canonical asset directories and attachment maps are excluded.
  Future<void> recoverStaging() async {
    if (!await root.exists()) return;
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!const [
        '.download-',
        '.incoming-',
        '.attachment-',
        '.removed-',
      ].any(name.startsWith)) {
        continue;
      }
      try {
        await entity.delete(recursive: true);
      } on FileSystemException {
        // Failed private cleanup can be retried on next startup.
      }
    }
  }

  Future<void> _assetMutations = Future.value();

  // Standalone collection writes and reclamation share this gate. An existing
  // local-only track cannot be saved into a collection after its file vanished.
  Future<T> serializeAssetMutation<T>(Future<T> Function() work) {
    final action = _assetMutations.then((_) => work());
    _assetMutations = action.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return action;
  }

  void Function() _reserve(String key) {
    _drafts.update(key, (n) => n + 1, ifAbsent: () => 1);
    return () {
      final count = _drafts[key] ?? 0;
      if (count <= 1) {
        _drafts.remove(key);
      } else {
        _drafts[key] = count - 1;
      }
    };
  }

  /// Only exact app-owned content directories count, never staging or links.
  Future<Map<String, int>> assetSizes() async {
    final result = <String, int>{};
    if (!await root.exists()) return result;
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final reference =
          'tunehub-local:///${entity.uri.pathSegments.where((s) => s.isNotEmpty).last}';
      if (localTrackKey(reference) == null) continue;
      result[reference] = await assetSize(reference);
    }
    return result;
  }

  Future<int> assetSize(String reference) async {
    final path = _trackPath(reference);
    if (path == null ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.directory) {
      return 0;
    }
    var bytes = 0;
    try {
      await for (final entity in Directory(path).list(followLinks: false)) {
        if (entity is! File) continue;
        bytes += await entity.length();
      }
    } on PathNotFoundException {
      return 0;
    }
    return bytes;
  }

  /// Must be called after durable reference checks. Recheck playback and
  /// in-flight imports immediately before deleting the exact private asset.
  Future<int> deleteUnusedAsset(
    String reference, {
    required bool Function() canDelete,
  }) async {
    final key = localTrackKey(reference);
    final path = _trackPath(reference);
    if (key == null || path == null) return 0;
    final bytes = await assetSize(reference);
    if (bytes == 0 ||
        _drafts.containsKey(key) ||
        !canDelete() ||
        FileSystemEntity.typeSync(path, followLinks: false) !=
            FileSystemEntityType.directory) {
      return 0;
    }
    // Rename synchronously so a new draft cannot race the deletion. The
    // original path is no longer reachable; only the isolated trash is removed.
    final trash = root.createTempSync('.removed-');
    try {
      Directory(path).renameSync('${trash.path}/asset');
    } on FileSystemException {
      await trash.delete(recursive: true);
      rethrow;
    }
    await trash.delete(recursive: true);
    return bytes;
  }

  static const maxAudioBytes = 256 * 1024 * 1024;
  static const maxVideoBytes = 512 * 1024 * 1024;

  Future<LocalTrackDraft> prepare(XFile selected, {bool video = false}) async {
    final limit = video ? maxVideoBytes : maxAudioBytes;
    final filename = selected.name;
    final dot = filename.lastIndexOf('.');
    final suffix = dot < 0 ? '' : filename.substring(dot + 1).toLowerCase();
    final length = await selected.length();
    if (length > limit) {
      throw const LocalImportException(LocalImportIssue.tooLarge);
    }
    if (length <= 0) {
      throw const LocalImportException(LocalImportIssue.readFailed);
    }
    await root.create(recursive: true);
    final stage = await root.createTemp('.incoming-');
    try {
      final incoming = File(
        '${stage.path}/incoming${suffix == 'mp3' ? '.mp3' : ''}',
      );
      final sink = incoming.openWrite();
      var written = 0;
      try {
        await sink.addStream(
          selected.openRead().map((chunk) {
            written += chunk.length;
            if (written > limit) {
              throw const LocalImportException(LocalImportIssue.tooLarge);
            }
            return chunk;
          }),
        );
      } finally {
        await sink.close();
      }
      if (written != length) {
        throw const LocalImportException(LocalImportIssue.readFailed);
      }
      final picture = video ? await inspectMp4Structure(incoming) : null;
      final height = picture?.height;
      final extension = video
          ? (picture != null &&
                    picture.brand &&
                    picture.data &&
                    picture.video &&
                    (picture.audio || picture.completeVideo)
                ? 'mp4'
                : null)
          : await _detectAudio(incoming, suffix) ??
                (suffix == 'mp3' &&
                        Platform.isIOS &&
                        await _iosRecognizesMp3(incoming)
                    ? 'mp3'
                    : null);
      if (extension == null) {
        throw const LocalImportException(LocalImportIssue.unsupported);
      }
      final media = await incoming.rename('${stage.path}/audio.$extension');
      // Transfer only the app-owned path to the worker, not the picker handle.
      final tags = await compute(_readTags, media.path);
      final durationMs =
          picture?.durationMs ??
          (tags.$1['duration_ms'] == null && extension == 'm4a'
              ? (await inspectMp4Structure(media))?.durationMs
              : null);
      final contentKey = (await sha256.bind(media.openRead()).first).toString();
      var key = contentKey;
      if (extension == 'm4a' || extension == 'mp4') {
        // The same muxed bytes can be requested as audio or video. Keep
        // distinct interpretations, while preserving compatible old assets.
        final legacy = 'tunehub-local:///$contentKey';
        final old = await tagsFor(legacy);
        final compatible =
            old?['extension'] == extension &&
            (old?['video'] == true) == video &&
            await mediaFor(legacy) != null;
        if (!compatible) {
          key = sha256
              .convert(
                utf8.encode('mp4:${video ? 'video' : 'audio'}:$contentKey'),
              )
              .toString();
        }
      }
      final fallback = (dot > 0 ? filename.substring(0, dot) : filename).trim();
      final name =
          tags.$1['title'] as String? ??
          (fallback.isEmpty ? 'Audio' : fallback);
      final artist = tags.$1['artist'] as String?;
      Uint8List? cover;
      if (tags.$2 case final image?) {
        try {
          cover = await normalizeCustomCover(image);
          await File(
            '${stage.path}/cover.png',
          ).writeAsBytes(cover, flush: true);
        } on FormatException {
          // A missing or bad cover must not prevent importing a valid track.
        } on Exception {
          // The decoder may not understand the embedded cover format.
        } on StateError {
          // The image decoder can also report corrupt input as a StateError.
        }
      }
      await File('${stage.path}/tags.json').writeAsString(
        jsonEncode({
          ...tags.$1,
          'title': name,
          'extension': extension,
          if (video) 'video': true,
          if (video) 'has_audio': picture!.audio,
          'duration_ms': ?durationMs,
          'height': ?height,
        }),
        flush: true,
      );
      return LocalTrackDraft(
        stage,
        MusicItem(
          kind: MusicKind.track,
          name: name,
          artists: artist == null ? const [] : [artist],
          links: {localTrackProvider: 'tunehub-local:///$key'},
          source: tags.$1,
        ),
        key,
        cover,
        _reserve(key),
      );
    } catch (_) {
      try {
        await stage.delete(recursive: true);
      } on FileSystemException {
        // Preserve the actual import error.
      }
      rethrow;
    }
  }

  Future<LocalTrackDraft> prepareHls(
    OfflineHlsBundle bundle, {
    required bool video,
  }) async {
    final stage = bundle.manifest.parent;
    final manifest = await bundle.manifest.readAsString();
    final names = await offlineHlsBundleFiles(bundle.manifest);
    final hashes = <String>[sha256.convert(utf8.encode(manifest)).toString()];
    var bytes = await bundle.manifest.length();
    for (final name in names) {
      final file = File('${stage.path}/$name');
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw const LocalImportException(LocalImportIssue.readFailed);
      }
      bytes += await file.length();
      if (bytes > (video ? maxVideoBytes : maxAudioBytes)) {
        throw const LocalImportException(LocalImportIssue.tooLarge);
      }
      hashes.add((await sha256.bind(file.openRead()).first).toString());
    }
    final key = sha256
        .convert(utf8.encode(jsonEncode(['hls', video, ...hashes])))
        .toString();
    final meta = <String, dynamic>{
      'title': 'HLS',
      'extension': 'm3u8',
      'hls': true,
      'duration_ms': bundle.durationMs,
      if (video) 'video': true,
      if (video) 'has_audio': bundle.hasAudio,
      'height': ?bundle.height,
    };
    await File(
      '${stage.path}/tags.json',
    ).writeAsString(jsonEncode(meta), flush: true);
    return LocalTrackDraft(
      stage,
      MusicItem(
        kind: MusicKind.track,
        name: 'HLS',
        links: {localTrackProvider: 'tunehub-local:///$key'},
        source: meta,
      ),
      key,
      null,
      _reserve(key),
    );
  }

  Future<void> commit(LocalTrackDraft draft) async {
    final target = Directory('${root.path}/${draft._key}');
    if (await target.exists()) {
      if (await mediaFor(draft.item.links[localTrackProvider]!) == null) {
        throw StateError('Existing local media is unavailable');
      }
      return;
    }
    try {
      await draft._staging.rename(target.path);
    } on FileSystemException {
      // Another import may have just committed identical content.
      if (!await target.exists() ||
          await mediaFor(draft.item.links[localTrackProvider]!) == null) {
        rethrow;
      }
    }
  }

  Future<Json?> tagsFor(String reference) async {
    final path = _trackPath(reference);
    if (path == null) return null;
    try {
      final file = File('$path/tags.json');
      if (await file.length() > 32768) return null;
      final value = jsonDecode(await file.readAsString());
      return value is Map ? Json.from(value) : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<File?> mediaFor(String reference) async {
    final path = _trackPath(reference);
    final tags = await tagsFor(reference);
    final ext = tags?['extension'];
    if (path == null ||
        !(localAudioExtensions.contains(ext) ||
            ext == 'mp4' && tags?['video'] == true ||
            ext == 'm3u8' && tags?['hls'] == true)) {
      return null;
    }
    final file = File('$path/audio.$ext');
    if (ext == 'm3u8') {
      try {
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await file.length() > maxOfflineHlsManifestBytes) {
          return null;
        }
        for (final name in await offlineHlsBundleFiles(file)) {
          if (await FileSystemEntity.type('$path/$name', followLinks: false) !=
              FileSystemEntityType.file) {
            return null;
          }
        }
      } on FileSystemException {
        return null;
      } on FormatException {
        return null;
      }
    }
    return await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file
        ? file
        : null;
  }

  Future<File?> artworkFor(String reference) async {
    final path = _trackPath(reference);
    if (path == null) return null;
    final file = File('$path/cover.png');
    return await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file
        ? file
        : null;
  }

  String? _trackPath(String reference) {
    final key = localTrackKey(reference);
    return key == null ? null : '${root.path}/$key';
  }
}

Future<String?> _detectAudio(File file, String suffix) async {
  final handle = await file.open();
  try {
    final head = await handle.read(96);
    bool ascii(int at, String value) =>
        head.length >= at + value.length &&
        String.fromCharCodes(head.skip(at).take(value.length)) == value;
    if ((ascii(0, 'RIFF') || ascii(0, 'RF64')) && ascii(8, 'WAVE')) {
      return 'wav';
    }
    if (ascii(0, 'FORM') && (ascii(8, 'AIFF') || ascii(8, 'AIFC'))) {
      return 'aiff';
    }
    if (ascii(0, 'caff')) return 'caf';
    if (ascii(0, 'fLaC')) return 'flac';
    if (head.length >= 5 &&
        head[0] == 0x1a &&
        head[1] == 0x45 &&
        head[2] == 0xdf &&
        head[3] == 0xa3) {
      // WebM and Matroska share the EBML signature. Limit admission to the
      // declared WebM document type, independent of the picker filename.
      for (var i = 5; i + 7 <= head.length; i++) {
        if (head[i] == 0x42 &&
            head[i + 1] == 0x82 &&
            head[i + 2] == 0x84 &&
            ascii(i + 3, 'webm')) {
          return 'webm';
        }
      }
      return null;
    }
    if (ascii(0, 'OggS')) {
      return latin1.decode(head).contains('OpusHead') ? 'opus' : 'ogg';
    }
    // Actual clear audio in ISO BMFF is sufficient, even when a download
    // endpoint has no media extension or uses a generic MP4 brand.
    if (const {
          'ftyp',
          'free',
          'wide',
          'moov',
        }.contains(String.fromCharCodes(head.skip(4).take(4))) ||
        const {'m4a', 'm4b', 'mp4', 'm4p'}.contains(suffix)) {
      final info = await inspectMp4Structure(file);
      if (info != null && info.brand && info.data && info.audio) return 'm4a';
      if (ascii(4, 'ftyp')) return null;
      // An incorrect supplied extension is not evidence against other media.
    }
    var audioStart = 0;
    final tagged = ascii(0, 'ID3') && head.length >= 10;
    if (tagged) {
      var end = 0;
      var header = head;
      for (var tag = 0; tag < 8; tag++) {
        if (header.length < 10 ||
            String.fromCharCodes(header.take(3)) != 'ID3') {
          break;
        }
        var bodyLength = 0;
        for (final byte in header.sublist(6, 10)) {
          if (byte > 127) return null;
          bodyLength = (bodyLength << 7) | byte;
        }
        end +=
            10 +
            bodyLength +
            (header[3] == 4 && (header[5] & 16) != 0 ? 10 : 0);
        if (end >= await handle.length()) return null;
        await handle.setPosition(end);
        header = await handle.read(10);
      }
      audioStart = end;
    }
    await handle.setPosition(audioStart);
    final candidate = await handle.read(512 * 1024);
    if (candidate.length >= 4 &&
        String.fromCharCodes(candidate.take(4)) == 'fLaC') {
      return 'flac';
    }
    final remaining = await handle.length() - audioStart;
    for (var i = 0; i + 7 <= candidate.length && i < 4096; i++) {
      final frame = adtsFrameSize(candidate, i);
      if (frame == 0 || i + frame > remaining) continue;
      final next = adtsFrameSize(candidate, i + frame);
      if (i + frame == remaining || next > 0 && i + frame + next <= remaining) {
        return 'aac';
      }
    }
    for (var i = 0; i + 3 < candidate.length; i++) {
      final frame = mp3FrameSize(candidate, i);
      // A second matching frame rules out text or cover bytes that only look
      // like an MPEG sync word. VBR tracks can change bitrate between frames.
      if (frame == 0) continue;
      final next = mp3FrameSize(candidate, i + frame);
      if (next == 0 || i + frame + next > remaining) continue;
      if ((candidate[i + 1] & 0x1e) == (candidate[i + frame + 1] & 0x1e) &&
          (candidate[i + 2] & 0x0c) == (candidate[i + frame + 2] & 0x0c)) {
        return 'mp3';
      }
    }
    return null;
  } finally {
    await handle.close();
  }
}

Future<bool> _iosRecognizesMp3(File file) async {
  try {
    return await const MethodChannel('dev.tunehub/local_audio')
            .invokeMethod<bool>('validateMP3', file.path)
            .timeout(const Duration(seconds: 10), onTimeout: () => false) ==
        true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

(Json, Uint8List?) _readTags(String path) {
  final file = File(path);
  AudioMetadata tags;
  try {
    tags = readMetadata(file, getImage: true);
  } on Exception {
    // Some valid files have no tags (or malformed optional tags).
    return ({}, null);
  } on Error {
    return ({}, null);
  }
  String? clean(String? raw) {
    final value = raw?.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
    if (value == null || value.isEmpty) return null;
    return String.fromCharCodes(value.runes.take(256));
  }

  final images = tags.pictures.where((p) => p.bytes.length <= 8 * 1024 * 1024);
  final cover =
      images
          .where((p) => p.pictureType == PictureType.coverFront)
          .firstOrNull ??
      images.firstOrNull;
  return (
    {
      'title': ?clean(tags.title),
      'artist': ?clean(tags.artist),
      'album': ?clean(tags.album),
      'album_artist': ?clean(tags.albumArtist),
      'year': ?tags.year?.year,
      'track_number': ?tags.trackNumber,
      'disc_number': ?tags.discNumber,
      'duration_ms': ?tags.duration?.inMilliseconds,
      'bitrate': ?tags.bitrate,
      'genres': tags.genres.map(clean).whereType<String>().take(12).toList(),
    },
    cover?.bytes,
  );
}
