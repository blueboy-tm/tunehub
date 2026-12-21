import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../app/dependencies.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../domain/library_entry.dart';
import '../domain/pasted_track_link.dart';

typedef ImportTrackLink =
    Future<MusicItem?> Function(
      LibraryReference reference,
      CancellationToken cancellation,
    );

final importTrackLinkProvider = Provider<ImportTrackLink>((ref) {
  return (reference, cancellation) async {
    final discovery = ref.read(discoveryProvider);
    final policy = ref.read(providerPolicyControllerProvider);
    if (!policy.enabled.contains(reference.provider)) return null;
    final generation = discovery.policyGeneration;
    final engine = discovery.engineFor();
    final provider = engine.providers
        .whereType<DetailProvider>()
        .where((adapter) => adapter.platform == reference.provider)
        .firstOrNull;
    if (provider == null) return null;
    bool stillValid() {
      cancellation.check();
      return ref.mounted && discovery.policyGeneration == generation;
    }

    final exact = MusicItem(
      kind: MusicKind.track,
      name: reference.url,
      links: {reference.provider: reference.url},
    );
    // Read the exact page before searching for equivalents. A URL or the
    // user's free text is not evidence for a track title or identity.
    final sample = await provider
        .fetchDetail(
          exact,
          reference.url,
          const DetailOptions(
            trackLimit: 5,
            expandAlbums: 0,
            resolveMissing: false,
            resolveRelatedArtists: false,
            youtubeMetadataBudget: 0,
          ),
        )
        .timeout(engine.timeout);
    if (!stillValid()) return null;
    final root = sample.root;
    if (root.kind != MusicKind.track.plural ||
        root.platform != reference.provider ||
        root.tentative ||
        parsePastedTrackLink(root.url)?.key != reference.key ||
        root.title.trim().isEmpty ||
        root.title == reference.url) {
      return null;
    }

    final seed = MusicItem(
      kind: MusicKind.track,
      name: root.title,
      artists: root.artists,
      links: {reference.provider: reference.url},
      source: {
        if (root.durationMs != null) 'duration_ms': root.durationMs,
        if (root.isrc.isNotEmpty) 'isrc': root.isrc,
        if (root.artwork.isNotEmpty)
          'artwork': {root.platform: observedArtwork(root)},
      },
    );
    final identity = await engine.resolveIdentity(
      seed,
      knownSamples: {reference.url: sample},
      searchKnownProviders: false,
      cancellation: cancellation,
    );
    if (!stillValid()) return null;
    if (identity.links[reference.provider] != reference.url) return seed;
    final catalog = await engine.previewCatalog(
      identity,
      cancellation: cancellation,
    );
    if (!stillValid()) return null;
    discovery.registerIdentity(identity, anchor: discovery.keyFor(seed));
    return catalog.item;
  };
});
