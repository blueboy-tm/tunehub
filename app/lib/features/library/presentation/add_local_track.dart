import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/theme/app_icons.dart';
import '../application/local_track_provider.dart';
import '../data/local_track_store.dart';
import '../domain/local_track_reference.dart';
import 'add_to_collection.dart';

Future<XFile?> pickLocalTrackFile() => openFile(
  acceptedTypeGroups: const [
    XTypeGroup(
      label: 'Audio',
      extensions: localAudioExtensions,
      mimeTypes: ['audio/*', 'video/webm'],
      uniformTypeIdentifiers: ['public.audio', 'org.webmproject.webm'],
    ),
  ],
);

/// Keep import work owned by the page, rather than a temporary menu item.
Future<void> importLocalTrack(
  BuildContext context,
  WidgetRef ref, {
  int? initialPlaylistId,
}) async {
  LocalTrackDraft? draft;
  var choosing = true;
  void error(String message) => ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(message)));
  try {
    final file = await pickLocalTrackFile();
    choosing = false;
    if (!context.mounted || file == null) return;
    final store = await ref.read(localTrackStoreProvider.future);
    final prepared = draft = await store.prepare(file);
    if (!context.mounted) return;
    await openAddToCollection(
      context,
      ref,
      prepared.item,
      preferredProvider: localTrackProvider,
      initialPlaylistId: initialPlaylistId,
      previewCover: prepared.cover,
      prepareSave: () => store.commit(prepared),
    );
  } on LocalImportException catch (issue) {
    if (context.mounted) {
      final l = AppLocalizations.of(context)!;
      error(switch (issue.issue) {
        LocalImportIssue.unsupported => l.localAudioUnsupported,
        LocalImportIssue.tooLarge => l.localAudioTooLarge,
        LocalImportIssue.readFailed => l.localAudioUnreadable,
      });
    }
  } on FileSystemException {
    if (context.mounted) {
      error(AppLocalizations.of(context)!.localAudioUnreadable);
    }
  } on Object {
    if (context.mounted) {
      final l = AppLocalizations.of(context)!;
      error(choosing ? l.localAudioPickerError : l.localAudioUnreadable);
    }
  } finally {
    try {
      await draft?.dispose();
    } on Exception {
      // Cleanup is best effort.
    }
  }
}

class AddLocalTrackButton extends ConsumerStatefulWidget {
  const AddLocalTrackButton({
    super.key,
    this.initialPlaylistId,
    this.iconOnly = false,
  });
  final int? initialPlaylistId;
  final bool iconOnly;

  @override
  ConsumerState<AddLocalTrackButton> createState() =>
      _AddLocalTrackButtonState();
}

class _AddLocalTrackButtonState extends ConsumerState<AddLocalTrackButton> {
  bool _busy = false;

  Future<void> _open() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await importLocalTrack(
        context,
        ref,
        initialPlaylistId: widget.initialPlaylistId,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = AppLocalizations.of(context)!.localAudioImport;
    const icon = Icon(AppIcons.localAudio);
    if (widget.iconOnly) {
      return IconButton(
        tooltip: label,
        onPressed: _busy ? null : _open,
        icon: icon,
      );
    }
    return TextButton.icon(
      onPressed: _busy ? null : _open,
      icon: icon,
      label: Text(label),
    );
  }
}
