/// Conservative decoder policy, not a hardware probe. Unknown devices
/// get the safe common subset; native readiness remains authoritative.
enum QualityPreference { best, balanced, dataSaver }

class DevicePlaybackProfile {
  const DevicePlaybackProfile({
    required this.audioCodecs,
    required this.videoCodecs,
    required this.maxVideoHeight,
  });
  final Set<String> audioCodecs, videoCodecs;
  final int maxVideoHeight;

  static const conservative = DevicePlaybackProfile(
    audioCodecs: {'AAC', 'MP3', 'Opus', 'Vorbis', 'FLAC', 'ALAC', 'PCM'},
    videoCodecs: {'H.264'}, maxVideoHeight: 720,
  );
  static const desktop = DevicePlaybackProfile(
    audioCodecs: {'AAC', 'MP3', 'Opus', 'Vorbis', 'FLAC', 'ALAC', 'PCM', 'Dolby Digital'},
    videoCodecs: {'H.264', 'VP8', 'VP9'}, maxVideoHeight: 1080,
  );

  // Untyped HLS audio may be tried on the existing native path; readiness,
  // DRM and format validation still apply. Unknown direct codecs are excluded.
  bool supportsAudio(String? codec, {required bool hls}) =>
      codec == null ? hls : audioCodecs.contains(codec);

  bool supportsVideo(String codec, int height) =>
      height > 0 && height <= maxVideoHeight && videoCodecs.contains(codec);
}

QualityPreference parseQualityPreference(Object? value) =>
    QualityPreference.values.where((p) => p.name == value).firstOrNull ??
        QualityPreference.best;
