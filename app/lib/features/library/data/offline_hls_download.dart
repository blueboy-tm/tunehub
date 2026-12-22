import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'hls_media_probe.dart';
import 'media_response_length.dart';

import '../../../core/storage/offline_hls_manifest.dart';

typedef HlsFetch =
    Future<(Uri, HttpClientResponse)> Function(Uri uri, {String? range});

class OfflineHlsBundle {
  const OfflineHlsBundle(
    this.manifest,
    this.durationMs, {
    this.height,
    this.hasAudio = true,
  });
  final File manifest;
  final int durationMs;
  final int? height;
  final bool hasAudio;
}

/// Download clear, finite HLS playlists as self-contained local bundles.
/// No key requests, no external playlists retained, no remux/transcode.
class OfflineHlsDownload {
  OfflineHlsDownload(
    this.fetch,
    this.checkCancelled,
    this.onProgress,
    this.limit, {
    this.onChunks,
  });
  final HlsFetch fetch;
  final void Function() checkCancelled;
  final void Function(int, int?) onProgress;
  final int limit;
  final void Function(int, int)? onChunks;
  int _totalChunks = 0;
  int _received = 0;
  int _index = 0;

  static final _attributes = RegExp(r'(?:^|,)([A-Z0-9-]+)=("[^"]*"|[^,]*)');

  static Map<String, String> _attrs(String input) => {
    for (final m in _attributes.allMatches(input))
      m.group(1)!: m.group(2)!.replaceAll(RegExp(r'^"|"$'), ''),
  };

  static Future<String> readPlaylist(
    Stream<List<int>> response, {
    int? expectedLength,
  }) async {
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        if (bytes.length + chunk.length > maxOfflineHlsManifestBytes) {
          throw const FormatException('HLS playlist too large');
        }
        bytes.add(chunk);
      }
      if (expectedLength != null && bytes.length != expectedLength) {
        throw const FormatException('Incomplete HLS playlist');
      }
      return utf8.decode(bytes.takeBytes()).replaceFirst('\ufeff', '');
    } on FormatException {
      throw const FormatException('Invalid HLS playlist');
    }
  }

  Uri _resolve(Uri origin, String path) {
    final url = origin.resolve(path);
    if (url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        !const {'http', 'https'}.contains(url.scheme) ||
        origin.scheme == 'https' && url.scheme != 'https') {
      throw const FormatException('Unsafe HLS URL');
    }
    // A user-supplied HTTP local server may supply same-origin segments only.
    if (url.origin != origin.origin && url.scheme != 'https') {
      throw const FormatException('Unsafe cross-origin segment');
    }
    return url;
  }

  Future<OfflineHlsBundle> download(
    Directory stage,
    Uri base,
    String manifest, {
    required bool video,
    num? bitrate,
    int? height,
  }) async {
    var lines = _lines(manifest);
    int? selectedHeight;
    Uri? audioBase;
    List<String>? audioLines;
    int bandwidth = 0;
    if (lines.any((l) => l.startsWith('#EXT-X-STREAM-INF:'))) {
      if (lines.any((l) => l.startsWith('#EXT-X-SESSION-KEY:'))) {
        throw const FormatException('Encrypted HLS not supported');
      }
      final groups = <String, List<Map<String, String>>>{};
      for (final line in lines.where((l) => l.startsWith('#EXT-X-MEDIA:'))) {
        final a = _attrs(line.substring(13));
        if (a['TYPE'] == 'AUDIO' &&
            a.containsKey('GROUP-ID') &&
            a.containsKey('URI')) {
          groups.putIfAbsent(a['GROUP-ID']!, () => []).add(a);
        }
      }
      String? defaultAudio(String? id) {
        final group = groups[id];
        if (group == null || group.isEmpty) return null;
        return (group.where((a) => a['DEFAULT'] == 'YES').firstOrNull ??
            group.first)['URI'];
      }

      final candidates = <(String, int, int?, String?)>[];
      for (var i = 0; i + 1 < lines.length; i++) {
        if (!lines[i].startsWith('#EXT-X-STREAM-INF:')) continue;
        final attrs = _attrs(lines[i].split(':').skip(1).join(':'));
        final path = lines[i + 1];
        if (path.startsWith('#')) continue;
        final res = attrs['RESOLUTION']?.split('x');
        final h = res?.length == 2 ? int.tryParse(res![1]) : null;
        final rate = int.tryParse(attrs['BANDWIDTH'] ?? '') ?? 0;
        final audio = defaultAudio(attrs['AUDIO']);
        if (video && h != null) {
          candidates.add((path, rate, h, audio));
        } else if (!video && audio != null) {
          candidates.add((audio, rate, null, null));
        } else if (!video && h == null) {
          candidates.add((path, rate, null, null));
        }
      }
      if (candidates.isEmpty || candidates.length > 64) {
        throw const FormatException('No compatible HLS rendition');
      }
      candidates.sort(
        (a, b) => video && height != null
            ? ((a.$3 ?? 0) - height).abs().compareTo(
                ((b.$3 ?? 0) - height).abs(),
              )
            : bitrate != null
            ? (a.$2 - bitrate * 1000).abs().compareTo(
                (b.$2 - bitrate * 1000).abs(),
              )
            : b.$2.compareTo(a.$2),
      );
      final chosen = candidates.first;
      selectedHeight = chosen.$3;
      bandwidth = chosen.$2;
      if (chosen.$4 case final audio?) {
        final (resolved, response) = await fetch(_resolve(base, audio));
        audioBase = resolved;
        audioLines = _lines(
          await readPlaylist(
            response,
            expectedLength: expectedCompleteResponseLength(response),
          ),
        );
      }
      final (resolved, response) = await fetch(_resolve(base, chosen.$1));
      base = resolved;
      lines = _lines(
        await readPlaylist(
          response,
          expectedLength: expectedCompleteResponseLength(response),
        ),
      );
    }
    _totalChunks =
        _countChunks(lines) +
        (audioLines == null ? 0 : _countChunks(audioLines));
    onChunks?.call(0, _totalChunks);
    if (audioLines != null && audioBase != null) {
      final soundProbe = HlsMediaProbe(), pictureProbe = HlsMediaProbe();
      final audio = await _downloadMedia(
        stage,
        audioBase,
        audioLines,
        'rendition-audio.m3u8',
        soundProbe,
      );
      final picture = await _downloadMedia(
        stage,
        base,
        lines,
        'rendition-video.m3u8',
        pictureProbe,
      );
      if (!soundProbe.audio || soundProbe.video || !pictureProbe.video) {
        throw const FormatException('HLS rendition has incorrect media type');
      }
      final rate = bandwidth > 0 ? bandwidth : 1;
      final master =
          '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="offline-audio",NAME="Audio",DEFAULT=YES,AUTOSELECT=YES,URI="rendition-audio.m3u8"\n#EXT-X-STREAM-INF:BANDWIDTH=$rate,AUDIO="offline-audio"\nrendition-video.m3u8\n';
      final file = await File(
        '${stage.path}/audio.m3u8',
      ).writeAsString(master, flush: true);
      await offlineHlsBundleFiles(file);
      if ((audio.durationMs - picture.durationMs).abs() > 2500) {
        throw const FormatException('Inconsistent HLS audio/video duration');
      }
      return OfflineHlsBundle(
        file,
        picture.durationMs,
        height: pictureProbe.height ?? selectedHeight,
      );
    }
    final probe = HlsMediaProbe();
    final result = await _downloadMedia(
      stage,
      base,
      lines,
      'audio.m3u8',
      probe,
    );
    if (video ? !probe.video : !probe.audio || probe.video) {
      throw const FormatException('HLS rendition has incorrect media type');
    }
    return OfflineHlsBundle(
      result.manifest,
      result.durationMs,
      height: probe.height ?? selectedHeight,
      hasAudio: probe.audio,
    );
  }

  int _countChunks(List<String> lines) => lines
      .where((l) => !l.startsWith('#') || l.startsWith('#EXT-X-MAP:'))
      .length;

  Future<OfflineHlsBundle> _downloadMedia(
    Directory stage,
    Uri base,
    List<String> lines,
    String filename,
    HlsMediaProbe probe,
  ) async {
    if (!lines.contains('#EXT-X-ENDLIST') ||
        lines.any(
          (l) =>
              l.startsWith('#EXT-X-STREAM-INF:') ||
              l.startsWith('#EXT-X-SESSION-KEY:'),
        )) {
      throw const FormatException(
        'Only finite clear media playlists are supported',
      );
    }
    final output = <String>['#EXTM3U', '#EXT-X-PLAYLIST-TYPE:VOD'];
    var duration = 0.0;
    var pending = false;
    String? rangeSpec;
    int? nextOffset;
    Uri? previousRangeUri;
    for (final line in lines.skip(1)) {
      checkCancelled();
      if (line.startsWith('#EXT-X-KEY:')) {
        if (_attrs(line.substring(11))['METHOD'] != 'NONE') {
          throw const FormatException('Encrypted HLS not supported');
        }
        continue;
      }
      if (line.startsWith('#EXT-X-MAP:')) {
        final attrs = _attrs(line.substring(11));
        final uri = _resolve(
          base,
          attrs['URI'] ?? (throw const FormatException('Missing HLS map')),
        );
        final range = _range(attrs['BYTERANGE'], null);
        final name = await _chunk(
          stage,
          uri,
          range: range,
          probe: probe,
          initialization: true,
        );
        output.add('#EXT-X-MAP:URI="$name"');
      } else if (line.startsWith('#EXTINF:')) {
        if (pending) throw const FormatException('Missing HLS chunk');
        final seconds = double.tryParse(line.substring(8).split(',').first);
        if (seconds == null ||
            !seconds.isFinite ||
            seconds <= 0 ||
            seconds > 3600) {
          throw const FormatException('Invalid HLS duration');
        }
        duration += seconds;
        output.add('#EXTINF:$seconds,');
        pending = true;
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        rangeSpec = line.substring(17);
      } else if (line.startsWith('#EXT-X-VERSION:') ||
          line.startsWith('#EXT-X-TARGETDURATION:') ||
          line.startsWith('#EXT-X-MEDIA-SEQUENCE:') ||
          line.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE:') ||
          line == '#EXT-X-DISCONTINUITY' ||
          line == '#EXT-X-INDEPENDENT-SEGMENTS') {
        output.add(line);
      } else if (!line.startsWith('#')) {
        if (!pending) throw const FormatException('Unexpected HLS URI');
        final uri = _resolve(base, line);
        final range = _range(
          rangeSpec,
          previousRangeUri == uri ? nextOffset : null,
        );
        output.add(await _chunk(stage, uri, range: range, probe: probe));
        previousRangeUri = range == null ? null : uri;
        nextOffset = range == null ? null : range.$2 + 1;
        rangeSpec = null;
        pending = false;
      } else if (line.startsWith('#EXT-X-PROGRAM-DATE-TIME:') ||
          line.startsWith('#EXT-X-ALLOW-CACHE:') ||
          line.startsWith('#EXT-X-START:')) {
        // Informational or initial-position hints are not required offline.
      } else if (line.startsWith('#EXT-X-') &&
          !const {
            '#EXT-X-ENDLIST',
            '#EXT-X-PLAYLIST-TYPE:VOD',
          }.contains(line)) {
        // Avoid silently misplaying playlists requiring low-latency parts,
        // variable substitution, alternate renditions or external metadata.
        throw const FormatException('Unsupported HLS tag');
      }
    }
    if (pending || rangeSpec != null || duration <= 0 || _index == 0) {
      throw const FormatException('Incomplete HLS playlist');
    }
    output.add('#EXT-X-ENDLIST');
    final text = '${output.join('\n')}\n';
    offlineHlsFiles(text);
    final local = await File(
      '${stage.path}/$filename',
    ).writeAsString(text, flush: true);
    return OfflineHlsBundle(local, (duration * 1000).round());
  }

  List<String> _lines(String value) {
    if (value.length > maxOfflineHlsManifestBytes) {
      throw const FormatException('HLS playlist too large');
    }
    final lines = value
        .split(RegExp(r'\r?\n'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (lines.isEmpty || lines.first != '#EXTM3U' || lines.length > 20000) {
      throw const FormatException('Invalid HLS playlist');
    }
    return lines;
  }

  (int, int)? _range(String? spec, int? implicit) {
    if (spec == null) return null;
    final fields = spec.split('@');
    final count = int.tryParse(fields.first);
    final offset = fields.length == 2 ? int.tryParse(fields.last) : implicit;
    if (fields.length > 2 ||
        count == null ||
        count <= 0 ||
        count > limit ||
        offset == null ||
        offset < 0 ||
        offset > 1000000000000) {
      throw const FormatException('Invalid HLS byte range');
    }
    return (offset, offset + count - 1);
  }

  Future<String> _chunk(
    Directory stage,
    Uri uri, {
    (int, int)? range,
    bool initialization = false,
    required HlsMediaProbe probe,
  }) async {
    if (++_index > 4096) throw const FormatException('Too many HLS chunks');
    checkCancelled();
    final (_, response) = await fetch(
      uri,
      range: range == null ? null : 'bytes=${range.$1}-${range.$2}',
    );
    final length = range == null
        ? (expectedCompleteResponseLength(response) ?? -1)
        : response.contentLength;
    if (range != null &&
        (response.statusCode != 206 ||
            !RegExp('^bytes ${range.$1}-${range.$2}/[0-9*]+\$').hasMatch(
              response.headers.value(HttpHeaders.contentRangeHeader) ?? '',
            ))) {
      await response.listen(null).cancel();
      throw const FormatException('Invalid HLS range response');
    }
    if (length > limit - _received) {
      await response.listen(null).cancel();
      throw const FormatException('Media exceeds download size limit');
    }
    // CDN MIME headers are advisory. The supported binary prefix check
    // below still rejects mislabeled HTML, JSON and nested manifests.
    final name = 'chunk-${_index.toString().padLeft(5, '0')}';
    final temp = File('${stage.path}/$name.part');
    // Do not create a partial file until the bytes have a supported media
    // signature. A misleading segment URI may return a nested signed manifest.
    final stream = StreamIterator(
      response.timeout(const Duration(seconds: 30)),
    );
    var written = 0;
    try {
      final prefix = <int>[];
      while (prefix.length < 192 && await stream.moveNext()) {
        checkCancelled();
        prefix.addAll(stream.current);
      }
      String at(int pos, int n) =>
          String.fromCharCodes(prefix.skip(pos).take(n));
      final mp4 =
          prefix.length >= 8 &&
          const {'ftyp', 'styp', 'moof', 'sidx'}.contains(at(4, 4));
      final ts =
          prefix.length >= 188 &&
          prefix.first == 0x47 &&
          (prefix.length == 188 || prefix[188] == 0x47);
      final packed =
          prefix.length >= 3 &&
          (at(0, 3) == 'ID3' ||
              prefix[0] == 0xff && (prefix[1] & 0xe0) == 0xe0);
      if ((!mp4 && (initialization || !(ts || packed))) || prefix.isEmpty) {
        throw const FormatException('Not a media chunk');
      }
      Stream<List<int>> chunks() async* {
        yield prefix;
        while (await stream.moveNext()) {
          yield stream.current;
        }
      }

      final sink = temp.openWrite();
      try {
        await sink.addStream(
          chunks().map((bytes) {
            checkCancelled();
            written += bytes.length;
            _received += bytes.length;
            if (_received > limit) {
              throw const FormatException('Media exceeds download size limit');
            }
            onProgress(_received, null);
            return bytes;
          }),
        );
      } finally {
        await sink.close();
      }
    } finally {
      await stream.cancel();
    }
    if (written == 0 ||
        length >= 0 && length != written ||
        range != null && written != range.$2 - range.$1 + 1) {
      throw const FormatException('Incomplete HLS chunk');
    }
    if (initialization && written > 4 * 1024 * 1024) {
      throw const FormatException('HLS init too large');
    }
    final ext = await probe.inspect(temp, initialization: initialization);
    await temp.rename('${stage.path}/$name.$ext');
    onChunks?.call(_index, _totalChunks);
    return '$name.$ext';
  }
}
