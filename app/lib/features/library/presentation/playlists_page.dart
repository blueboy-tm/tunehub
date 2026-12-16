import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

import '../../playback/application/playback_controller.dart';
import '../../playback/application/playback_selection.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../application/playlists_controller.dart';
import '../data/custom_cover_import.dart';
import '../domain/personal_playlist.dart';
import 'playlist_actions.dart';

class PlaylistCover extends StatelessWidget {
  final PersonalPlaylist playlist;
  final double size;
  const PlaylistCover({super.key, required this.playlist, this.size = 48});
  @override
  Widget build(BuildContext context) {
    final bytes = playlist.coverBytes;
    final fallback = Icon(Icons.queue_music, size: size * .55);
    return SizedBox.square(dimension: size, child: ClipRRect(
      borderRadius: BorderRadius.circular(8), child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: bytes == null ? fallback : Image.memory(bytes, fit: BoxFit.cover,
          errorBuilder: (_, _, _) => fallback),
      ),
    ));
  }
}

class PlaylistsPage extends ConsumerWidget {
  const PlaylistsPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final state = ref.watch(playlistsProvider);
    return Scaffold(appBar: AppBar(title: Text(l.playlists), actions: [
      IconButton(tooltip: l.playlistCreate, icon: const Icon(Icons.add),
        onPressed: state.asData?.value == null ? null : () async {
          final name = await playlistNameDialog(context);
          if (name == null || !context.mounted) return;
          await playlistWrite(context, () async {
            await ref.read(playlistsControllerProvider).create(name);
          });
        }),
    ]), body: SafeArea(child: state.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => Center(child: TextButton(onPressed: () => ref.invalidate(playlistsProvider),
          child: Text(l.libraryLoadFailedRetry))),
      data: (data) => data == null || data.playlists.isEmpty
        ? Center(child: Text(l.playlistEmpty))
        : ListView.builder(itemCount: data.playlists.length, itemBuilder: (context, index) {
          final p = data.playlists[index];
          return ListTile(key: ValueKey(p.id), leading: PlaylistCover(playlist: p),
            title: Text(p.name), subtitle: Text(l.playlistTrackCount(p.tracks.length)),
            trailing: const Icon(Icons.chevron_right), onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => PlaylistPage(id: p.id))));
        }),
    )));
  }
}

class PlaylistPage extends ConsumerStatefulWidget {
  final int id;
  const PlaylistPage({super.key, required this.id});
  @override
  ConsumerState<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends ConsumerState<PlaylistPage> {
  bool _busy = false;
  Future<void> _run(Future<void> Function() work) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    try { await playlistWrite(context, work); }
    finally { if (mounted) setState(() => _busy = false); }
  }

  Future<bool> _confirm(String title) async {
    final l = AppLocalizations.of(context)!;
    return await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: Text(title), actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l.playlistCancel)),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(l.playlistDelete)),
      ])) ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final state = ref.watch(playlistsProvider);
    final policy = ref.watch(providerPolicyControllerProvider);
    final p = state.asData?.value?.find(widget.id);
    final controller = ref.read(playlistsControllerProvider);
    return Scaffold(appBar: AppBar(title: Text(p?.name ?? l.playlists), actions: [
      if (p != null) PopupMenuButton<String>(enabled: !_busy, itemBuilder: (_) => [
        PopupMenuItem(value: 'rename', child: Text(l.playlistRename)),
        PopupMenuItem(value: 'cover', child: Text(l.playlistSetCover)),
        if (p.cover != null) PopupMenuItem(value: 'reset', child: Text(l.playlistRemoveCover)),
        PopupMenuItem(value: 'delete', child: Text(l.playlistDelete)),
      ], onSelected: (action) async {
        if (_busy) return;
        switch (action) {
          case 'rename':
            final name = await playlistNameDialog(context, initial: p.name);
            if (name != null && mounted) {
              await _run(() => controller.rename(p.id, name));
            }
          case 'cover':
            await _run(() async {
              final png = await pickCustomCover();
              if (png != null && mounted) await controller.setCover(p.id, png);
            });
          case 'reset':
            await _run(() => controller.setCover(p.id, null));
          case 'delete':
            // Waiting for user confirmation is not a pending disk write.
            // In particular, do not animate an indeterminate progress bar
            // behind a dialog that can remain open indefinitely.
            if (!await _confirm(l.playlistDeleteConfirm) || !mounted) return;
            await _run(() async {
              await controller.delete(p.id);
              if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop();
              }
            });
        }
      }),
    ]), body: SafeArea(child: state.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => Center(child: TextButton(onPressed: () => ref.invalidate(playlistsProvider),
          child: Text(l.libraryLoadFailedRetry))),
      data: (_) => p == null ? Center(child: Text(l.playlistUnavailable)) : Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: PlaylistCover(playlist: p, size: 112)),
        Text(l.playlistTrackCount(p.tracks.length)),
        if (_busy) const LinearProgressIndicator(),
        Expanded(child: p.tracks.isEmpty ? Center(child: Text(l.playlistNoTracks)) :
          ReorderableListView.builder(buildDefaultDragHandles: false,
            itemCount: p.tracks.length,
            onReorderItem: (oldIndex, newIndex) {
              if (_busy) return;
              final before = p.tracks.map((t) => t.id).toList();
              final next = [...before];
              next.insert(newIndex, next.removeAt(oldIndex));
              _run(() => controller.reorder(p.id, before, next));
            }, itemBuilder: (context, index) {
              final slot = p.tracks[index], entry = slot.entry;
              final item = entry.project(policy.enabled, priority: policy.priority);
              final canPlay = item != null && (selectPlaybackSource(item, policy) != null ||
                  canDiscoverPlayback(item, policy));
              return ListTile(key: ValueKey(slot.id), title: Text(entry.name),
                subtitle: Text(item == null ? l.playlistTrackUnavailable : entry.artists.join(', ')),
                leading: IconButton(tooltip: l.play, icon: const Icon(Icons.play_arrow),
                  onPressed: item == null || !canPlay ? null : () => ref.read(playbackControllerProvider.notifier).playTrack(item)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(tooltip: l.playlistRemoveTrack, icon: const Icon(Icons.remove_circle_outline),
                    onPressed: _busy ? null : () async {
                      if (await _confirm(l.playlistRemoveTrackConfirm) && mounted) {
                        await _run(() => controller.removeTrack(p.id, slot.id));
                      }
                    }),
                  ReorderableDragStartListener(index: index, enabled: !_busy,
                    child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.drag_handle))),
                ]));
            })),
      ]),
    )));
  }
}
