import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

import '../data/android_engine_updates.dart';
import 'engine_update_ui.dart';

class AndroidEngineSettings extends StatelessWidget {
  const AndroidEngineSettings({
    super.key,
    required this.status,
    required this.perform,
  });

  final AndroidEngineStatus status;
  final Future<void> Function(AndroidEngineAction) perform;

  @override
  Widget build(BuildContext context) {
    final busy = status.operation != null;
    final size = status.size;
    final update = status.update;
    final reason = status.failure ?? status.updateFailure;
    final integrity = switch (status.state) {
      'trial_activation' => AppLocalizations.of(context)!.verifyingTheNewExtractionEngine,
      'rollback_required' => AppLocalizations.of(context)!.engineRecoveryRequired,
      _ when status.verified => AppLocalizations.of(context)!.activeModularEngineVerified,
      _ => AppLocalizations.of(context)!.bundledEngine,
    };
    final operation = switch (status.operation) {
      'checking' => AppLocalizations.of(context)!.checkingApprovedReleases,
      'downloading' => AppLocalizations.of(context)!.downloadingEngine,
      'reloading' => AppLocalizations.of(context)!.activatingEngineAfterCurrentExtractionFinishes,
      'verifying' || 'staged' => AppLocalizations.of(context)!.verifyingAndPreparingEngine,
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (status.ytDlp case final active?)
          ListTile(
            title: Text(AppLocalizations.of(context)!.activeEngine),
            subtitle: Text(
              'yt-dlp $active · EJS ${status.ejs ?? '–'}',
              textDirection: TextDirection.ltr,
            ),
          ),
        ListTile(
          title: Text(integrity),
          subtitle: Text(
            status.enabled
                ? AppLocalizations.of(context)!.standaloneEngineUpdates
                : AppLocalizations.of(context)!.androidSignedAppUpdates,
          ),
        ),
        if (status.requiresRestart && status.operation != 'reloading')
          ListTile(
            leading: const Icon(AppIcons.arrowClockwise),
            title: Text(
              AppLocalizations.of(context)!.engineActivationPending,
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (status.pending != null)
                  Text('yt-dlp ${status.pending}', textDirection: TextDirection.ltr),
                Text(AppLocalizations.of(context)!.reloadEngineExplanation),
              ],
            ),
            trailing: TextButton(
              onPressed: !busy && status.enabled && status.state != 'trial_activation'
                  ? () => perform(AndroidEngineAction.reload)
                  : null,
              child: Text(AppLocalizations.of(context)!.reloadEngine),
            ),
          ),
        if (reason != null)
          ListTile(
            title: Text(_reason(context, reason)),
            leading: const Icon(AppIcons.info),
          ),
        if (busy && operation != null) ...[
          ListTile(
            title: Text(operation),
            trailing: status.operation == 'staged' || status.operation == 'reloading'
                ? null
                : TextButton(
                    onPressed: () => perform(AndroidEngineAction.cancel),
                    child: Text(
                      MaterialLocalizations.of(context).cancelButtonLabel,
                    ),
                  ),
          ),
          if (status.operation == 'downloading')
            EngineTransferProgress(received: status.downloaded, total: size, label: operation)
          else
            LinearProgressIndicator(semanticsLabel: operation),
        ],
        if (update != null && !busy && status.enabled &&
            !status.requiresRestart && status.state != 'trial_activation' &&
            status.state != 'rollback_required')
          ListTile(
            title: Text(
              AppLocalizations.of(context)!.downloadVerifiedEngine,
            ),
            subtitle: Text(
              [
                'yt-dlp $update · EJS ${status.updateEjs ?? '–'}',
                if (size != null)
                  engineBytes(context, size),
              ].join('\n'),
              textDirection: TextDirection.ltr,
            ),
            onTap: () => perform(AndroidEngineAction.install),
          ),
        if (status.previous case final previous?)
          ListTile(
            title: Text(
              AppLocalizations.of(context)!.rollBackToPreviousVerifiedEngine,
            ),
            subtitle: Text('yt-dlp $previous'),
            onTap: !busy && status.enabled
                ? () async {
                    final confirmed = await confirmEngineRecovery(context, restart: true, restore: false);
                    if (confirmed && context.mounted) await perform(AndroidEngineAction.rollback);
                  }
                : null,
          ),
        if (status.canRestore)
          ListTile(
            title: Text(
              AppLocalizations.of(context)!.restoreBundledEngine,
            ),
            onTap: !busy && status.enabled
                ? () async {
                    final confirmed = await confirmEngineRecovery(context, restart: true, restore: true);
                    if (confirmed && context.mounted) await perform(AndroidEngineAction.restore);
                  }
                : null,
          ),
      ],
    );
  }

  String _reason(BuildContext context, String reason) => switch (reason) {
    'activation_interrupted' || 'engine_initialization_failed' => AppLocalizations.of(context)!.engineStartupFailedTunehubWillUseA,
    'integrity_invalid' ||
    'archive_invalid' ||
    'signature_invalid' ||
    'checksum_invalid' ||
    'manifest_invalid' ||
    'release_revoked' => AppLocalizations.of(context)!.theEnginePackageFailedVerification,
    'runtime_incompatible' || 'components_incompatible' => AppLocalizations.of(context)!.theEngineIsIncompatibleWithThisApp,
    'cancelled' => AppLocalizations.of(context)!.downloadCancelled,
    'network_timeout' || 'network_transient' => AppLocalizations.of(context)!.temporaryNetworkRetry,
    'release_unavailable' => AppLocalizations.of(context)!.approvedFeedUnavailable,
    'storage_invalid' => AppLocalizations.of(context)!.engineUpdateStorageIsUnavailable,
    _ => AppLocalizations.of(context)!.engineUpdateCouldNotBeCompleted,
  };
}
