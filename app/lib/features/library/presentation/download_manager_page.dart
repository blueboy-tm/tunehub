import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/navigation/navigation.dart';
import '../../../shared/theme/app_icons.dart';
import '../../../shared/theme/brand.dart';
import '../application/download_manager.dart';
import '../data/direct_media_download.dart';

class DownloadManagerButton extends ConsumerWidget {
  const DownloadManagerButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final count = ref.watch(
      downloadManagerProvider.select(
        (jobs) => jobs.where((j) => !j.terminal).length,
      ),
    );
    return IconButton(
      key: const Key('open-download-manager'),
      tooltip: l.downloadManagerTitle,
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text('$count'),
        child: const Icon(AppIcons.downloadSimple),
      ),
      onPressed: () => openAppPage(context, AppPage.downloads),
    );
  }
}

String downloadEnqueueMessage(
  AppLocalizations l,
  EnqueueDownloadResult result,
) => switch (result) {
  EnqueueDownloadResult.duplicate => l.downloadManagerDuplicate,
  EnqueueDownloadResult.full => l.downloadManagerFull,
  EnqueueDownloadResult.invalid => l.qualityDownloadInvalid,
  EnqueueDownloadResult.queued => l.downloadManagerQueued,
};

class DownloadManagerPage extends ConsumerWidget {
  const DownloadManagerPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final jobs = ref.watch(downloadManagerProvider);
    final controller = ref.read(downloadManagerProvider.notifier);
    final active = jobs
        .where((j) => !j.terminal && j.phase != DownloadJobPhase.queued)
        .length;
    final waiting = jobs
        .where((j) => j.phase == DownloadJobPhase.queued)
        .length;
    final completed = jobs
        .where((j) => j.phase == DownloadJobPhase.completed)
        .length;
    final ordered = [
      ...jobs.where((j) => !j.terminal),
      ...jobs.where((j) => j.terminal).toList().reversed,
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(l.downloadManagerTitle),
        actions: [
          IconButton(
            tooltip: l.downloadManagerClear,
            onPressed: jobs.any((j) => j.terminal)
                ? controller.clearFinished
                : null,
            icon: const Icon(AppIcons.trash),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.all(BrandSpace.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          Chip(
                            label: Text(l.downloadManagerActiveCount(active)),
                          ),
                          Chip(
                            label: Text(l.downloadManagerWaitingCount(waiting)),
                          ),
                          Chip(
                            label: Text(
                              l.downloadManagerCompletedCount(completed),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(l.downloadManagerForegroundHint),
                    ],
                  ),
                ),
                if (jobs.isEmpty)
                  Expanded(child: Center(child: Text(l.downloadManagerEmpty)))
                else
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(
                        horizontal: BrandSpace.lg,
                      ),
                      itemCount: ordered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) =>
                          _DownloadTile(job: ordered[index]),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DownloadTile extends ConsumerWidget {
  const _DownloadTile({required this.job});
  final DownloadJob job;

  String _status(AppLocalizations l) => switch (job.phase) {
    DownloadJobPhase.queued => l.downloadManagerQueued,
    DownloadJobPhase.downloading => l.downloadManagerDownloading,
    DownloadJobPhase.cancelling => l.downloadManagerCancelling,
    DownloadJobPhase.finishing => l.qualityDownloadFinishing,
    DownloadJobPhase.completed => l.downloadManagerCompleted,
    DownloadJobPhase.failed => l.downloadManagerFailed,
    DownloadJobPhase.cancelled => l.downloadCancelled,
  };

  String? _error(AppLocalizations l) => switch (job.error) {
    DownloadJobError.http => l.downloadManagerHttp(job.httpStatus ?? 0),
    DownloadJobError.network => l.downloadManagerNetwork,
    DownloadJobError.unsupported => l.downloadManagerUnsupported,
    DownloadJobError.tooLarge => l.qualityDownloadTooLarge,
    DownloadJobError.storage => l.downloadManagerFile,
    DownloadJobError.library => l.qualityDownloadLibraryFailed,
    DownloadJobError.unknown => l.qualityDownloadFailed,
    null => null,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final controller = ref.read(downloadManagerProvider.notifier);
    final progress = job.progress;
    final error = _error(l);
    String mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);
    final size = job.total != null && job.total! > 0
        ? l.downloadManagerSizePair(mb(job.received), mb(job.total!))
        : l.qualityDownloadBytes(mb(job.received));
    return Card(
      key: ValueKey(('download-job', job.id)),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(BrandSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        job.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        job.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (job.canCancel)
                  IconButton(
                    key: ValueKey(('cancel-download', job.id)),
                    tooltip: l.cancel,
                    onPressed: () => controller.cancel(job.id),
                    icon: const Icon(AppIcons.x),
                  ),
                if (job.canRetry)
                  IconButton(
                    key: ValueKey(('retry-download', job.id)),
                    tooltip: controller.canRetrySave(job.id)
                        ? l.downloadManagerRetrySave
                        : l.retry,
                    onPressed: () async {
                      if (controller.canRetrySave(job.id)) {
                        final result = controller.retryPublication(job.id);
                        if (result != EnqueueDownloadResult.queued &&
                            context.mounted) {
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            SnackBar(
                              content: Text(downloadEnqueueMessage(l, result)),
                            ),
                          );
                        }
                        return;
                      }
                      final link = controller.retryLink(job.id);
                      if (link == null) return;
                      final edited = await showDialog<Uri>(
                        context: context,
                        builder: (_) => _RetryLinkDialog(link: link),
                      );
                      if (edited == null || !context.mounted) return;
                      final result = controller.retry(job.id, edited);
                      if (result != EnqueueDownloadResult.queued &&
                          context.mounted) {
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(
                            content: Text(downloadEnqueueMessage(l, result)),
                          ),
                        );
                      }
                    },
                    icon: const Icon(AppIcons.arrowClockwise),
                  ),
                if (job.terminal)
                  IconButton(
                    tooltip: l.downloadManagerDismiss,
                    onPressed: () => controller.dismiss(job.id),
                    icon: const Icon(AppIcons.x),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: Text(_status(l))),
                if (progress != null) Text('${(progress * 100).round()}%'),
              ],
            ),
            if (!job.terminal && job.phase != DownloadJobPhase.queued) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: job.phase == DownloadJobPhase.finishing
                    ? null
                    : progress,
              ),
            ],
            if (job.received > 0 ||
                job.phase == DownloadJobPhase.downloading) ...[
              const SizedBox(height: 6),
              Text(
                [
                  size,
                  if (job.chunksTotal != null && job.chunksTotal! > 0)
                    l.downloadManagerChunks(job.chunksDone, job.chunksTotal!),
                  if (job.phase == DownloadJobPhase.downloading &&
                      job.speed > 0)
                    l.downloadManagerSpeed(
                      (job.speed / (1024 * 1024)).toStringAsFixed(2),
                    ),
                ].join(' · '),
              ),
            ],
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RetryLinkDialog extends StatefulWidget {
  const _RetryLinkDialog({required this.link});
  final Uri link;
  @override
  State<_RetryLinkDialog> createState() => _RetryLinkDialogState();
}

class _RetryLinkDialogState extends State<_RetryLinkDialog> {
  late final TextEditingController _input = TextEditingController(
    text: widget.link.toString(),
  );
  String? _error;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(l.retry),
      content: TextField(
        controller: _input,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(
          labelText: l.qualityDownloadLink,
          errorText: _error,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        FilledButton(
          onPressed: () {
            final uri = Uri.tryParse(_input.text.trim());
            if (!DirectMediaDownload.validUri(uri)) {
              setState(() => _error = l.qualityDownloadInvalid);
              return;
            }
            Navigator.pop(context, uri);
          },
          child: Text(l.retry),
        ),
      ],
    );
  }
}
