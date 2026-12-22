import 'dart:io';
import 'dart:typed_data';

import 'local_audio_probe.dart';
import 'local_mp4_probe.dart';

/// Bounded container/track admission, not a decoder. Every rendition must
/// contain real media chunks and the stream types declared by the selected mode.
class HlsMediaProbe {
  bool audio = false, video = false;
  int? height;
  bool _initialized = false;
  Map<int, String> _mp4Tracks = const {};
  final _programMaps = <int>{};
  final _streamTypes = <int, bool>{}; // true = video
  final _sections = <int, List<int>>{};

  Future<String> inspect(File file, {required bool initialization}) async {
    final handle = await file.open();
    final Uint8List bytes;
    final int length;
    try {
      length = await handle.length();
      bytes = await handle.read(512 * 1024);
    } finally {
      await handle.close();
    }
    final box = bytes.length >= 8
        ? String.fromCharCodes(bytes.sublist(4, 8))
        : '';
    if (const {'ftyp', 'styp', 'moof', 'sidx'}.contains(box)) {
      final info = await inspectMp4Structure(file);
      if (info == null) {
        throw const FormatException('Invalid or protected HLS MP4');
      }
      if (initialization) {
        if (!info.brand ||
            !info.tracks.values.any(const {'soun', 'vide'}.contains)) {
          throw const FormatException('Invalid HLS initialization map');
        }
        _initialized = true;
        _mp4Tracks = info.tracks;
        height ??= info.height;
        return 'mp4';
      }
      if (!info.data ||
          !info.fragment ||
          !_initialized ||
          info.fragmentTracks.isEmpty ||
          info.fragmentTracks.any((id) => !_mp4Tracks.containsKey(id))) {
        throw const FormatException('Incomplete HLS MP4 fragment');
      }
      for (final id in info.fragmentTracks) {
        audio |= _mp4Tracks[id] == 'soun';
        video |= _mp4Tracks[id] == 'vide';
      }
      return 'm4s';
    }
    if (initialization) {
      throw const FormatException('Unsupported HLS initialization map');
    }
    if (bytes.length >= 188 && bytes[0] == 0x47 && length % 188 == 0) {
      if (!_inspectTs(bytes)) {
        throw const FormatException('Invalid HLS transport stream');
      }
      return 'ts';
    }
    final packed = _packedAudio(bytes, length);
    if (packed == null) {
      throw const FormatException('Unsupported HLS media chunk');
    }
    audio = true;
    return packed;
  }

  bool _inspectTs(Uint8List bytes) {
    var samples = false;
    for (var offset = 0; offset + 188 <= bytes.length; offset += 188) {
      if (bytes[offset] != 0x47 || (bytes[offset + 1] & 0x80) != 0) {
        return false;
      }
      final pid = ((bytes[offset + 1] & 0x1f) << 8) | bytes[offset + 2];
      final starts = (bytes[offset + 1] & 0x40) != 0;
      final control = (bytes[offset + 3] >> 4) & 3;
      if ((bytes[offset + 3] & 0xc0) != 0 || control == 0) return false;
      if (control == 2) continue;
      final end = offset + 188;
      var pos = offset + 4;
      if (control == 3) pos += bytes[pos] + 1;
      if (pos >= end) continue;
      if (pid == 0 || _programMaps.contains(pid)) {
        if (starts) {
          final pointer = bytes[pos++];
          if (pos + pointer > end) return false;
          if (pointer > 0 && _sections.containsKey(pid)) {
            _consumeSection(pid, bytes.sublist(pos, pos + pointer));
          }
          pos += pointer;
          _sections[pid] = [];
        }
        if (_sections.containsKey(pid)) {
          _consumeSection(pid, bytes.sublist(pos, end));
        }
      } else if (_streamTypes.containsKey(pid)) {
        // A PES payload must begin with its start code, or continue a stream
        // whose type has already been established by the PMT.
        if (starts &&
            (pos + 3 > end ||
                bytes[pos] != 0 ||
                bytes[pos + 1] != 0 ||
                bytes[pos + 2] != 1)) {
          continue;
        }
        samples = true;
        if (_streamTypes[pid]!) {
          video = true;
        } else {
          audio = true;
        }
      }
    }
    return samples;
  }

  void _consumeSection(int pid, List<int> bytes) {
    final section = _sections[pid]!..addAll(bytes);
    if (section.length < 3) return;
    final size = 3 + ((section[1] & 15) << 8) + section[2];
    if (size > 1024 || size < 12) {
      _sections.remove(pid);
      return;
    }
    if (section.length < size) return;
    _sections.remove(pid);
    if (pid == 0 && section[0] == 0) {
      for (var p = 8; p + 4 <= size - 4; p += 4) {
        if (section[p] != 0 || section[p + 1] != 0) {
          _programMaps.add(((section[p + 2] & 31) << 8) | section[p + 3]);
        }
      }
    } else if (_programMaps.contains(pid) && section[0] == 2 && size >= 16) {
      final programInfo = ((section[10] & 15) << 8) | section[11];
      for (var p = 12 + programInfo; p + 5 <= size - 4;) {
        final type = section[p];
        final elementaryPid = ((section[p + 1] & 31) << 8) | section[p + 2];
        final info = ((section[p + 3] & 15) << 8) | section[p + 4];
        if (p + 5 + info > size - 4) break;
        if (const {1, 2, 0x10, 0x1b, 0x24, 0x33, 0x42}.contains(type)) {
          _streamTypes[elementaryPid] = true;
        } else if (const {3, 4, 0x0f, 0x11, 0x81, 0x87, 0xac}.contains(type)) {
          _streamTypes[elementaryPid] = false;
        } else if (type == 6) {
          // Private audio can carry AC-3, E-AC-3, DTS, or Opus descriptors.
          for (var d = p + 5; d + 2 <= p + 5 + info;) {
            final n = section[d + 1];
            if (d + 2 + n > p + 5 + info) break;
            final registration = n >= 4
                ? String.fromCharCodes(section.sublist(d + 2, d + 6))
                : '';
            if (const {0x6a, 0x7a, 0x7b, 0x7c}.contains(section[d]) ||
                section[d] == 5 &&
                    const {
                      'Opus',
                      'AC-3',
                      'EAC3',
                      'DTS1',
                      'DTS2',
                      'DTS3',
                    }.contains(registration)) {
              _streamTypes[elementaryPid] = false;
            }
            d += 2 + n;
          }
        }
        p += 5 + info;
      }
    }
  }

  String? _packedAudio(Uint8List bytes, int length) {
    var at = 0;
    for (var i = 0; i < 8; i++) {
      if (at + 10 > bytes.length ||
          String.fromCharCodes(bytes.sublist(at, at + 3)) != 'ID3') {
        break;
      }
      if (bytes.sublist(at + 6, at + 10).any((b) => b > 127)) return null;
      var size = 0;
      for (final b in bytes.sublist(at + 6, at + 10)) {
        size = (size << 7) | b;
      }
      at +=
          10 + size + (bytes[at + 3] == 4 && bytes[at + 5] & 16 != 0 ? 10 : 0);
      if (at >= bytes.length) return null;
    }
    for (final (codec, frameSize) in <(String, int Function(int))>[
      ('aac', (p) => adtsFrameSize(bytes, p)),
      ('mp3', (p) => mp3FrameSize(bytes, p)),
    ]) {
      final n = frameSize(at);
      if (n > 0 &&
          (at + n == length ||
              (at + n < bytes.length &&
                  frameSize(at + n) > 0 &&
                  at + n + frameSize(at + n) <= length))) {
        return codec;
      }
    }
    return null;
  }
}
