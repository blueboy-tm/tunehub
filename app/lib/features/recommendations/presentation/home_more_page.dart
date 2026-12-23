import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/widgets/music_tiles.dart';
import '../../playback/application/playback_selection.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../application/home_feed.dart';
import '../application/related_tracks.dart';

/// Extended discovery rooted in the original shelf, never an unbounded
/// recommender chain. Related results preserve native identities and artwork.
class HomeMorePage extends ConsumerStatefulWidget {
  const HomeMorePage({
    super.key,
    required this.title,
    required this.initial,
    this.seeds = const [],
    this.anchorTracks = const [],
    this.familiar = const [],
    this.discoverArtists = false,
    this.closedCollection = false,
  });
  final String title;
  final List<MusicItem> initial, seeds, anchorTracks, familiar;
  final bool discoverArtists, closedCollection;

  @override
  ConsumerState<HomeMorePage> createState() => _HomeMorePageState();
}

class _HomeMorePageState extends ConsumerState<HomeMorePage> {
  late final List<MusicItem> _rows = [...widget.initial];
  late final List<MusicItem> _tracks = [
    ...widget.anchorTracks,
    if (!widget.discoverArtists) ...widget.initial,
  ];
  late final List<MusicItem> _anchors = [
    for (final item in [...widget.seeds, ...widget.anchorTracks.take(6)])
      if (item.kind == MusicKind.track) item,
  ];
  bool _loading = false, _exhausted = false;
  int _next = 0, _generation = 0, _requests = 0;

  @override
  void initState() {
    super.initState();
    if (widget.seeds.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_more());
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  bool get _canLoad =>
      widget.seeds.isNotEmpty &&
      !_exhausted &&
      _requests < 8 &&
      _rows.length < 50;

  Future<void> _more() async {
    if (_loading || !_canLoad || _anchors.isEmpty) return;
    final policy = ref.read(providerPolicyControllerProvider);
    final generation = ++_generation;
    bool stale() =>
        !mounted ||
        generation != _generation ||
        !identical(policy, ref.read(providerPolicyControllerProvider));
    setState(() => _loading = true);
    var added = 0;
    var unavailable = false;
    try {
      // Native radio enforces pacing between adjacent requests. Only
      // the original verified anchors are eligible for continuation.
      for (var attempt = 0; attempt < 2 && _requests < 8; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        if (stale()) return;
        final seed = _anchors[_next++ % _anchors.length];
        if (!seed.links.keys.any(policy.enabled.contains)) continue;
        _requests++;
        final clock = Stopwatch()..start();
        final rows = await ref
            .read(relatedTracksLoaderProvider)(seed, null, policy, [
              ...widget.seeds,
              ..._tracks,
            ], () => stale() || clock.elapsed > const Duration(seconds: 15))
            .timeout(const Duration(seconds: 16));
        if (stale()) return;
        if (rows is RelatedTracksResult &&
            rows.status == RelatedRecordingStatus.unavailable) {
          unavailable = true;
        }
        final newTracks = <MusicItem>[];
        for (final item in rows) {
          if (item.kind != MusicKind.track ||
              item.source['candidate'] == true ||
              (item.matchStatus?.startsWith('possible') ?? false) ||
              !(selectPlaybackSource(item, policy) != null ||
                  canDiscoverPlayback(item, policy)) ||
              [
                ...widget.seeds,
                ..._tracks,
                ...newTracks,
              ].any((old) => homeItemsMatch(item, old))) {
            continue;
          }
          newTracks.add(item);
        }
        final newRows = widget.discoverArtists
            ? homeDiscoveryArtists(
                [HomeTasteShelf(seed, newTracks)],
                [...widget.familiar, ..._rows],
              )
            : newTracks;
        setState(() {
          _tracks.addAll(newTracks);
          for (final item in newRows) {
            if (_rows.length >= 50) break;
            if (!_rows.any((old) => homeItemsMatch(item, old))) {
              _rows.add(item);
              added++;
            }
          }
        });
        if (added > 0) break;
      }
      if (!stale() && added == 0 && !unavailable) {
        setState(() => _exhausted = true);
      }
    } catch (_) {
      // A transient provider failure must not discard the existing shelf.
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final policy = ref.watch(providerPolicyControllerProvider);
    final visible = _rows
        .where(
          (item) =>
              item.links.keys.any(policy.enabled.contains) ||
              (widget.closedCollection &&
                  selectPlaybackSource(item, policy) != null),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: visible.length + 1,
              itemBuilder: (context, index) {
                if (index < visible.length) {
                  final item = visible[index];
                  return ItemTile(
                    key: ValueKey(item.links.values.firstOrNull ?? item.name),
                    item: item,
                    compact: true,
                    relatedPlayback:
                        !widget.closedCollection &&
                        item.kind == MusicKind.track,
                    playbackContext: widget.closedCollection ? visible : null,
                    playbackIndex: widget.closedCollection ? index : null,
                  );
                }
                if (widget.seeds.isEmpty) return const SizedBox.shrink();
                if (_loading) {
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: LinearProgressIndicator(),
                  );
                }
                if (_canLoad) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: OutlinedButton(
                      onPressed: _more,
                      child: Text(l.loadMore),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    l.homeNoMoreRecommendations,
                    textAlign: TextAlign.center,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class HomeChartPage extends StatelessWidget {
  const HomeChartPage({super.key, required this.chart});
  final MusicChart chart;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          chart.source == ChartSource.appleMusic
              ? l.recommendationsAppleChart(chart.region)
              : l.recommendationsListenBrainzChart,
        ),
      ),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: chart.items.length,
          itemBuilder: (context, index) {
            final track = chart.items[index];
            return ListTile(
              leading: Text(
                MaterialLocalizations.of(context).formatDecimal(track.rank),
              ),
              title: Text(track.title),
              subtitle: Text(track.artist),
              onTap: () =>
                  Navigator.pop(context, '${track.title} ${track.artist}'),
            );
          },
        ),
      ),
    );
  }
}
