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
    LocalTrackDraft? draft;
    var choosing = true;
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Audio',
            extensions: localAudioExtensions,
            mimeTypes: ['audio/*', 'video/webm'],
            uniformTypeIdentifiers: ['public.audio', 'org.webmproject.webm'],
          ),
        ],
      );
      choosing = false;
      if (!mounted || file == null) return;
      final store = await ref.read(localTrackStoreProvider.future);
      final prepared = draft = await store.prepare(file);
      if (!mounted) return;
      await openAddToCollection(
        context,
        ref,
        prepared.item,
        preferredProvider: localTrackProvider,
        initialPlaylistId: widget.initialPlaylistId,
        previewCover: prepared.cover,
        prepareSave: () => store.commit(prepared),
      );
    } on LocalImportException catch (error) {
      if (mounted) {
        final l = AppLocalizations.of(context)!;
        _error(switch (error.issue) {
          LocalImportIssue.unsupported => l.localAudioUnsupported,
          LocalImportIssue.tooLarge => l.localAudioTooLarge,
          LocalImportIssue.readFailed => l.localAudioUnreadable,
        });
      }
    } on FileSystemException {
      if (mounted) _error(AppLocalizations.of(context)!.localAudioUnreadable);
    } on Object {
      if (mounted) {
        final l = AppLocalizations.of(context)!;
        _error(choosing ? l.localAudioPickerError : l.localAudioUnreadable);
      }
    } finally {
      try {
        await draft?.dispose();
      } on Exception {
        /* cleanup is best effort */
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  void _error(String message) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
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
