import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import '../../media_extraction/application/media_extractor.dart';
import '../../library/domain/local_track_reference.dart';
import '../../library/domain/library_entry.dart';
import '../../library/domain/local_track_attachment.dart';
import '../../library/domain/pasted_track_link.dart';
import '../../media_extraction/domain/extracted_media.dart';
import '../domain/playback_backend.dart';
import '../domain/quality_policy.dart';

bool canPlaySource(String provider, String link, Set<String> enabled) {
  if (provider == localTrackProvider) return localTrackKey(link) != null;
  final uri = Uri.tryParse(link);
  return enabled.contains(provider) &&
      uri != null &&
      isSupportedSource(uri, provider);
}

/// Use existing primary links. A selected SoundCloud-only row can play its
/// exact upload even when its artist credit has not been corroborated.
PlaybackSource? selectPlaybackSource(MusicItem item, ProviderSelection policy) {
  if (item.kind != MusicKind.track) return null;
  if (item.source['candidate'] == true) {
    final soundCloud = item.links['SC'];
    if (item.links.length != 1 ||
        soundCloud == null ||
        !canPlaySource('SC', soundCloud, policy.enabled)) {
      return null;
    }
    return PlaybackSource('SC', soundCloud);
  }
  final local = item.links[localTrackProvider];
  if (local != null && localTrackKey(local) != null) {
    return PlaybackSource(localTrackProvider, local);
  }
  for (final provider in policy.priority) {
    final link = item.links[provider];
    if (link != null && canPlaySource(provider, link, policy.enabled)) {
      return PlaybackSource(provider, link);
    }
  }
  return null;
}

/// Only primary exact links of the current recording are candidates.
/// A caller must pass the committed or anchor-compatible projected item.
List<PlaybackSource> verifiedPlaybackSources(
  MusicItem item,
  ProviderSelection policy,
) =>
    item.kind != MusicKind.track ||
        item.source['candidate'] == true ||
        (item.matchStatus?.startsWith('possible') ?? false)
    ? const []
    : [
        for (final provider in [localTrackProvider, ...policy.priority])
          if (item.links[provider] case final String url)
            if (canPlaySource(provider, url, policy.enabled))
              PlaybackSource(provider, url),
      ];

/// The same stored asset may be an attachment for multiple recordings.
/// Only a standalone local track is identified by its file reference alone.
bool sharesPlaybackIdentity(MusicItem first, MusicItem second) {
  if (first.kind != MusicKind.track || second.kind != MusicKind.track) {
    return false;
  }
  final firstLocalOnly =
      first.links.length == 1 && first.links.containsKey(localTrackProvider);
  final secondLocalOnly =
      second.links.length == 1 && second.links.containsKey(localTrackProvider);
  if (firstLocalOnly || secondLocalOnly) {
    return firstLocalOnly &&
        secondLocalOnly &&
        first.links[localTrackProvider] == second.links[localTrackProvider];
  }
  return first.links.entries.any(
    (link) =>
        link.key != localTrackProvider && second.links[link.key] == link.value,
  );
}

bool matchesPlaybackRow(MusicItem row, PlaybackRequest? request) {
  if (request == null || row.kind != MusicKind.track) return false;
  final source = request.source;
  if (source.provider == localTrackProvider) {
    return sharesPlaybackIdentity(row, request.item);
  }
  return row.links[source.provider] == source.url ||
      !request.possible &&
          row.links.containsKey(localTrackProvider) &&
          sharesPlaybackIdentity(row, request.item);
}

/// Exact enabled primary URL overlap, not title or artwork. Used by the
/// source picker to scope a session to a selected item.
bool samePlaybackRecording(
  MusicItem first,
  MusicItem second,
  ProviderSelection policy,
) =>
    first.kind == MusicKind.track &&
    second.kind == MusicKind.track &&
    first.source['candidate'] != true &&
    second.source['candidate'] != true &&
    !(first.matchStatus?.startsWith('possible') ?? false) &&
    !(second.matchStatus?.startsWith('possible') ?? false) &&
    sharesPlaybackIdentity(first, second) &&
    first.links.entries.any(
      (link) =>
          (link.key == localTrackProvider
              ? first.links.length == 1 && second.links.length == 1
              : policy.enabled.contains(link.key) ||
                    first.links[localTrackProvider] != null &&
                        first.links[localTrackProvider] ==
                            second.links[localTrackProvider]) &&
          second.links[link.key] == link.value,
    );

/// Duration agreement is necessary, not proof of recording identity.
/// Unknown or materially different timelines require an explicit restart.
bool compatiblePlaybackTimeline(
  PlaybackSnapshot previous,
  PlaybackSnapshot next,
) =>
    previous.duration > Duration.zero &&
    next.duration > Duration.zero &&
    (previous.duration - next.duration).inMilliseconds.abs() <= 1000 &&
    previous.position <= next.duration;

/// A known enabled reference is required; no global name-only search.
/// Explicit candidates are never resolved into a different recording.
bool canResolvePlaybackMetadata(MusicItem item, ProviderSelection policy) =>
    item.kind == MusicKind.track &&
    item.source['candidate'] != true &&
    !(item.matchStatus?.startsWith('possible') ?? false) &&
    item.links.keys.any(policy.enabled.contains) &&
    policy.enabled.any((p) => !item.links.containsKey(p));

bool canDiscoverPlayback(MusicItem item, ProviderSelection policy) =>
    canResolvePlaybackMetadata(item, policy) &&
    const {
      'YM',
      'Y',
      'SC',
    }.any((p) => policy.enabled.contains(p) && !item.links.containsKey(p));

/// Downloads from an unverified candidate belong to the exact playing
/// provider page, not the original queue recording or another candidate.
typedef QualityDownloadTarget = ({
  MusicItem item,
  LibraryReference anchor,
  bool separate,
});

QualityDownloadTarget? qualityDownloadTargetFor(PlaybackRequest request) {
  final source = request.source;
  final item = request.item;
  if (item.kind != MusicKind.track ||
      !const {'YM', 'Y', 'SC'}.contains(source.provider)) {
    return null;
  }
  // The same validated parser used for manual link import canonicalizes
  // tracking/query variations without following any redirect.
  final anchor = parsePastedTrackLink(source.url);
  final itemLink = item.links[source.provider];
  if (anchor == null ||
      anchor.provider != source.provider ||
      itemLink == null ||
      parsePastedTrackLink(itemLink)?.key != anchor.key) {
    return null;
  }
  if (!request.possible &&
      attachmentAnchors(item).any((a) => a.key == anchor.key)) {
    return (item: item, anchor: anchor, separate: false);
  }
  final artwork = item.source['artwork'];
  final exactArtwork = artwork is Map ? artwork[source.provider] : null;
  // Strip all other links, candidate flags, aliases and any identity evidence.
  // The exact page can be saved in its own right; no cross-source promotion.
  final isolated = MusicItem(
    kind: MusicKind.track,
    name: item.name,
    artists: item.artists,
    links: {anchor.provider: anchor.url},
    source: {
      if (exactArtwork != null) 'artwork': {anchor.provider: exactArtwork},
    },
  );
  return (item: isolated, anchor: anchor, separate: true);
}

/// An eligible rendition and, for a video-only source, its matching audio
/// from the same extraction. Each stream is relayed independently.
class PlaybackVariant {
  final PlaybackQuality quality;
  final MediaFormat format;
  final MediaFormat? audio;

  const PlaybackVariant(this.quality, this.format, {this.audio});

  bool needsRefresh(DateTime now) =>
      format.needsRefresh(now) || audio?.needsRefresh(now) == true;

  bool matches(PlaybackVariant other) =>
      quality.mode == other.quality.mode &&
      quality.height == other.quality.height &&
      quality.codec == other.quality.codec &&
      (format.id.isNotEmpty && format.id == other.format.id ||
          format.url == other.format.url) &&
      format.protocol == other.format.protocol &&
      (audio == null) == (other.audio == null);
}

MediaFormat? selectPlaybackFormat(ExtractedMedia media, DateTime now) =>
    playbackVariants(media, now, video: false).firstOrNull?.format;

List<PlaybackVariant> playbackVariants(
  ExtractedMedia media,
  DateTime now, {
  required bool video,
  DevicePlaybackProfile profile = DevicePlaybackProfile.conservative,
  QualityPreference preference = QualityPreference.best,
}) {
  if (media.cookieFile != null || _drm(media.raw['has_drm'])) return const [];
  final formats = media.formats.where((f) => _playable(f, now)).toList();
  final audioOnly =
      formats
          .where(
            (f) =>
                f.kind == MediaFormatKind.audio &&
                _hasAudio(f) &&
                profile.supportsAudio(_audioCodec(f), hls: f.isHls),
          )
          .toList()
        ..sort(_compareAudio);
  final fallbackAudio =
      formats
          .where(
            (f) =>
                f.kind == MediaFormatKind.combined &&
                _hasAudio(f) &&
                profile.supportsAudio(_audioCodec(f), hls: f.isHls),
          )
          .toList()
        ..sort(
          (a, b) => (_bitrate(a, audio: false) ?? double.infinity).compareTo(
            _bitrate(b, audio: false) ?? double.infinity,
          ),
        );

  final audioFormats = audioOnly.isNotEmpty ? audioOnly : fallbackAudio.take(1);
  final variants = [
    for (final f in audioFormats)
      PlaybackVariant(
        PlaybackQuality(
          mode: PlaybackMode.audio,
          codec: _audioCodec(f),
          bitrate: _bitrate(f, audio: true),
          hls: f.isHls,
          renditionId: _stableRenditionId(f),
        ),
        f,
      ),
  ];
  final preferredAudio = preferQuality(
    _distinguishRenditions(variants),
    preference,
  );
  if (!video) return preferredAudio;

  final directAudio = preferredAudio
      .map((v) => v.format)
      .where((f) => f.kind == MediaFormatKind.audio && !f.isHls)
      .firstOrNull;
  final videos = <PlaybackVariant>[];
  for (final f in formats) {
    final codec = _videoCodec(f);
    final height = f.raw['height'];
    if (codec == null ||
        height is! int ||
        !profile.supportsVideo(codec, height)) {
      continue;
    }
    final separate =
        f.kind == MediaFormatKind.video && !f.isHls && directAudio != null;
    if (!separate &&
        !(f.kind == MediaFormatKind.combined &&
            _hasAudio(f) &&
            profile.supportsAudio(_audioCodec(f), hls: f.isHls))) {
      continue;
    }
    videos.add(
      PlaybackVariant(
        PlaybackQuality(
          mode: PlaybackMode.video,
          codec: codec,
          bitrate: _bitrate(f, audio: false),
          height: height,
          hls: f.isHls,
          renditionId: _stableRenditionId(f),
        ),
        f,
        audio: separate ? directAudio : null,
      ),
    );
  }
  videos.sort((a, b) {
    final height = b.quality.height!.compareTo(a.quality.height!);
    if (height != 0) return height;
    final combined = (a.audio == null ? 0 : 1).compareTo(
      b.audio == null ? 0 : 1,
    );
    if (combined != 0) return combined;
    return (b.quality.bitrate ?? 0).compareTo(a.quality.bitrate ?? 0);
  });
  final heights = <int>{};
  return [
    ...preferredAudio,
    ...preferQuality(
      _distinguishRenditions(
        videos.where((v) => heights.add(v.quality.height!)).toList(),
      ),
      preference,
    ),
  ];
}

String? _stableRenditionId(MediaFormat format) =>
    RegExp(r'^[A-Za-z0-9_.-]{1,48}$').hasMatch(format.id)
    ? (format.isHls ? format.id : 'direct:${format.id}')
    : null;

List<PlaybackVariant> _distinguishRenditions(List<PlaybackVariant> variants) {
  bool sameLabel(PlaybackQuality a, PlaybackQuality b) =>
      a.mode == b.mode &&
      a.codec == b.codec &&
      a.bitrate?.round() == b.bitrate?.round() &&
      a.height == b.height &&
      a.hls == b.hls;
  return [
    for (final v in variants)
      if (variants
              .where((other) => sameLabel(v.quality, other.quality))
              .length >
          1)
        PlaybackVariant(
          PlaybackQuality(
            mode: v.quality.mode,
            codec: v.quality.codec,
            bitrate: v.quality.bitrate,
            height: v.quality.height,
            hls: v.quality.hls,
            renditionId: v.quality.renditionId,
            distinguishRendition: true,
            downloadEligible:
                v.quality.renditionId != null &&
                variants
                        .where(
                          (other) =>
                              sameLabel(v.quality, other.quality) &&
                              v.quality.renditionId ==
                                  other.quality.renditionId,
                        )
                        .length ==
                    1,
          ),
          v.format,
          audio: v.audio,
        )
      else
        v,
  ];
}

/// Rank only known eligible choices; the preference is not a hard bandwidth
/// guarantee. If no candidate fits, choose the lowest known eligible cost,
/// then unknown metadata in its existing deterministic order.
List<PlaybackVariant> preferQuality(
  List<PlaybackVariant> variants,
  QualityPreference preference,
) {
  if (preference == QualityPreference.best || variants.length < 2) {
    return variants;
  }
  final audio = variants.first.quality.mode == PlaybackMode.audio;
  final cap = audio
      ? (preference == QualityPreference.balanced ? 160 : 96)
      : (preference == QualityPreference.balanced ? 720 : 360);
  num? cost(PlaybackVariant v) => audio ? v.quality.bitrate : v.quality.height;
  final preferred = variants
      .where((v) => cost(v) != null && cost(v)! <= cap)
      .firstOrNull;
  // Stable fallback: ties retain the best-quality ranking.
  PlaybackVariant? lowest;
  for (final variant in variants) {
    final rate = cost(variant);
    if (rate != null && (lowest == null || rate < cost(lowest)!)) {
      lowest = variant;
    }
  }
  final first = preferred ?? lowest ?? variants.first;
  return [first, ...variants.where((v) => !identical(v, first))];
}

bool _playable(MediaFormat format, DateTime now) =>
    format.url.scheme == 'https' &&
    format.url.port == 443 &&
    !_drm(format.raw['has_drm']) &&
    !format.isPreview &&
    !format.needsRefresh(now) &&
    const {
      null,
      'aac',
      'flac',
      'm4a',
      'm4v',
      'm3u8',
      'mkv',
      'mov',
      'mp3',
      'mp4',
      'mpegts',
      'ogg',
      'opus',
      'ts',
      'wav',
      'weba',
      'webm',
    }.contains(format.extension) &&
    const {
      'https',
      'http',
      'm3u8',
      'm3u8_native',
      null,
    }.contains(format.protocol) &&
    (format.isHls ||
        format.raw['fragments'] == null ||
        (format.raw['fragments'] is List &&
            (format.raw['fragments'] as List).isEmpty));

bool _drm(Object? value) => value != null && value != false;

bool _hasAudio(MediaFormat f) =>
    _audioCodec(f) != null || (f.isHls && f.raw['acodec'] == null);

String? _audioCodec(MediaFormat f) => switch (f.raw['acodec']) {
  'opus' => 'Opus',
  'vorbis' => 'Vorbis',
  'flac' => 'FLAC',
  'alac' => 'ALAC',
  final String codec when codec.startsWith('pcm_') => 'PCM',
  'mp3' => 'MP3',
  'ac3' || 'eac3' => 'Dolby Digital',
  'aac' => 'AAC',
  final String codec when codec.startsWith('mp4a.40.') => 'AAC',
  _ => null,
};

String? _videoCodec(MediaFormat f) => switch (f.raw['vcodec']) {
  'h264' => 'H.264',
  'vp8' => 'VP8',
  'vp9' => 'VP9',
  'av1' => 'AV1',
  final String codec
      when codec.startsWith('avc1.') || codec.startsWith('avc3.') =>
    'H.264',
  final String codec when codec.startsWith('vp09.') => 'VP9',
  final String codec when codec.startsWith('av01.') => 'AV1',
  _ => null,
};

num? _bitrate(MediaFormat f, {required bool audio}) {
  final rate = audio
      ? f.raw['abr'] ?? (f.kind == MediaFormatKind.audio ? f.raw['tbr'] : null)
      : f.raw['tbr'];
  return rate is num && rate.isFinite && rate > 0 ? rate : null;
}

int _compareAudio(MediaFormat a, MediaFormat b) {
  double score(MediaFormat format) {
    final rate = _bitrate(format, audio: true)?.toDouble() ?? 0;
    // Approximate codec efficiency for otherwise comparable lossy renditions.
    return switch (_audioCodec(format)) {
      'FLAC' || 'ALAC' || 'PCM' => 1000 + rate,
      'Opus' => rate * 1.25,
      'AAC' || 'Vorbis' => rate * 1.1,
      _ => rate,
    };
  }

  final quality = score(b).compareTo(score(a));
  if (quality != 0) return quality;
  final direct = (a.isHls ? 1 : 0).compareTo(b.isHls ? 1 : 0);
  return direct != 0 ? direct : a.id.compareTo(b.id);
}
