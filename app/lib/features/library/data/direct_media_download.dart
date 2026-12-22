import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';

import 'local_track_store.dart';
import 'offline_hls_download.dart';
import 'media_response_length.dart';
import '../../../core/storage/offline_hls_manifest.dart';

/// A foreground, explicitly authorized transfer of a user-entered file URL.
/// No extraction, provider cookies, persisted URL, or TLS exceptions.
class DirectMediaDownload {
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = false;
  bool _cancelled = false;

  // Explicitly entered URLs may refer to a local server. A remote playlist
  // or redirect cannot reach a different private host through the downloader.
  void _restrictIndirectConnections(Uri requested) {
    _client.findProxy = (_) => 'DIRECT';
    InternetAddress? firstDirectAddress;
    _client.connectionFactory = (uri, _, _) async {
      final ips = await InternetAddress.lookup(
        uri.host,
      ).timeout(const Duration(seconds: 15));
      final address = ips.where((ip) {
        if (uri.origin != requested.origin) return _publicAddress(ip);
        final first = firstDirectAddress;
        if (first == null) return true;
        return _publicAddress(first) ? _publicAddress(ip) : ip == first;
      }).firstOrNull;
      if (_cancelled || address == null) {
        throw const FormatException('Unsafe indirect media host');
      }
      if (uri.origin == requested.origin) firstDirectAddress ??= address;
      return uri.scheme == 'https'
          ? SecureSocket.startConnect(address, uri.port)
          : Socket.startConnect(address, uri.port);
    };
  }

  static bool _publicAddress(InternetAddress address) {
    final b = address.rawAddress;
    if (address.type == InternetAddressType.IPv6) {
      return (b[0] & 0xe0) == 0x20 &&
          !(b[0] == 0x20 && (b[1] == 2 || (b[1] == 1 && b[2] < 2)));
    }
    return b[0] > 0 &&
        b[0] < 224 &&
        b[0] != 10 &&
        b[0] != 127 &&
        !(b[0] == 100 && b[1] >= 64 && b[1] < 128) &&
        !(b[0] == 169 && b[1] == 254) &&
        !(b[0] == 172 && b[1] >= 16 && b[1] <= 31) &&
        !(b[0] == 192 && (b[1] == 0 || b[1] == 168)) &&
        !(b[0] == 198 && (b[1] == 18 || b[1] == 19));
  }

  void cancel() {
    _cancelled = true;
    _client.close(force: true);
  }

  static bool validUri(Uri? uri) =>
      uri != null &&
      const {'https', 'http'}.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment;

  Future<(Uri, HttpClientResponse)> _fetch(Uri uri, {String? range}) async {
    var target = uri;
    for (var i = 0; i <= 5; i++) {
      if (_cancelled) throw const DownloadCancelled();
      if (!validUri(target)) throw const FormatException('Invalid media URL');
      final request = await _client
          .getUrl(target)
          .timeout(const Duration(seconds: 20));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (!const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final completeRange = range == null && response.statusCode == 206
            ? completeRangeLength(response)
            : null;
        if (response.statusCode != (range == null ? 200 : 206) &&
            completeRange == null) {
          await response.listen(null).cancel();
          throw DirectDownloadHttpFailure(response.statusCode);
        }
        return (target, response);
      }
      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.listen(null).cancel();
      if (location == null || i == 5) {
        throw const FormatException('Invalid redirect');
      }
      final next = target.resolve(location);
      if (!validUri(next) ||
          target.scheme == 'https' && next.scheme != 'https') {
        throw const FormatException('Unsafe redirect');
      }
      target = next;
    }
    throw const FormatException('Redirect limit');
  }

  // A recognizable binary prefix overrides a misleading MIME or filename.
  // It is only a routing hint; full media admission still happens in the store.
  static bool _mediaPrefix(List<int> bytes) {
    String at(int offset, int count) =>
        String.fromCharCodes(bytes.skip(offset).take(count));
    if (bytes.length < 4) return false;
    return const {
          'RIFF',
          'RF64',
          'FORM',
          'caff',
          'fLaC',
          'OggS',
        }.contains(at(0, 4)) ||
        const {'ftyp', 'free', 'wide', 'moov'}.contains(at(4, 4)) ||
        at(0, 3) == 'ID3' ||
        bytes[0] == 0x1a &&
            bytes[1] == 0x45 &&
            bytes[2] == 0xdf &&
            bytes[3] == 0xa3 ||
        bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0;
  }

  Future<LocalTrackDraft> prepare(
    LocalTrackStore store,
    Uri uri, {
    required bool video,
    num? bitrate,
    int? height,
    required void Function(int received, int? total) onProgress,
    void Function(int, int)? onChunks,
  }) async {
    if (!validUri(uri)) throw const FormatException('Invalid media link');
    _restrictIndirectConnections(uri);
    await store.root.create(recursive: true);
    final stage = await store.root.createTemp('.download-');
    final limit = video
        ? LocalTrackStore.maxVideoBytes
        : LocalTrackStore.maxAudioBytes;
    LocalTrackDraft? draft;
    var retained = false;
    try {
      final (target, response) = await _fetch(uri);
      final length = response.statusCode == 206
          ? completeRangeLength(response)!
          : response.contentLength;
      if (length > limit) {
        throw const LocalImportException(LocalImportIssue.tooLarge);
      }
      final mime = response.headers.contentType?.mimeType;
      // Classify the bounded prefix in memory before opening a file. Even
      // mislabeled HLS manifests must never be written with remote URLs.
      final reader = StreamIterator(
        response.timeout(const Duration(seconds: 30)),
      );
      final prefix = <int>[];
      try {
        int tokenStart() {
          var i =
              prefix.length >= 3 &&
                  prefix[0] == 0xef &&
                  prefix[1] == 0xbb &&
                  prefix[2] == 0xbf
              ? 3
              : 0;
          while (i < prefix.length &&
              const {9, 10, 13, 32}.contains(prefix[i])) {
            i++;
          }
          return i;
        }

        while (prefix.length - tokenStart() < 12 && await reader.moveNext()) {
          if (_cancelled) throw const DownloadCancelled();
          prefix.addAll(reader.current);
          if (tokenStart() > maxOfflineHlsManifestBytes) {
            throw const FormatException('Media prefix too large');
          }
        }
        final sample = String.fromCharCodes(prefix.skip(tokenStart()).take(7));
        final sniffed = sample == '#EXTM3U';
        Stream<List<int>> body() async* {
          if (prefix.isNotEmpty) yield prefix;
          while (await reader.moveNext()) {
            if (_cancelled) throw const DownloadCancelled();
            yield reader.current;
          }
        }

        final knownBinary = _mediaPrefix(prefix);
        final hintedHls =
            mime?.contains('mpegurl') == true ||
            target.path.toLowerCase().endsWith('.m3u8');
        if (sniffed || hintedHls && !knownBinary) {
          final text = await OfflineHlsDownload.readPlaylist(
            body(),
            expectedLength: length >= 0 ? length : null,
          );
          final bundle =
              await OfflineHlsDownload(
                _fetch,
                () {
                  if (_cancelled) throw const DownloadCancelled();
                },
                onProgress,
                limit,
                onChunks: onChunks,
              ).download(
                stage,
                target,
                text,
                video: video,
                bitrate: bitrate,
                height: height,
              );
          draft = await store.prepareHls(bundle, video: video);
          if (_cancelled) throw const DownloadCancelled();
          retained = true;
          return draft;
        }
        final looksText =
            sample.startsWith('<') ||
            sample.startsWith('{') ||
            sample.startsWith('[');
        if (!knownBinary &&
            (looksText ||
                mime == 'text/html' ||
                mime == 'application/json' ||
                mime == 'application/dash+xml')) {
          throw const LocalImportException(LocalImportIssue.unsupported);
        }
        final suffix = target.pathSegments.lastOrNull
            ?.split('.')
            .last
            .toLowerCase();
        final ext = video
            ? 'mp4'
            : localAudioExtensions.contains(suffix)
            ? suffix!
            : mime == 'audio/mp4'
            ? 'm4a'
            : 'audio';
        final file = File('${stage.path}/download.$ext');
        final sink = file.openWrite();
        var received = 0;
        final total = length > 0 ? length : null;
        onProgress(0, total);
        try {
          await sink.addStream(
            body().map((chunk) {
              if (_cancelled) throw const DownloadCancelled();
              received += chunk.length;
              if (received > limit) {
                throw const LocalImportException(LocalImportIssue.tooLarge);
              }
              onProgress(received, total);
              return chunk;
            }),
          );
        } finally {
          await sink.close();
        }
        if (_cancelled) throw const DownloadCancelled();
        if (received == 0 || total != null && received != total) {
          throw const LocalImportException(LocalImportIssue.readFailed);
        }
        draft = await store.prepare(XFile(file.path), video: video);
        if (_cancelled) throw const DownloadCancelled();
        return draft;
      } finally {
        await reader.cancel();
      }
    } catch (_) {
      await draft?.dispose();
      rethrow;
    } finally {
      _client.close(force: true);
      if (!retained && await stage.exists()) {
        await stage.delete(recursive: true);
      }
    }
  }
}

class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

class DirectDownloadHttpFailure implements Exception {
  const DirectDownloadHttpFailure(this.status);
  final int status;
}
