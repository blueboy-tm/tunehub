import 'package:tunehub_core/tunehub_core.dart';

/// Display data for a candidate outside the track's verified links.
class PossibleSourceView {
  final String provider, id, url, title, reason, videoType;
  final String? searchVideoType;
  final List<String> artists;
  final List<Json> artwork;
  final int? durationMs;

  PossibleSourceView.fromCandidate(PossibleTrackSource candidate)
    : provider = candidate.track.platform,
      id = candidate.track.id,
      url = candidate.track.url,
      title = candidate.track.title,
      reason = candidate.reason,
      videoType = candidate.track.videoType,
      searchVideoType = candidate.searchVideoType,
      artists = List.unmodifiable(candidate.track.artists),
      artwork = List.unmodifiable(observedArtwork(candidate.track)),
      durationMs = candidate.track.durationMs;
}
