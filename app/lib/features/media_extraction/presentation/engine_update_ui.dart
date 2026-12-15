import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

import '../application/engine_update_providers.dart';

/// A read-only projection of the existing update controller. No new checks,
/// persistence, or platform calls are started by this widget.
class EngineUpdateSummary extends StatelessWidget {
  const EngineUpdateSummary({
    super.key,
    required this.state,
    required this.inventory,
    required this.signedDesktop,
    this.loadFailed = false,
    this.onTap,
  });

  final EngineUpdateState? state;
  final RuntimeInventory? inventory;
  final bool signedDesktop;
  final bool loadFailed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final android = state?.android;
    final desktop = state?.desktop;
    final standalone = android?.standalone == true;
    final independent = signedDesktop || android?.enabled == true;
    // Android's inventory describes the packaged runtime, not the native
    // modular selection. Never substitute it for an unavailable active engine.
    final active = standalone ? android?.ytDlp : inventory?.active?.ytDlp;
    final (IconData icon, String message) = switch ((android, desktop)) {
      (final a?, _) when a.state == 'rollback_required' => (
        AppIcons.warning,
        AppLocalizations.of(context)!.engineRecoveryRequired,
      ),
      (final a?, _) when a.requiresRestart && a.operation != 'reloading' => (
        AppIcons.arrowCounterClockwise,
        AppLocalizations.of(context)!.engineActivationPending,
      ),
      (final a?, _) when a.state == 'trial_activation' => (
        AppIcons.hourglassHigh,
        AppLocalizations.of(context)!.verifyingEngineOnStartup,
      ),
      (final a?, _) when a.operation == 'reloading' => (
        AppIcons.arrowsClockwise,
        AppLocalizations.of(context)!.activatingEngineAfterCurrentExtractionFinishes,
      ),
      (final a?, _) when a.operation == 'downloading' => (
        AppIcons.downloadSimple,
        AppLocalizations.of(context)!.downloadingEngine,
      ),
      (final a?, _) when a.operation != null => (
        AppIcons.arrowsClockwise,
        AppLocalizations.of(context)!.engineUpdateInProgress,
      ),
      (_, final d?) when d.step == DesktopEngineStep.downloading => (
        AppIcons.downloadSimple,
        AppLocalizations.of(context)!.downloadingEngine,
      ),
      (_, final d?) when d.step == DesktopEngineStep.retrying => (
        AppIcons.clock,
        AppLocalizations.of(context)!.waitingToRetry,
      ),
      (_, final d?) when d.step == DesktopEngineStep.deferred => (
        AppIcons.hourglassHigh,
        AppLocalizations.of(context)!.verifiedDownloadWaitingToInstall,
      ),
      (_, final d?) when const {
        DesktopEngineStep.checking,
        DesktopEngineStep.verifying,
        DesktopEngineStep.installing,
      }.contains(d.step) => (
        AppIcons.arrowsClockwise,
        AppLocalizations.of(context)!.engineUpdateInProgress,
      ),
      (final a?, _) when a.failure != null || a.updateFailure != null => (
        AppIcons.info,
        AppLocalizations.of(context)!.engineUpdateNeedsAttention,
      ),
      (_, final d?) when d.step == DesktopEngineStep.failed => (
        AppIcons.info,
        AppLocalizations.of(context)!.engineUpdateNeedsAttention,
      ),
      (final a?, _) when a.enabled && a.update != null && !a.requiresRestart && a.state != 'trial_activation' && a.state != 'rollback_required' => (
        AppIcons.downloadSimple,
        AppLocalizations.of(context)!.verifiedUpdateAvailable,
      ),
      (_, final d?) when d.step == DesktopEngineStep.available => (
        AppIcons.downloadSimple,
        AppLocalizations.of(context)!.verifiedUpdateAvailable,
      ),
      (_, final d?) when d.step == DesktopEngineStep.installed => (
        AppIcons.checkCircle,
        AppLocalizations.of(context)!.engineInstalledAndActive,
      ),
      (_, final d?) when d.step == DesktopEngineStep.current => (
        AppIcons.sealCheck,
        AppLocalizations.of(context)!.noNewerApprovedEngine,
      ),
      _ when state?.checking == true => (
        AppIcons.arrowsClockwise,
        AppLocalizations.of(context)!.checkForEngineUpdates,
      ),
      _ when state?.check?.error != null => (
        AppIcons.info,
        AppLocalizations.of(context)!.engineCheckFailed,
      ),
      _ when loadFailed => (
        AppIcons.info,
        AppLocalizations.of(context)!.engineStatusUnavailable,
      ),
      _ when state == null || (inventory == null && !standalone) => (
        AppIcons.hourglassHigh,
        AppLocalizations.of(context)!.loadingEngineStatus,
      ),
      _ when independent => (
        AppIcons.shield,
        AppLocalizations.of(context)!.signedEngineUpdates,
      ),
      _ when inventory?.strategy == UpdateStrategy.reviewedDesktopBundle => (
        AppIcons.info,
        AppLocalizations.of(context)!.signedDownloadsNotConfiguredForThisBuild,
      ),
      _ => (
        AppIcons.downloadSimple,
        AppLocalizations.of(context)!.updatesThroughASignedAppRelease,
      ),
    };
    final pending = android?.pending;
    final automatic = state?.preferences.automatic;
    return ListTile(
      leading: Icon(icon),
      title: Text(AppLocalizations.of(context)!.engineUpdates),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (active != null)
            Text('yt-dlp $active', textDirection: TextDirection.ltr)
          else if (state != null && (standalone || inventory != null))
            Text(AppLocalizations.of(context)!.noActiveEngineReported),
          Text(message),
          if (android?.requiresRestart == true && pending != null)
            Text('→ yt-dlp $pending', textDirection: TextDirection.ltr),
          if (automatic != null)
            Text(independent
                ? (automatic
                    ? AppLocalizations.of(context)!.automaticUpdatesOn
                    : AppLocalizations.of(context)!.automaticUpdatesOff)
                : (automatic
                    ? AppLocalizations.of(context)!.automaticChecksOn
                    : AppLocalizations.of(context)!.automaticChecksOff)),
        ],
      ),
      trailing: onTap == null ? null : Icon(AppIcons.forward(context)),
      onTap: onTap,
    );
  }
}

String engineBytes(BuildContext context, int bytes) {
  // MiB is explicit; it is not the decimal MB unit.
  if (bytes < 1024 * 1024) {
    return AppLocalizations.of(context)!.engineByteCount(bytes);
  }
  return AppLocalizations.of(context)!.mebibytes(NumberFormat.decimalPatternDigits(locale: Localizations.localeOf(context).toLanguageTag(), decimalDigits: 1).format(bytes / (1024 * 1024)));
}

class EngineTransferProgress extends StatelessWidget {
  const EngineTransferProgress({
    super.key,
    required this.received,
    required this.total,
    required this.label,
  });

  final int received;
  final int? total;
  final String label;

  @override
  Widget build(BuildContext context) {
    final size = total;
    final progress = size != null && size > 0
        ? (received / size).clamp(0.0, 1.0).toDouble()
        : null;
    final bytes = received < 0 ? 0 : received;
    final percent = progress == null
        ? null
        : AppLocalizations.of(context)!.percentage(MaterialLocalizations.of(context).formatDecimal((progress * 100).round()));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text([
          engineBytes(context, bytes),
          if (size != null && size > 0) '/ ${engineBytes(context, size)}',
          if (percent != null) '($percent)',
        ].join(' ')),
        const SizedBox(height: 8),
        LinearProgressIndicator(
          value: progress ?? (MediaQuery.disableAnimationsOf(context) ? 0 : null),
          semanticsLabel: label,
          semanticsValue: percent,
        ),
      ],
    );
  }
}

Future<bool> confirmEngineRecovery(
  BuildContext context, {
  required bool restart,
  required bool restore,
}) async => await showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(restore
        ? AppLocalizations.of(context)!.restoreBundledEngineConfirmation
        : AppLocalizations.of(context)!.rollBackEngineConfirmation),
    content: Text(restart
        ? AppLocalizations.of(context)!.reloadEnginePreservesData
        : AppLocalizations.of(context)!.rollbackEnginePreservesData),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
      ),
      FilledButton(
        key: const Key('confirm-engine-recovery'),
        onPressed: () => Navigator.pop(context, true),
        child: Text(AppLocalizations.of(context)!.confirm),
      ),
    ],
  ),
) == true;
