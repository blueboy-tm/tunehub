import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../library/application/download_manager.dart';
import '../../library/presentation/download_manager_page.dart';
import '../../../shared/navigation/navigation.dart';
import '../../library/data/direct_media_download.dart';
import '../../library/domain/library_entry.dart';
import '../../library/domain/local_track_attachment.dart';
import '../../../l10n/generated/app_localizations.dart';

Future<void> openQualityDownload(
  BuildContext context, {
  required MusicItem item,
  required LibraryReference anchor,
  required AttachmentQualitySlot slot,
  required String label,
  String? initialLink,
  bool separateVersion = false,
}) async {
  final queued = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _QualityDownloadDialog(
      item: item,
      anchor: anchor,
      slot: slot,
      label: label,
      initialLink: initialLink,
      separateVersion: separateVersion,
    ),
  );
  if (queued == true && context.mounted) {
    await openAppPage(context, AppPage.downloads);
  }
}

class _QualityDownloadDialog extends ConsumerStatefulWidget {
  const _QualityDownloadDialog({
    required this.item,
    required this.anchor,
    required this.slot,
    required this.label,
    this.initialLink,
    this.separateVersion = false,
  });
  final MusicItem item;
  final LibraryReference anchor;
  final AttachmentQualitySlot slot;
  final String label;
  final String? initialLink;
  final bool separateVersion;

  @override
  ConsumerState<_QualityDownloadDialog> createState() =>
      _QualityDownloadDialogState();
}

class _QualityDownloadDialogState
    extends ConsumerState<_QualityDownloadDialog> {
  late final TextEditingController _input;

  @override
  void initState() {
    super.initState();
    _input = TextEditingController(text: widget.initialLink);
  }

  String? _error;

  void _start() {
    final l = AppLocalizations.of(context)!;
    final url = Uri.tryParse(_input.text.trim());
    if (!DirectMediaDownload.validUri(url)) {
      setState(() => _error = l.qualityDownloadInvalid);
      return;
    }
    final result = ref
        .read(downloadManagerProvider.notifier)
        .enqueue(
          url: url!,
          item: widget.item,
          anchor: widget.anchor,
          slot: widget.slot,
          label: widget.label,
        );
    if (result == EnqueueDownloadResult.queued) {
      Navigator.of(context).pop(true);
    } else {
      setState(() => _error = downloadEnqueueMessage(l, result));
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(l.qualityDownload),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.item.name,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(widget.label),
            const SizedBox(height: 12),
            Text(l.qualityDownloadHint),
            if (widget.separateVersion) ...[
              const SizedBox(height: 8),
              Text(l.qualityDownloadSeparateVersion),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _input,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(labelText: l.qualityDownloadLink),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.cancel),
        ),
        FilledButton(onPressed: _start, child: Text(l.qualityDownload)),
      ],
    );
  }
}
