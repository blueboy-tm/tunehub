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
  LocalTrackDraft(this._staging, this.item, this._key, this.cover);
  final Directory _staging;
  final MusicItem item;
  final String _key;
  final Uint8List? cover;

  Future<void> dispose() async {
    if (await _staging.exists()) await _staging.delete(recursive: true);
  }
}

/// Import writes an app-owned copy and a private tag sidecar. Collection
/// references never reveal the original picker path or image bytes.
class LocalTrackStore {
  LocalTrackStore(this.root);
  final Directory root;
  static const maxAudioBytes = 256 * 1024 * 1024;

  Future<LocalTrackDraft> prepare(XFile selected) async {
    final filename = selected.name;
    final dot = filename.lastIndexOf('.');
    final suffix = dot < 0 ? '' : filename.substring(dot + 1).toLowerCase();
    final length = await selected.length();
    if (length > maxAudioBytes) {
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
            if (written > maxAudioBytes) {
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
      final extension =
          await _detectAudio(incoming, suffix) ??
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
      final key = (await sha256.bind(media.openRead()).first).toString();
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
        jsonEncode({...tags.$1, 'title': name, 'extension': extension}),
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
    if (path == null || !localAudioExtensions.contains(ext)) return null;
    final file = File('$path/audio.$ext');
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
    if (ascii(4, 'ftyp')) {
      final brand = head.length >= 12
          ? String.fromCharCodes(head.skip(8).take(4))
          : '';
      if (suffix == 'm4p') return null;
      if (suffix == 'm4a' ||
          suffix == 'm4b' ||
          const {'M4A ', 'M4B ', 'F4A '}.contains(brand)) {
        return 'm4a';
      }
      return null;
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
    final candidate = await handle.read(
      tagged || suffix == 'mp3' ? 512 * 1024 : 4096,
    );
    if (candidate.length >= 4 &&
        String.fromCharCodes(candidate.take(4)) == 'fLaC') {
      return 'flac';
    }
    for (var i = 0; i + 3 < candidate.length && i < 32; i++) {
      if (candidate[i] == 0xff &&
          (candidate[i + 1] & 0xf6) == 0xf0 &&
          (candidate[i + 2] & 0x3c) != 0x3c) {
        return 'aac';
      }
    }
    for (var i = 0; i + 3 < candidate.length; i++) {
      final frame = _mp3FrameSize(candidate, i);
      // A second matching frame rules out text or cover bytes that only look
      // like an MPEG sync word. VBR tracks can change bitrate between frames.
      if (frame == 0 || _mp3FrameSize(candidate, i + frame) == 0) continue;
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

int _mp3FrameSize(Uint8List bytes, int i) {
  if (i + 3 >= bytes.length || bytes[i] != 0xff) return 0;
  final b1 = bytes[i + 1], b2 = bytes[i + 2];
  final version = (b1 >> 3) & 3;
  final bitrateIndex = b2 >> 4, sampleIndex = (b2 >> 2) & 3;
  if ((b1 & 0xe6) != 0xe2 ||
      version == 1 ||
      bitrateIndex == 0 ||
      bitrateIndex == 15 ||
      sampleIndex == 3) {
    return 0;
  }
  const bitrates1 = [
    0,
    32,
    40,
    48,
    56,
    64,
    80,
    96,
    112,
    128,
    160,
    192,
    224,
    256,
    320,
  ];
  const bitrates2 = [
    0,
    8,
    16,
    24,
    32,
    40,
    48,
    56,
    64,
    80,
    96,
    112,
    128,
    144,
    160,
  ];
  final samples =
      const [44100, 48000, 32000][sampleIndex] >>
      (version == 3
          ? 0
          : version == 2
          ? 1
          : 2);
  final bitrate = (version == 3 ? bitrates1 : bitrates2)[bitrateIndex];
  return (version == 3 ? 144000 : 72000) * bitrate ~/ samples + ((b2 >> 1) & 1);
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
