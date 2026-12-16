import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../settings/application/provider_policy_controller.dart';
import '../application/library_dependencies.dart';
import '../application/saved_items_controller.dart';
import '../domain/library_entry.dart';

enum SavedItemPhase { loading, error, unavailable, unsaved, saved }

class SavedItemAction {
  final SavedItemPhase phase;
  final LibraryReference? reference;
  final bool busy;
  const SavedItemAction(this.phase, {this.reference, this.busy = false});

  bool get enabled => !busy && (phase == SavedItemPhase.error ||
      phase == SavedItemPhase.saved || phase == SavedItemPhase.unsaved);

  String label(AppLocalizations l, MusicKind kind) => switch (phase) {
    SavedItemPhase.loading => l.libraryLoading,
    SavedItemPhase.error => l.libraryLoadFailedRetry,
    SavedItemPhase.unavailable => l.libraryReferenceUnavailable,
    SavedItemPhase.unsaved => switch (kind) {
      MusicKind.track => l.libraryFavoriteTrack,
      MusicKind.album => l.librarySaveAlbum,
      MusicKind.artist => l.libraryFollowArtist,
    },
    SavedItemPhase.saved => switch (kind) {
      MusicKind.track => l.libraryUnfavoriteTrack,
      MusicKind.album => l.libraryUnsaveAlbum,
      MusicKind.artist => l.libraryUnfollowArtist,
    },
  };

  IconData icon(MusicKind kind) => switch (phase) {
    SavedItemPhase.error => AppIcons.arrowClockwise,
    SavedItemPhase.loading => AppIcons.hourglassHigh,
    SavedItemPhase.unavailable => AppIcons.minusCircle,
    _ => switch (kind) {
      MusicKind.track => phase == SavedItemPhase.saved
          ? AppIcons.favoriteActive : AppIcons.favorite,
      MusicKind.album => phase == SavedItemPhase.saved
          ? AppIcons.bookmarkActive : AppIcons.bookmark,
      MusicKind.artist => phase == SavedItemPhase.saved
          ? AppIcons.unfollowArtist : AppIcons.followArtist,
    },
  };
}

/// Shared presentation projection for the context menu and prominent controls.
SavedItemAction? watchSavedItemAction(WidgetRef ref, MusicItem item,
    {String? preferredProvider}) {
  if (ref.watch(libraryRepositoryProvider) == null) return null;
  final policy = ref.watch(providerPolicyControllerProvider);
  final reference = savedItemReference(item, policy,
      preferredProvider: preferredProvider);
  final snapshot = ref.watch(librarySnapshotProvider);
  final busy = ref.watch(savedItemsControllerProvider);
  if (reference == null) return const SavedItemAction(SavedItemPhase.unavailable);
  if (snapshot.hasError) return SavedItemAction(SavedItemPhase.error, busy: busy);
  final data = snapshot.asData?.value;
  if (data == null) return const SavedItemAction(SavedItemPhase.loading);
  final entry = data.entryFor(reference);
  if (entry?.referenceUnavailable == true) {
    return const SavedItemAction(SavedItemPhase.unavailable);
  }
  return SavedItemAction(entry == null ? SavedItemPhase.unsaved : SavedItemPhase.saved,
      reference: reference, busy: busy);
}

Future<void> performSavedItemAction(BuildContext context, WidgetRef ref,
    MusicItem item, SavedItemAction action, {String? preferredProvider}) async {
  if (!action.enabled) return;
  if (action.phase == SavedItemPhase.error) {
    ref.invalidate(librarySnapshotProvider);
    return;
  }
  if (ref.read(savedItemsControllerProvider)) return;
  final l = AppLocalizations.of(context)!;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final saving = action.phase == SavedItemPhase.unsaved;
  try {
    await ref.read(savedItemsControllerProvider.notifier).setSaved(
      item, action.reference!, saved: saving,
      preferredProvider: preferredProvider,
    );
    if (messenger?.mounted == true) {
      messenger!.showSnackBar(SnackBar(content: Text(
        saving ? l.collectionSaved : l.collectionRemovedFromLibrary,
      )));
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(AppLocalizations.of(context)!.libraryWriteFailed),
      ));
    }
  }
}

class SavedItemButton extends ConsumerWidget {
  final MusicItem item;
  final String? preferredProvider;
  final bool compact;
  const SavedItemButton({super.key, required this.item,
    this.preferredProvider, this.compact = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final action = watchSavedItemAction(ref, item,
        preferredProvider: preferredProvider);
    if (action == null) return const SizedBox.shrink();
    final label = action.label(AppLocalizations.of(context)!, item.kind);
    final icon = Icon(action.icon(item.kind));
    final onPressed = action.enabled ? () => performSavedItemAction(
      context, ref, item, action, preferredProvider: preferredProvider,
    ) : null;
    if (compact) {
      return IconButton(tooltip: label, icon: icon, onPressed: onPressed,
          isSelected: action.phase == SavedItemPhase.saved);
    }
    return OutlinedButton.icon(onPressed: onPressed, icon: icon, label: Text(label));
  }
}
