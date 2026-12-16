import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:tunehub_app/features/discovery/domain/public_provider_page.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/features/discovery/application/item_actions_controller.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/features/library/presentation/saved_item_action.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';
import 'package:tunehub_app/features/library/application/saved_items_controller.dart';
import 'package:tunehub_app/features/library/presentation/playlist_actions.dart';

class ItemActions extends ConsumerWidget {
  final MusicItem item;
  final DetailEntry? entry;
  final GlobalKey<PopupMenuButtonState<String>>? menuKey;
  const ItemActions({
    super.key,
    required this.item,
    this.entry,
    this.menuKey,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selection = ref.watch(providerPolicyControllerProvider);
    final controller = ref.read(itemActionsControllerProvider);
    final l = AppLocalizations.of(context)!;
    final sourcePicker = ref.watch(sourcePickerOpenerProvider);
    final savedAction = watchSavedItemAction(ref, item);
    final showPlaylist = item.kind == MusicKind.track &&
        ref.watch(playlistRepositoryProvider) != null;
    final canAdd = showPlaylist && savedItemReference(item, selection) != null;
    final pages = {
      for (final provider in selection.priority)
        if (selection.enabled.contains(provider))
          if (publicProviderPage(provider, item.links[provider]) case final Uri uri)
            provider: uri,
    };
    // Only use already-loaded related entities; never derive links from names.
    final related = <MusicItem>[
      if (entry != null && item.kind == MusicKind.track)
        for (final kind in [MusicKind.artist, MusicKind.album])
          ...entry!.rows(kind).where((row) =>
              row.links.keys.any(selection.enabled.contains) &&
              row.source['candidate'] != true &&
              !(row.matchStatus?.startsWith('possible') ?? false)).take(3),
    ];
    final relatedActions = {
      for (final row in related)
        'related:${row.kind.name}:${row.links.entries.first.key}:${row.links.entries.first.value}': row,
    };
    final everyday = {
      if (selectPlaybackSource(item, selection) != null || canDiscoverPlayback(item, selection))
        'play': selectPlaybackSource(item, selection) != null ? l.play : l.findPlayableSource,
      if (entry == null) 'details': l.viewDetails,
      if (sourcePicker != null && item.kind == MusicKind.track &&
          (selectPlaybackSource(item, selection) != null || canDiscoverPlayback(item, selection)))
        'sources': l.sourceSelection,
      for (final action in relatedActions.entries)
        action.key: action.value.kind == MusicKind.artist
            ? l.viewKnownArtist(action.value.name) : l.viewKnownAlbum(action.value.name),
      for (final provider in pages.keys)
        'page:$provider': l.originalProviderPage(providerNames[provider] ?? provider),
    };
    final labels = {
      'refresh': AppLocalizations.of(context)!.refreshDetails,
      'missing': AppLocalizations.of(context)!.resolveMissingSources,
      'scratch': AppLocalizations.of(context)!.searchAgainFromScratch,
      for (final p in selection.priority.where(
        (p) => selection.enabled.contains(p) && item.links.containsKey(p),
      ))
        p: AppLocalizations.of(context)!.refreshProvider(providerNames[p] ?? p),
      'clear': AppLocalizations.of(context)!.clearItemCache,
      'inspect': AppLocalizations.of(context)!.viewDiagnostics,
    };
    return PopupMenuButton<String>(
      key: menuKey,
      icon: const Icon(AppIcons.dotsThree),
      tooltip: l.itemActions,
      itemBuilder: (_) => [
        if (savedAction != null)
          PopupMenuItem(value: 'library', enabled: savedAction.enabled,
              child: Text(savedAction.label(l, item.kind))),
        if (showPlaylist)
          PopupMenuItem(value: 'playlist', enabled: canAdd, child: Text(l.playlistAddTrack)),
        for (final e in everyday.entries)
          PopupMenuItem(value: e.key, child: Text(e.value)),
        if (everyday.isNotEmpty || savedAction != null || showPlaylist) const PopupMenuDivider(),
        for (final e in labels.entries)
          PopupMenuItem(value: e.key, child: Text(e.value)),
      ],
      onSelected: (action) async {
        if (!context.mounted) return;
        if (action == 'playlist') {
          await openAddToPlaylist(context, ref, item);
          return;
        }
        if (action == 'library') {
          if (savedAction != null) {
            await performSavedItemAction(context, ref, item, savedAction);
          }
          return;
        }
        if (action == 'play') {
          await ref.read(playbackControllerProvider.notifier).playTrack(item);
          return;
        }
        if (action.startsWith('related:')) {
          final row = relatedActions[action];
          if (row != null && row.links.keys.any(
              ref.read(providerPolicyControllerProvider).enabled.contains)) {
            showDetail(context, row);
          }
          return;
        }
        if (action.startsWith('page:')) {
          final provider = action.substring(5);
          final current = ref.read(providerPolicyControllerProvider);
          final uri = current.enabled.contains(provider)
              ? publicProviderPage(provider, item.links[provider]) : null;
          if (uri != null) {
            try {
              if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
            } catch (_) {
              // Never include the URL or raw platform error in the message.
            }
          }
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(l.couldNotOpenThisLink)),
            );
          }
          return;
        }
        if (action == 'sources') {
          await sourcePicker?.call(context, item);
          return;
        }
        if (action == 'details') {
          showDetail(context, item);
          return;
        }
        final detail = entry ?? controller.entryFor(item);
        if (action == 'clear') {
          try {
            await controller.clear(detail);
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    AppLocalizations.of(context)!.itemCacheCleared,
                  ),
                ),
              );
            }
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context)!.itemCacheClearFailed)));
            }
          }
          return;
        }
        if (action == 'inspect') {
          final report = controller.report(detail);
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                appBar: AppBar(title: Text(labels[action]!)),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(report),
                ),
              ),
            ),
          );
          return;
        }
        final work = controller.refresh(detail, action);
        if (entry == null) {
          openDetailEntry(context, detail);
        }
        await work;
      },
    );
  }
}
