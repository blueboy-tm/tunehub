import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/theme/app_icons.dart';
import '../../../shared/navigation/navigation.dart';
import '../../playback/application/playback_controller.dart';
import '../../playback/domain/playback_backend.dart';
import '../application/offline_media_providers.dart';
import '../domain/offline_media.dart';
import '../application/network_availability.dart';
import '../../library/application/saved_items_controller.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../../library/domain/library_entry.dart';
import 'package:tunehub_core/tunehub_core.dart';

class OfflineMediaButton extends ConsumerWidget {
  const OfflineMediaButton({super.key, this.trackOnly = false});
  final bool trackOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(offlineMediaStoreProvider) == null) {
      return const SizedBox.shrink();
    }
    final l = AppLocalizations.of(context)!;
    final source = trackOnly
        ? ref.watch(
            playbackControllerProvider.select((view) => view.request?.source),
          )
        : null;
    if (trackOnly && source == null) return const SizedBox.shrink();
    final assets = ref.watch(offlineAssetsProvider).asData?.value ?? const [];
    final catalog = source == null
        ? null
        : ref.watch(offlineCatalogProvider)[source.provider];
    LibraryReference? reference;
    if (source != null &&
        catalog != null &&
        ref.watch(offlineNavigationProvider).value != true &&
        ref
            .watch(providerPolicyControllerProvider)
            .enabled
            .contains(source.provider)) {
      try {
        final candidate = LibraryReference(
          MusicKind.track,
          source.provider,
          source.url,
        );
        if (ref
                .watch(librarySnapshotProvider)
                .asData
                ?.value
                ?.entryFor(candidate) !=
            null) {
          reference = candidate;
        }
      } on FormatException {
        // Only public durable track references can be downloaded.
      }
    }
    final savedReference = reference;
    final hasSaved =
        trackOnly &&
        assets.any(
          (asset) =>
              asset.selection.reference.provider == source?.provider &&
              asset.selection.reference.url == source?.url,
        );
    return IconButton(
      tooltip: hasSaved ? l.offlineAvailable : l.offlineMedia,
      icon: Icon(hasSaved ? AppIcons.checkCircle : AppIcons.downloadSimple),
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => OfflineMediaPage(
            provider: source?.provider,
            sourcePage: source?.url,
            downloadReference: savedReference,
          ),
        ),
      ),
    );
  }
}

class OfflineMediaPage extends ConsumerWidget {
  const OfflineMediaPage({
    super.key,
    this.provider,
    this.sourcePage,
    this.player,
    this.downloadReference,
  });
  final LibraryReference? downloadReference;
  final Widget? player;
  final String? provider;
  final String? sourcePage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final result = ref.watch(offlineAssetsProvider);
    final transfer = ref.watch(offlineTransferProvider);
    final active = ref.watch(
      playbackControllerProvider.select((view) => view.request?.offlineAssetId),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(l.offlineMedia),
        actions: [
          if (downloadReference != null)
            IconButton(
              tooltip: l.offlineDownload,
              icon: const Icon(AppIcons.downloadSimple),
              onPressed: transfer.active
                  ? null
                  : () async {
                      final reference = downloadReference!;
                      final catalog = ref.read(
                        offlineCatalogProvider,
                      )[reference.provider];
                      if (catalog == null) return;
                      try {
                        final versions =
                            (await catalog.availableVersions(reference))
                                .where(
                                  (version) =>
                                      version.reference.key == reference.key,
                                )
                                .toList();
                        if (!context.mounted) return;
                        if (versions.isEmpty) {
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            SnackBar(content: Text(l.offlineNoGrant)),
                          );
                          return;
                        }
                        final chosen =
                            await showModalBottomSheet<OfflineSelection>(
                              context: context,
                              useSafeArea: true,
                              builder: (sheet) => ListView(
                                shrinkWrap: true,
                                children: [
                                  for (final version in versions)
                                    ListTile(
                                      leading: Icon(
                                        version.mode == PlaybackMode.video
                                            ? AppIcons.videoCamera
                                            : AppIcons.musicNote,
                                      ),
                                      title: Text(version.variant),
                                      onTap: () =>
                                          Navigator.pop(sheet, version),
                                    ),
                                ],
                              ),
                            );
                        if (chosen != null && context.mounted) {
                          await ref
                              .read(offlineTransferProvider.notifier)
                              .download(chosen);
                        }
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            SnackBar(content: Text(l.offlineUnavailable)),
                          );
                        }
                      }
                    },
            ),
          if (player != null)
            IconButton(
              tooltip: l.settings,
              icon: const Icon(AppIcons.settings),
              onPressed: () => openAppPage(context, AppPage.settings),
            ),
        ],
      ),
      bottomNavigationBar: player,
      body: SafeArea(
        child: Column(
          children: [
            if (transfer.active || transfer.failed)
              ListTile(
                title: Text(transfer.selection?.title ?? l.offlineMedia),
                subtitle: transfer.failed
                    ? Text(l.offlineUnavailable)
                    : LinearProgressIndicator(
                        value: transfer.total > 0
                            ? transfer.received / transfer.total
                            : null,
                      ),
                trailing: TextButton(
                  onPressed: transfer.active
                      ? ref.read(offlineTransferProvider.notifier).cancel
                      : ref.read(offlineTransferProvider.notifier).retry,
                  child: Text(transfer.active ? l.cancel : l.retry),
                ),
              ),
            Expanded(
              child: result.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => Center(
                  child: TextButton(
                    onPressed: () => ref.invalidate(offlineAssetsProvider),
                    child: Text(l.retry),
                  ),
                ),
                data: (all) {
                  final assets = all
                      .where(
                        (asset) =>
                            provider == null ||
                            (asset.selection.reference.provider == provider &&
                                asset.selection.reference.url == sourcePage),
                      )
                      .toList();
                  if (assets.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          l.offlineNoMedia,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    );
                  }
                  return ListView.builder(
                    itemCount: assets.length,
                    itemBuilder: (context, index) {
                      final asset = assets[index];
                      final video = asset.selection.mode == PlaybackMode.video;
                      return ListTile(
                        key: ValueKey(asset.id),
                        selected: active == asset.id,
                        leading: Icon(
                          video ? AppIcons.videoCamera : AppIcons.musicNote,
                        ),
                        title: Text(
                          asset.selection.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${video ? l.video : l.qualityMusic} · ${asset.selection.variant}',
                        ),
                        onTap: () async {
                          try {
                            await ref
                                .read(playbackControllerProvider.notifier)
                                .playOffline(asset.id);
                          } catch (_) {
                            if (context.mounted) {
                              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                SnackBar(content: Text(l.offlineUnavailable)),
                              );
                            }
                          }
                        },
                        trailing: IconButton(
                          tooltip: l.offlineRemove,
                          icon: const Icon(AppIcons.trash),
                          onPressed: active == asset.id
                              ? null
                              : () async {
                                  final removed = await showDialog<bool>(
                                    context: context,
                                    builder: (dialog) => AlertDialog(
                                      title: Text(l.offlineRemove),
                                      content: Text(asset.selection.title),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(dialog, false),
                                          child: Text(l.cancel),
                                        ),
                                        FilledButton(
                                          onPressed: () =>
                                              Navigator.pop(dialog, true),
                                          child: Text(l.confirm),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (removed != true ||
                                      !context.mounted ||
                                      ref
                                              .read(playbackControllerProvider)
                                              .request
                                              ?.offlineAssetId ==
                                          asset.id) {
                                    return;
                                  }
                                  try {
                                    await ref
                                        .read(offlineMediaStoreProvider)
                                        ?.remove(asset.id);
                                    if (context.mounted) {
                                      ref.invalidate(offlineAssetsProvider);
                                    }
                                  } catch (_) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.maybeOf(
                                        context,
                                      )?.showSnackBar(
                                        SnackBar(
                                          content: Text(l.libraryWriteFailed),
                                        ),
                                      );
                                    }
                                  }
                                },
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
