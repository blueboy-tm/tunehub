import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/widgets/brand_dropdown.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

import '../application/engine_update_providers.dart';
import 'android_engine_settings.dart';
import 'engine_update_ui.dart';

class EngineSettings extends ConsumerWidget {
  const EngineSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final button = ref.watch(engineUpdatesProvider);
    final inventory = ref.watch(engineInventoryProvider);
    final compatibility = ref.watch(engineCompatibilityProvider).value;
    final approved = ref.watch(approvedEngineUpdateProvider).value;
    final controller = ref.read(engineUpdatesProvider.notifier);
    final state = button.value;
    final android = state?.android;
    final modular = android?.enabled == true;
    final check = state?.check;
    final desktop = state?.desktop;
    final signedDesktop = ref.watch(desktopRuntimeDownloaderProvider) != null;
    final desktopBusy = const {
      DesktopEngineStep.checking,
      DesktopEngineStep.downloading,
      DesktopEngineStep.verifying,
      DesktopEngineStep.installing,
      DesktopEngineStep.retrying,
      DesktopEngineStep.deferred,
    }.contains(desktop?.step);
    final localizations = MaterialLocalizations.of(context);
    final checkedAt = check?.checkedAt.toLocal();
    final details = <String>[
      if (compatibility != null && !modular && desktop == null)
        switch (compatibility) {
          UpdateCompatibility.unknown => AppLocalizations.of(context)!.releaseStatusUnknown,
          UpdateCompatibility.current when inventory.value?.platform == 'ios' =>
            AppLocalizations.of(context)!.noNewerUpstreamYtDlpVersionFound,
          UpdateCompatibility.current => AppLocalizations.of(context)!.engineIsUpToDate,
          UpdateCompatibility.reviewRequired => AppLocalizations.of(context)!.newUpstreamVersionAwaitingCompatibilityReview,
          UpdateCompatibility.approved => AppLocalizations.of(context)!.anApprovedDesktopRuntimeIsAvailable,
          UpdateCompatibility.appUpdateRequired => AppLocalizations.of(context)!.aNewerUpstreamVersionRequiresASigned,
        },
      if (check?.latest case final latest?)
        AppLocalizations.of(context)!.upstreamVersion(latest.toString()),
      if (checkedAt != null)
        AppLocalizations.of(context)!.engineLastCheckedAt(localizations.formatMediumDate(checkedAt), localizations.formatTimeOfDay(TimeOfDay.fromDateTime(checkedAt))),
      if (check?.error != null)
        AppLocalizations.of(context)!.engineCheckFailed,
      if (button.hasError)
        AppLocalizations.of(context)!.couldNotLoadUpdateSettings,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          AppLocalizations.of(context)!.extractionEngine,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (inventory.value case final value?)
          ExpansionTile(
            key: const PageStorageKey('engine-runtime-inventory'),
            title: Text(AppLocalizations.of(context)!.runtimeTechnicalDetails),
            children: [_InventoryDetails(inventory: value, standalone: android?.standalone == true)],
          )
        else if (inventory.hasError)
          ListTile(
            title: Text(
              AppLocalizations.of(context)!.engineStatusUnavailable,
            ),
            trailing: IconButton(
              tooltip: AppLocalizations.of(context)!.refreshEngineStatus,
              onPressed: () => ref.invalidate(engineInventoryProvider),
              icon: const Icon(AppIcons.arrowClockwise),
            ),
          ),
        ListTile(
          title: Text(
            AppLocalizations.of(context)!.checkForEngineUpdates,
          ),
          subtitle: details.isEmpty ? null : Text(details.join('\n')),
          onTap:
              state == null ||
                  state.checking ||
                  android?.operation != null ||
                  android?.requiresRestart == true ||
                  android?.state == 'trial_activation' ||
                  desktopBusy
              ? null
              : controller.checkNow,
          trailing:
              state?.checking == true ||
                  android?.operation == 'checking' ||
                  desktop?.step == DesktopEngineStep.checking
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(AppIcons.downloadSimple),
        ),
        if (android?.standalone == true)
          AndroidEngineSettings(
            status: android!,
            perform: controller.performAndroid,
          ),
        if (desktop != null)
          _DesktopUpdateDetails(status: desktop, controller: controller),
        if (approved != null && inventory.value?.strategy == UpdateStrategy.reviewedDesktopBundle && !inventory.isLoading && !inventory.hasError)
          ListTile(
            title: Text(
              AppLocalizations.of(context)!.installApprovedRuntime,
            ),
            subtitle: Text('yt-dlp ${approved.versions.ytDlp}'),
            onTap: desktopBusy ? null : () => _install(context, controller, approved),
          ),
        if (inventory.value case final value?
            when value.active != null &&
                value.active != value.bundled)
          ListTile(
            title: Text(
              AppLocalizations.of(context)!.rollBackRuntime,
            ),
            onTap: desktop?.step == DesktopEngineStep.installing
                ? null
                : () async {
                    final confirmed = await confirmEngineRecovery(
                      context, restart: false, restore: false,
                    );
                    if (confirmed && context.mounted) {
                      await _maintain(context, controller.rollback);
                    }
                  },
          ),
        if (state != null)
          SwitchListTile(
            title: Text(
              signedDesktop || modular
                  ? AppLocalizations.of(context)!.updateTheEngineAutomatically
                  : AppLocalizations.of(context)!.checkAutomatically,
            ),
            subtitle: Text(
              modular
                  ? AppLocalizations.of(context)!.approvedUpdatesDownloadAndActivateAutomaticallyWhen
                  : signedDesktop
                  ? AppLocalizations.of(context)!.approvedUpdatesInstallWhileTunehubIsOpen
                  : AppLocalizations.of(context)!.checksUseGithubWhileTunehubIsOpen,
            ),
            value: state.preferences.automatic,
            onChanged: (enabled) => _save(context, controller, (
              automatic: enabled,
              interval: state.preferences.interval,
            )),
          ),
        if (state?.preferences.automatic == true)
          BrandChoiceSetting(
            title: AppLocalizations.of(context)!.checkInterval,
            child: BrandDropdown<int>(
              label: AppLocalizations.of(context)!.changeCheckInterval,
              value: state!.preferences.interval.inHours,
              items: [
                for (final hours in {
                  6, 12, 24, 72, 168, state.preferences.interval.inHours,
                }.toList()..sort())
                  DropdownMenuItem(
                    value: hours,
                    child: Text(_hours(context, hours)),
                  ),
              ],
              onChanged: (hours) {
                if (hours == null) return;
                _save(context, controller, (
                  automatic: true,
                  interval: Duration(hours: hours),
                ));
              },
            ),
          ),
      ],
    );
  }

  Future<void> _save(
    BuildContext context,
    EngineUpdatesController controller,
    ({bool automatic, Duration interval}) preferences,
  ) async {
    try {
      await controller.setPreferences(preferences);
    } on Exception {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!.couldNotSaveUpdateSettings,
          ),
        ),
      );
    }
  }

  String _hours(BuildContext context, int hours) =>
      AppLocalizations.of(context)!.engineHours(hours);

  Future<void> _install(
    BuildContext context,
    EngineUpdatesController controller,
    ApprovedRuntime approval,
  ) async {
    final path = await showDialog<String>(
      context: context,
      builder: (context) => const _RuntimeDirectoryDialog(),
    );
    if (!context.mounted || path == null) return;
    await _maintain(context, () => controller.install(path, approval));
  }

  Future<void> _maintain(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } on RuntimeException catch (failure) {
      if (!context.mounted) return;
      final message = switch (failure.code) {
        'runtime_busy' => AppLocalizations.of(context)!.engineBusyRetry,
        'runtime_source_invalid' || 'runtime_missing' => AppLocalizations.of(context)!.enterTheFullPathToThePrepared,
        'runtime_integrity_failed' ||
        'runtime_manifest_untrusted' ||
        'runtime_incompatible' => AppLocalizations.of(context)!.thisRuntimeFailedVerificationUseTheApproved,
        _ => AppLocalizations.of(context)!.couldNotChangeTheActiveRuntime,
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

class _DesktopUpdateDetails extends StatelessWidget {
  const _DesktopUpdateDetails({required this.status, required this.controller});

  final DesktopEngineStatus status;
  final EngineUpdatesController controller;

  @override
  Widget build(BuildContext context) {
    final offer = status.offer;
    final size = offer?.archive?.bytes;
    final step = status.step;
    final label = switch (step) {
      DesktopEngineStep.checking => AppLocalizations.of(context)!.checkingTunehubApprovals,
      DesktopEngineStep.current => AppLocalizations.of(context)!.noNewerApprovedTunehubEngine,
      DesktopEngineStep.available => AppLocalizations.of(context)!.approvedTunehubEngineAvailable,
      DesktopEngineStep.downloading => AppLocalizations.of(context)!.downloadingApprovedEngine,
      DesktopEngineStep.verifying => AppLocalizations.of(context)!.verifyingDownloadedEngine,
      DesktopEngineStep.installing => AppLocalizations.of(context)!.installingApprovedEngine,
      DesktopEngineStep.deferred => AppLocalizations.of(context)!.downloadVerifiedFinishExtractionToInstall,
      DesktopEngineStep.retrying => AppLocalizations.of(context)!.waitingToRetryTheEngineUpdate,
      DesktopEngineStep.installed => AppLocalizations.of(context)!.approvedEngineInstalledAndActive,
      DesktopEngineStep.failed => AppLocalizations.of(context)!.couldNotCheckOrInstallTheApproved,
    };
    final error = switch (status.error) {
      'runtime_busy' => AppLocalizations.of(context)!.finishExtractionAndTryAgain,
      'runtime_download_cancelled' => AppLocalizations.of(context)!.downloadCancelled,
      'runtime_download_timeout' => AppLocalizations.of(context)!.engineDownloadTimedOut,
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          title: Text(label),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (offer != null)
                Text(
                  'yt-dlp ${offer.versions.ytDlp}',
                  textDirection: TextDirection.ltr,
                ),
              if (step == DesktopEngineStep.downloading)
                EngineTransferProgress(received: status.bytes, total: size, label: label)
              else if (size != null && step != DesktopEngineStep.installed)
                Text(engineBytes(context, size)),
              if (step == DesktopEngineStep.verifying ||
                  step == DesktopEngineStep.installing)
                LinearProgressIndicator(semanticsLabel: label),
              if (error != null && step != DesktopEngineStep.retrying)
                Text(error),
            ],
          ),
        ),
        if (step == DesktopEngineStep.available ||
            step == DesktopEngineStep.deferred)
          ListTile(
            title: Text(
              step == DesktopEngineStep.deferred
                  ? AppLocalizations.of(context)!.installVerifiedDownload
                  : AppLocalizations.of(context)!.downloadAndInstallEngine,
            ),
            onTap: controller.installDesktopUpdate,
          ),
        if (step == DesktopEngineStep.checking ||
            step == DesktopEngineStep.retrying ||
            step == DesktopEngineStep.downloading ||
            step == DesktopEngineStep.verifying ||
            step == DesktopEngineStep.deferred)
          ListTile(
            title: Text(
              AppLocalizations.of(context)!.cancelEngineUpdate,
            ),
            onTap: controller.cancelDesktopUpdate,
          ),
      ],
    );
  }
}

class _RuntimeDirectoryDialog extends StatefulWidget {
  const _RuntimeDirectoryDialog();

  @override
  State<_RuntimeDirectoryDialog> createState() =>
      _RuntimeDirectoryDialogState();
}

class _RuntimeDirectoryDialogState extends State<_RuntimeDirectoryDialog> {
  final _path = TextEditingController();

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(AppLocalizations.of(context)!.installApprovedRuntime),
    content: TextField(
      controller: _path,
      autofocus: true,
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(
        labelText: AppLocalizations.of(context)!.fullPathToPreparedRuntimeFolder,
      ),
      onSubmitted: (value) => Navigator.pop(context, value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _path.text),
        child: Text(AppLocalizations.of(context)!.install),
      ),
    ],
  );
}

class _InventoryDetails extends StatelessWidget {
  const _InventoryDetails({required this.inventory, required this.standalone});

  final RuntimeInventory inventory;
  final bool standalone;

  String _versions(RuntimeVersions version) => [
    'yt-dlp ${version.ytDlp}',
    if (version.python case final python?) 'Python $python',
    if (version.deno case final deno?) 'Deno $deno',
    if (inventory.jscAdapterVersion case final adapter?)
      'JavaScriptCore (system, adapter $adapter)',
    if (inventory.javetVersion case final javet?) 'V8 (Javet $javet)',
    if (version.ejs case final ejs?) 'EJS $ejs',
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final status = switch (inventory.integrity) {
      RuntimeIntegrity.verified => AppLocalizations.of(context)!.runtimeIntegrityVerified,
      RuntimeIntegrity.recovered => AppLocalizations.of(context)!.recoveredUsingAVerifiedFallback,
      RuntimeIntegrity.appPackaged => AppLocalizations.of(context)!.runtimeIncludedInTheSignedApp,
      RuntimeIntegrity.unavailable => AppLocalizations.of(context)!.noVerifiedRuntimeIsAvailable,
    };
    final strategy = switch (inventory.strategy) {
      UpdateStrategy.reviewedDesktopBundle => AppLocalizations.of(context)!.updatesUseApprovedDesktopRuntimeBundles,
      UpdateStrategy.signedApplication => AppLocalizations.of(context)!.updateThroughYourAppDistributor,
    };
    return ListTile(
      title: Text(
        '${inventory.platform} · ${inventory.architecture}',
        textDirection: TextDirection.ltr,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (inventory.applicationBuild case final build?)
            Text(AppLocalizations.of(context)!.appBuildVersion(build.toString())),
          Text(AppLocalizations.of(context)!.bundledRuntime),
          Text(_versions(inventory.bundled), textDirection: TextDirection.ltr),
          if (inventory.active case final active?
              when inventory.platform == 'ios' ||
                  active != inventory.bundled) ...[
            Text(AppLocalizations.of(context)!.activeRuntime),
            Text(_versions(active), textDirection: TextDirection.ltr),
          ],
          if (!standalone) ...[Text(status), Text(strategy)],
        ],
      ),
    );
  }
}
