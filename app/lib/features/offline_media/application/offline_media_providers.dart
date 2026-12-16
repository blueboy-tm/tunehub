import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/offline_media_store.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../../library/application/saved_items_controller.dart';
import 'network_availability.dart';
import '../domain/offline_media.dart';

final offlineMediaStoreProvider = Provider<OfflineMediaStore?>((_) => null);

final offlineAssetsProvider = FutureProvider<List<OfflineAsset>>(
  (ref) async => await ref.watch(offlineMediaStoreProvider)?.list() ?? const [],
);

final offlineCatalogProvider = Provider<Map<String, OfflineCatalog>>(
  (_) => const {},
);

typedef OfflineTransfer = ({
  OfflineSelection? selection,
  int received,
  int total,
  bool active,
  bool failed,
});

final offlineTransferProvider =
    NotifierProvider<OfflineTransferController, OfflineTransfer>(
      OfflineTransferController.new,
    );

class OfflineTransferController extends Notifier<OfflineTransfer> {
  @override
  OfflineTransfer build() =>
      (selection: null, received: 0, total: 0, active: false, failed: false);

  Future<void> download(OfflineSelection selection) async {
    if (state.active) return;
    final store = ref.read(offlineMediaStoreProvider);
    final catalog = ref.read(
      offlineCatalogProvider,
    )[selection.reference.provider];
    if (store == null ||
        catalog == null ||
        !ref
            .read(providerPolicyControllerProvider)
            .enabled
            .contains(selection.reference.provider) ||
        ref.read(offlineNavigationProvider).value == true ||
        ref
                .read(librarySnapshotProvider)
                .asData
                ?.value
                ?.entryFor(selection.reference) ==
            null) {
      return;
    }
    state = (
      selection: selection,
      received: 0,
      total: 0,
      active: true,
      failed: false,
    );
    try {
      await store.download(
        selection,
        catalog,
        permitted: () =>
            ref.mounted &&
            ref
                .read(providerPolicyControllerProvider)
                .enabled
                .contains(selection.reference.provider) &&
            ref.read(offlineNavigationProvider).value != true,
        progress: (received, total) {
          if (ref.mounted) {
            state = (
              selection: selection,
              received: received,
              total: total,
              active: true,
              failed: false,
            );
          }
        },
      );
      if (ref.mounted) {
        ref.invalidate(offlineAssetsProvider);
        state = build();
      }
    } on OfflineCancelled {
      if (ref.mounted) state = build();
    } catch (_) {
      if (ref.mounted) {
        state = (
          selection: selection,
          received: state.received,
          total: state.total,
          active: false,
          failed: true,
        );
      }
    }
  }

  void cancel() => ref.read(offlineMediaStoreProvider)?.cancel();

  Future<void> retry() async {
    final selection = state.selection;
    if (selection != null && state.failed) await download(selection);
  }
}
