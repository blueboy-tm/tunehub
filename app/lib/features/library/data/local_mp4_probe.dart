import 'dart:io';
import 'dart:typed_data';

/// A bounded ISO BMFF inspection for complete, clear MP4 files.
/// Decoder readiness is still authoritative; this does not decode samples.
class Mp4Structure {
  const Mp4Structure(
    this.brand,
    this.data,
    this.audio,
    this.video,
    this.fragment,
    this.height,
    this.tracks,
    this.fragmentTracks,
    this.durationMs,
    this.completeVideo,
  );
  final bool brand, data, audio, video, fragment;
  final int? height, durationMs;
  final bool completeVideo;
  final Map<int, String> tracks;
  final Set<int> fragmentTracks;
}

class _TrackProbe {
  int? id;
  String? type;
  bool sampleDescription = false;
  int sampleBytes = 0;
  final offsets = <int>[];
}

class _FragmentProbe {
  int? id;
  bool samples = false;
}

Future<int?> inspectLocalMp4(File file) async {
  final info = await inspectMp4Structure(file);
  return info != null &&
          info.brand &&
          info.data &&
          info.video &&
          (info.audio || info.completeVideo)
      ? info.height
      : null;
}

Future<Mp4Structure?> inspectMp4Structure(File file) async {
  final input = await file.open();
  try {
    final end = await input.length();
    var brand = false, data = false, audio = false, video = false;
    var protected = false, fragment = false;
    var pendingFragment = false;
    int? height, durationMs;
    var count = 0;
    final tracks = <int, String>{};
    final fragmentTracks = <int>{};
    final videoTracks = <_TrackProbe>[];
    final mediaRanges = <(int, int)>[];
    final indexedDurations = <(int, int, int, int)>[];
    Future<ByteData> read(int start, int length) async {
      await input.setPosition(start);
      final bytes = await input.read(length);
      if (bytes.length != length) throw const FormatException('Truncated MP4');
      return ByteData.sublistView(bytes);
    }

    String fourcc(ByteData b, int offset) =>
        String.fromCharCodes(List.generate(4, (i) => b.getUint8(offset + i)));
    Future<void> scan(
      int start,
      int stop,
      int depth, {
      _TrackProbe? track,
      _FragmentProbe? traf,
    }) async {
      if (depth > 8) throw const FormatException('MP4 nesting');
      var pos = start;
      while (pos + 8 <= stop) {
        if (++count > 20000) throw const FormatException('Too many MP4 boxes');
        final header = await read(pos, 8);
        var size = header.getUint32(0);
        final name = fourcc(header, 4);
        var headerSize = 8;
        if (size == 1) {
          if (pos + 16 > stop) throw const FormatException('Truncated MP4');
          size = (await read(pos + 8, 8)).getUint64(0);
          headerSize = 16;
        } else if (size == 0) {
          size = stop - pos;
        }
        if (size < headerSize || size > stop - pos) {
          throw const FormatException('Invalid MP4 box');
        }
        final payload = pos + headerSize, boxEnd = pos + size;
        if (depth == 0 && name == 'ftyp' && size >= 16) brand = true;
        if (depth == 0 && name == 'moof') {
          if (pendingFragment) {
            throw const FormatException('Missing fragment media');
          }
          pendingFragment = true;
        }
        if (depth == 0 && name == 'mdat' && size > headerSize) {
          pendingFragment = false;
          data = true;
          mediaRanges.add((payload, boxEnd));
        }
        if (name == 'pssh') protected = true;
        if (depth == 0 && name == 'sidx' && boxEnd - payload >= 24) {
          final version = (await read(payload, 1)).getUint8(0);
          final headerLength = version == 1 ? 32 : 24;
          if (version <= 1 && boxEnd - payload >= headerLength) {
            final index = await read(payload, headerLength);
            final trackId = index.getUint32(4);
            final scale = index.getUint32(8);
            final firstOffset = version == 1
                ? index.getUint64(20)
                : index.getUint32(16);
            final entries = index.getUint16(headerLength - 2);
            if (scale > 0 &&
                entries > 0 &&
                entries * 12 <= boxEnd - payload - headerLength) {
              final refs = await read(payload + headerLength, entries * 12);
              final first = boxEnd + firstOffset;
              var last = first, duration = 0;
              var direct = true;
              for (var i = 0; i < entries; i++) {
                final size = refs.getUint32(i * 12);
                direct &= size > 0 && size < 0x80000000;
                last += size;
                duration += refs.getUint32(i * 12 + 4);
              }
              if (direct && last <= end && first >= boxEnd && duration > 0) {
                indexedDurations.add((
                  trackId,
                  first,
                  last,
                  (duration * 1000 / scale).round(),
                ));
              }
            }
          }
        }
        if (name == 'mvhd' && boxEnd - payload >= 20) {
          final version = (await read(payload, 1)).getUint8(0);
          final offset = version == 1 ? 20 : 12;
          final width = version == 1 ? 8 : 4;
          if (payload + offset + 4 + width <= boxEnd) {
            final timing = await read(payload + offset, 4 + width);
            final scale = timing.getUint32(0);
            final duration = width == 8
                ? timing.getUint64(4)
                : timing.getUint32(4);
            if (scale > 0 && duration > 0 && duration < 0xffffffff) {
              durationMs = (duration * 1000 / scale).round();
            }
          }
        }
        if (name == 'trak') {
          final details = _TrackProbe();
          await scan(payload, boxEnd, depth + 1, track: details);
          if (details.id != null && details.type != null) {
            tracks[details.id!] = details.type!;
            if (details.type == 'vide') videoTracks.add(details);
          }
        } else if (name == 'traf') {
          final details = _FragmentProbe();
          await scan(payload, boxEnd, depth + 1, traf: details);
          if (details.id != null && details.samples) {
            fragmentTracks.add(details.id!);
          }
        } else if (const {
          'moov',
          'mdia',
          'minf',
          'stbl',
          'moof',
        }.contains(name)) {
          await scan(payload, boxEnd, depth + 1, track: track, traf: traf);
        } else if (traf != null && name == 'tfhd' && boxEnd - payload >= 8) {
          traf.id = (await read(payload + 4, 4)).getUint32(0);
        } else if (traf != null && name == 'trun' && boxEnd - payload >= 8) {
          if ((await read(payload + 4, 4)).getUint32(0) > 0) {
            fragment = true;
            traf.samples = true;
          }
        } else if (track != null && name == 'hdlr' && boxEnd - payload >= 12) {
          final h = fourcc(await read(payload + 8, 4), 0);
          track.type = h;
          if (h == 'soun') audio = true;
          if (h == 'vide') video = true;
        } else if (track != null && name == 'tkhd' && boxEnd - payload >= 84) {
          final version = (await read(payload, 1)).getUint8(0);
          final idOffset = version == 1 ? 20 : 12;
          if (payload + idOffset + 4 <= boxEnd) {
            track.id = (await read(payload + idOffset, 4)).getUint32(0);
          }
          final dim = await read(boxEnd - 8, 8);
          final w = dim.getUint32(0) >> 16;
          final h = dim.getUint32(4) >> 16;
          if (w > 0 && h > 0 && h <= 16384) height = h;
        } else if (track != null && name == 'stsz' && boxEnd - payload >= 12) {
          final table = await read(payload + 4, 8);
          final fixedSize = table.getUint32(0);
          final samples = table.getUint32(4);
          if (samples > 1000000 ||
              (fixedSize == 0 && boxEnd - payload - 12 < samples * 4)) {
            throw const FormatException('Invalid MP4 sample sizes');
          }
          if (fixedSize > 0) {
            track.sampleBytes = fixedSize * samples;
          } else {
            final sizes = await read(payload + 12, samples * 4);
            for (var i = 0; i < samples; i++) {
              track.sampleBytes += sizes.getUint32(i * 4);
            }
          }
        } else if (track != null &&
            const {'stco', 'co64'}.contains(name) &&
            boxEnd - payload >= 8) {
          final chunks = (await read(payload + 4, 4)).getUint32(0);
          final width = name == 'stco' ? 4 : 8;
          if (chunks > 1000000 || boxEnd - payload - 8 < chunks * width) {
            throw const FormatException('Invalid MP4 chunk offsets');
          }
          final offsets = await read(payload + 8, chunks * width);
          for (var i = 0; i < chunks; i++) {
            track.offsets.add(
              width == 4
                  ? offsets.getUint32(i * width)
                  : offsets.getUint64(i * width),
            );
          }
        } else if (track != null && name == 'stsd' && boxEnd - payload >= 8) {
          final entries = (await read(payload + 4, 4)).getUint32(0);
          if (entries > 64) throw const FormatException('MP4 sample entries');
          track.sampleDescription = entries > 0;
          var entry = payload + 8;
          for (var i = 0; i < entries; i++) {
            if (entry + 8 > boxEnd) throw const FormatException('MP4 entry');
            final h = await read(entry, 8);
            final length = h.getUint32(0);
            final codec = fourcc(h, 4);
            if (length < 8 || length > boxEnd - entry) {
              throw const FormatException('MP4 entry');
            }
            if (codec == 'enca' ||
                codec == 'encv' ||
                codec == 'drms' ||
                codec == 'drmi') {
              protected = true;
            }
            entry += length;
          }
        }
        pos += size;
      }
      if (pos != stop) {
        throw const FormatException('Trailing incomplete MP4 box');
      }
    }

    await scan(0, end, 0);
    if (durationMs == null && video && !audio && fragment) {
      final indexes =
          indexedDurations.where((index) => tracks[index.$1] == 'vide').toList()
            ..sort((a, b) => a.$2.compareTo(b.$2));
      var last = 0, total = 0;
      for (final index in indexes) {
        if (index.$2 < last) {
          total = 0;
          break;
        }
        last = index.$3;
        total += index.$4;
      }
      if (total > 0 &&
          mediaRanges.every(
            (range) => indexes.any(
              (index) => index.$2 <= range.$1 && index.$3 >= range.$2,
            ),
          )) {
        durationMs = total;
      }
    }
    return protected || pendingFragment
        ? null
        : Mp4Structure(
            brand,
            data,
            audio,
            video,
            fragment,
            height,
            tracks,
            fragmentTracks,
            durationMs,
            videoTracks.any(
              (track) =>
                  track.sampleDescription &&
                  (fragment
                      ? fragmentTracks.contains(track.id) &&
                            fragmentTracks.every(tracks.containsKey)
                      : track.sampleBytes > 0 &&
                            track.sampleBytes <=
                                mediaRanges.fold<int>(
                                  0,
                                  (sum, range) => sum + range.$2 - range.$1,
                                ) &&
                            track.offsets.isNotEmpty &&
                            track.offsets.every(
                              (offset) => mediaRanges.any(
                                (range) =>
                                    offset >= range.$1 && offset < range.$2,
                              ),
                            )),
            ),
          );
  } on FormatException {
    return null;
  } finally {
    await input.close();
  }
}
