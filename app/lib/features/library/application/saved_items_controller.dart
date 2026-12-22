import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../app/dependencies.dart';
import '../../../core/provider_policy/provider_selection.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../domain/library_entry.dart';
import '../domain/local_track_reference.dart';
import 'library_dependencies.dart';
import 'local_track_provider.dart';

/// A single durable snapshot shared by all save controls. Identity updates
/// from the existing registry are emitted by the repository as well.
final librarySnapshotProvider = StreamProvider<LibrarySnapshot?>((ref) {
  final repository = ref.watch(libraryRepositoryProvider);
  return repository?.watch() ?? Stream<LibrarySnapshot?>.value(null);
}, retry: (_, _) => null);

/// Select just one explicit page, never infer equivalence from a row's links.
/// The current player may pin its actual provider instead of the policy order.
LibraryReference? savedItemReference(
  MusicItem item,
  ProviderSelection policy, {
  String? preferredProvider,
}) {
  final local = item.links[localTrackProvider];
  if (item.kind == MusicKind.track &&
      item.links.length == 1 &&
      local != null &&
      localTrackKey(local) != null &&
      (preferredProvider == null || preferredProvider == localTrackProvider)) {
    return LibraryReference(item.kind, localTrackProvider, local);
  }
  final provenance = item.source['link_provenance'];
  final providers =
      preferredProvider == null || preferredProvider == localTrackProvider
      ? policy.priority
      : [preferredProvider];
  for (final provider in providers) {
    final url = item.links[provider];
    if (url == null ||
        !policy.enabled.contains(provider) ||
        (provenance is Map && provenance[provider] == 'shared_id_alias')) {
      continue;
    }
    try {
      return LibraryReference(item.kind, provider, url);
    } on FormatException {
      // Unsupported URLs are not safe durable references.
    }
  }
  return null;
}

/// Both destinations project reference-only rows. Preserve the already shown
/// cover in the exact-page cache before a repository publishes its new row.
void rememberCollectionTrackArtwork(
  Ref ref,
  MusicItem item,
  LibraryReference reference,
) {
  if (item.kind != MusicKind.track || item.source['artwork'] is! Map) return;
  ref
      .read(discoveryProvider)
      .rememberPresentedTrackArtwork(item, reference.provider, reference.url);
}

final savedItemsControllerProvider =
    NotifierProvider<SavedItemsController, bool>(SavedItemsController.new);

/// Commands are explicit desired states rather than blind toggles. No provider
/// requests, no optimistic success, and no writes based on stale group IDs.
class SavedItemsController extends Notifier<bool> {
  @override
  bool build() => false;

  Future<void> setSaved(
    MusicItem item,
    LibraryReference expected, {
    required bool saved,
    String? preferredProvider,
  }) async {
    if (state) return;
    final repository = ref.read(libraryRepositoryProvider);
    final policy = ref.read(providerPolicyControllerProvider);
    final current = savedItemReference(
      item,
      policy,
      preferredProvider: preferredProvider,
    );
    if (repository == null || current?.key != expected.key) {
      throw StateError('Library reference is no longer selectable');
    }
    state = true;
    try {
      if (saved) {
        rememberCollectionTrackArtwork(ref, item, expected);
        // Persist the selected page, not a possible cross-provider identity.
        Future<void> save() async {
          await repository.save(
            MusicItem(
              kind: item.kind,
              name: item.name,
              artists: item.artists,
              links: {expected.provider: expected.url},
            ),
            expected.provider,
            enabled: expected.provider == localTrackProvider
                ? {...policy.enabled, localTrackProvider}
                : policy.enabled,
          );
        }

        if (expected.provider == localTrackProvider) {
          final store = await ref.read(localTrackStoreProvider.future);
          await store.serializeAssetMutation(() async {
            if (await store.mediaFor(expected.url) == null) {
              throw StateError('Local file is unavailable');
            }
            await save();
          });
        } else {
          await save();
        }
      } else {
        await repository.removeReference(expected);
      }
    } finally {
      if (ref.mounted) state = false;
    }
  }
}
