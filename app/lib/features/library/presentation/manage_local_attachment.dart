import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:tunehub_core/tunehub_core.dart';

import '../../../app/dependencies.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../application/local_track_attachments.dart';
import '../application/local_track_provider.dart';
import '../data/local_track_store.dart';
import '../domain/library_entry.dart';
import '../domain/local_track_reference.dart';
import '../domain/local_track_attachment.dart';
import 'add_local_track.dart';

Future<void> chooseLocalAttachment(
  BuildContext context,
  WidgetRef ref,
  LibraryReference anchor,
  MusicItem track, {
  required bool replacing,
}) async {
  LocalTrackDraft? draft;
  try {
    final file = await pickLocalTrackFile();
    if (file == null || !context.mounted) return;
    final store = await ref.read(localTrackStoreProvider.future);
    final prepared = draft = await store.prepare(file);
    if (!context.mounted) return;
    final l = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(replacing ? l.replaceLocalAudio : l.attachLocalAudio),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(track.name, style: Theme.of(dialog).textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(prepared.item.name),
              const SizedBox(height: 8),
              Text(l.attachLocalAudioConfirm),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l.playlistCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(replacing ? l.replaceLocalAudio : l.attachLocalAudio),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final controller = ref.read(localTrackAttachmentsProvider.notifier);
    await store.commit(prepared);
    if (context.mounted && track.source['artwork'] is Map) {
      final discovery = ref.read(discoveryProvider);
      for (final reference in attachmentAnchors(track)) {
        discovery.rememberPresentedTrackArtwork(
          track, reference.provider, reference.url,
        );
      }
    }
    await controller.attach(anchor, prepared.item.links[localTrackProvider]!);
    if (context.mounted) _message(context, l.attachLocalAudioDone);
  } on LocalImportException catch (error) {
    if (context.mounted) {
      final l = AppLocalizations.of(context)!;
      _message(context, switch (error.issue) {
        LocalImportIssue.unsupported => l.localAudioUnsupported,
        LocalImportIssue.tooLarge => l.localAudioTooLarge,
        LocalImportIssue.readFailed => l.localAudioUnreadable,
      });
    }
  } catch (_) {
    if (context.mounted) {
      _message(context, AppLocalizations.of(context)!.localAudioUnreadable);
    }
  } finally {
    try {
      await draft?.dispose();
    } catch (_) {
      /* temporary cleanup is best effort */
    }
  }
}

Future<void> removeLocalAttachment(
  BuildContext context,
  WidgetRef ref,
  LibraryReference anchor,
) async {
  final l = AppLocalizations.of(context)!;
  try {
    await ref.read(localTrackAttachmentsProvider.notifier).detach(anchor);
    if (context.mounted) _message(context, l.detachLocalAudioDone);
  } catch (_) {
    if (context.mounted) _message(context, l.libraryWriteFailed);
  }
}

void _message(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(message)));
}
