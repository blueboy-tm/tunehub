import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../settings/application/provider_policy_controller.dart';
import '../application/playlists_controller.dart';
import '../application/saved_items_controller.dart';
import '../domain/personal_playlist.dart';

Future<bool> playlistWrite(BuildContext context, Future<void> Function() work) async {
  try {
    await work();
    return true;
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.libraryWriteFailed)),
      );
    }
    return false;
  }
}

Future<String?> playlistNameDialog(BuildContext context, {String? initial}) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(initial: initial));

class _NameDialog extends StatefulWidget {
  final String? initial;
  const _NameDialog({this.initial});
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _text = TextEditingController(text: widget.initial ?? '');
  @override
  void dispose() { _text.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    bool valid = false;
    try { PersonalPlaylist.normalizeName(_text.text); valid = true; } on FormatException { /* invalid */ }
    return AlertDialog(title: Text(widget.initial == null ? l.playlistCreate : l.playlistRename),
      content: TextField(controller: _text, autofocus: true, maxLength: 100,
        decoration: InputDecoration(labelText: l.playlistName),
        onChanged: (_) => setState(() {}),
        onSubmitted: valid ? (_) => Navigator.pop(context, _text.text.trim()) : null),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l.playlistCancel)),
        FilledButton(onPressed: valid ? () => Navigator.pop(context, _text.text.trim()) : null,
          child: Text(l.playlistSave))]);
  }
}

/// A single explicit selection, not an implicit addition to all playlists.
Future<void> openAddToPlaylist(BuildContext context, WidgetRef ref, MusicItem item,
    {String? preferredProvider}) async {
  final policy = ref.read(providerPolicyControllerProvider);
  final selected = savedItemReference(item, policy, preferredProvider: preferredProvider);
  if (selected == null || item.kind != MusicKind.track ||
      ref.read(playlistRepositoryProvider) == null) {
    return;
  }
  final controller = ref.read(playlistsControllerProvider);
  // Capture the exact page before opening the dialog; recheck on commit.
  final choice = await showDialog<int>(context: context, builder: (_) => const _PlaylistPicker());
  if (choice == null || !context.mounted) return;
  var id = choice;
  if (id == 0) {
    final name = await playlistNameDialog(context);
    if (name == null || !context.mounted) return;
    final ok = await playlistWrite(context, () async { id = await controller.create(name); });
    if (!ok || !context.mounted) return;
  }
  final ok = await playlistWrite(context, () => controller.addTrack(id, item, selected,
      preferredProvider: preferredProvider));
  if (ok && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context)!.playlistTrackAdded)),
    );
  }
}

class _PlaylistPicker extends ConsumerWidget {
  const _PlaylistPicker();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final state = ref.watch(playlistsProvider);
    return AlertDialog(title: Text(l.playlistAddTrack),
      content: SizedBox(width: 360, height: 300, child: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => TextButton(onPressed: () => ref.invalidate(playlistsProvider),
          child: Text(l.libraryLoadFailedRetry)),
        data: (data) => Column(children: [
          ListTile(leading: const Icon(Icons.add), title: Text(l.playlistCreate),
            onTap: () => Navigator.pop(context, 0)),
          if (data?.playlists.isEmpty ?? true) Text(l.playlistEmpty),
          Flexible(child: ListView(shrinkWrap: true, children: [
            for (final playlist in data?.playlists ?? const <PersonalPlaylist>[])
              ListTile(title: Text(playlist.name), onTap: () => Navigator.pop(context, playlist.id)),
          ])),
        ]),
      )), actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l.playlistCancel))]);
  }
}

class AddToPlaylistButton extends ConsumerWidget {
  final MusicItem item;
  final String? preferredProvider;
  const AddToPlaylistButton({super.key, required this.item, this.preferredProvider});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(playlistRepositoryProvider) == null || item.kind != MusicKind.track) {
      return const SizedBox.shrink();
    }
    final selected = savedItemReference(item, ref.watch(providerPolicyControllerProvider),
      preferredProvider: preferredProvider);
    return IconButton(tooltip: AppLocalizations.of(context)!.playlistAddTrack,
      icon: const Icon(Icons.playlist_add), onPressed: selected == null ? null :
        () => openAddToPlaylist(context, ref, item, preferredProvider: preferredProvider));
  }
}
