import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/features/discovery/application/possible_source_view.dart';
import '../domain/playback_backend.dart';
import 'playback_selection.dart';

/// Supplied by the composition root. Both detail and playback acquire the
/// same registry entry; tests can inject an isolated fixture.
typedef PlaybackDiscoveryEntry = DetailEntry? Function(MusicItem item);
final playbackDiscoveryEntryProvider = Provider<PlaybackDiscoveryEntry?>((ref) => null);

enum SourceAvailability { metadataOnly, unknown, checking, active, completed, unavailable }

/// Recording proof and media availability are deliberately separate.
/// No media URLs, format credentials or native players live in this model.
class PlaybackDiscoveryView {
  const PlaybackDiscoveryView({this.item, this.running = false,
    this.finding = false, this.exhausted = false, this.possibleSources = const []});
  final MusicItem? item;
  final bool running, finding, exhausted;
  final List<PossibleSourceView> possibleSources;

  bool matches(PlaybackRequest? request) {
    final track = item;
    return request != null && !request.possible && track != null &&
        matchesPlaybackRow(track, request);
  }

  SourceAvailability availability(String provider, PlaybackView playback, {String? url}) {
    if (provider == 'Spotify') return SourceAvailability.metadataOnly;
    final current = playback.request?.source;
    if (current != null && current.provider == provider &&
        (url ?? item?.links[provider]) == current.url) {
      if (playback.phase == PlaybackPhase.failed) return SourceAvailability.unavailable;
      if (playback.loading) return SourceAvailability.checking;
      if (playback.phase == PlaybackPhase.completed) return SourceAvailability.completed;
      if (playback.phase == PlaybackPhase.active && playback.snapshot.ready) return SourceAvailability.active;
    }
    return SourceAvailability.unknown;
  }
}

final playbackDiscoveryProvider =
    NotifierProvider<PlaybackDiscoveryState, PlaybackDiscoveryView>(PlaybackDiscoveryState.new);

class PlaybackDiscoveryState extends Notifier<PlaybackDiscoveryView> {
  @override
  PlaybackDiscoveryView build() => const PlaybackDiscoveryView();
  void publish(PlaybackDiscoveryView view) => state = view;
}
