import 'dart:io';

/// Offline manifests contain only fixed, generated local filenames. Reject
/// other tags and URI syntax, so the local relay never opens a remote URL
/// or allows traversal to another file in the application.
const maxOfflineHlsManifestBytes = 2 * 1024 * 1024;
final _localHlsName = RegExp(r'^chunk-[0-9]{5}\.(ts|m4s|mp4|aac|mp3)$');
final _localMap = RegExp(r'^#EXT-X-MAP:URI="(chunk-[0-9]{5}\.mp4)"$');
final _durationTag = RegExp(r'^#EXTINF:[0-9]+(?:\.[0-9]+)?,$');
final _numberTag = RegExp(
  r'^#EXT-X-(?:VERSION|TARGETDURATION|MEDIA-SEQUENCE|DISCONTINUITY-SEQUENCE):[0-9]+$',
);

Set<String> offlineHlsFiles(String manifest) {
  if (manifest.length > maxOfflineHlsManifestBytes) {
    throw const FormatException('HLS manifest too large');
  }
  final lines = manifest
      .split(RegExp(r'\r?\n'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  // A generated master may refer to exactly two local child playlists.
  if (lines.length == 4 &&
      lines.first == '#EXTM3U' &&
      lines[1] ==
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="offline-audio",NAME="Audio",DEFAULT=YES,AUTOSELECT=YES,URI="rendition-audio.m3u8"' &&
      RegExp(
        r'^#EXT-X-STREAM-INF:BANDWIDTH=[0-9]+,AUDIO="offline-audio"$',
      ).hasMatch(lines[2]) &&
      lines[3] == 'rendition-video.m3u8') {
    return {'rendition-audio.m3u8', 'rendition-video.m3u8'};
  }
  if (lines.isEmpty ||
      lines.first != '#EXTM3U' ||
      lines.last != '#EXT-X-ENDLIST') {
    throw const FormatException('Invalid offline HLS');
  }
  final names = <String>{};
  var segments = 0;
  var pending = false;
  for (final line in lines.skip(1).take(lines.length - 2)) {
    if (_durationTag.hasMatch(line)) {
      if (pending) throw const FormatException('Missing HLS segment');
      pending = true;
    } else if (_localHlsName.hasMatch(line)) {
      if (!pending) throw const FormatException('Missing HLS duration');
      names.add(line);
      pending = false;
      segments++;
    } else if (_localMap.firstMatch(line) case final match?) {
      names.add(match.group(1)!);
    } else if (_numberTag.hasMatch(line) ||
        const {
          '#EXT-X-PLAYLIST-TYPE:VOD',
          '#EXT-X-DISCONTINUITY',
          '#EXT-X-INDEPENDENT-SEGMENTS',
        }.contains(line)) {
      // Allowed metadata contains no URI.
    } else {
      throw const FormatException('Unsafe offline HLS tag');
    }
  }
  if (pending || segments == 0 || names.length > 4096) {
    throw const FormatException('Incomplete offline HLS');
  }
  return names;
}

/// Resolve only the generated local dependency graph, with one master level.
Future<Set<String>> offlineHlsBundleFiles(File manifest) async {
  Future<Set<String>> parse(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() > maxOfflineHlsManifestBytes) {
      throw const FormatException('Missing or oversized offline playlist');
    }
    return offlineHlsFiles(await file.readAsString());
  }

  final direct = await parse(manifest);
  final files = <String>{...direct};
  for (final child in direct.where((name) => name.endsWith('.m3u8'))) {
    final sub = await parse(File('${manifest.parent.path}/$child'));
    if (sub.any((name) => name.endsWith('.m3u8'))) {
      throw const FormatException('Nested offline master');
    }
    files.addAll(sub);
  }
  if (files.length > 4098) {
    throw const FormatException('Too many offline files');
  }
  return files;
}
