import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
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
          UpdateCompatibility.unknown => tr(
            context,
            'Release status unknown',
            'وضعیت انتشار نامشخص است',
          ),
          UpdateCompatibility.current when inventory.value?.platform == 'ios' =>
            tr(
              context,
              'No newer upstream yt-dlp version found',
              'نسخهٔ جدیدتری از yt-dlp پیدا نشد',
            ),
          UpdateCompatibility.current => tr(
            context,
            'Engine is up to date',
            'موتور به‌روز است',
          ),
          UpdateCompatibility.reviewRequired => tr(
            context,
            'New upstream version awaiting compatibility review',
            'نسخهٔ جدید در انتظار بررسی سازگاری است',
          ),
          UpdateCompatibility.approved => tr(
            context,
            'An approved desktop runtime is available',
            'نسخهٔ تأییدشدهٔ موتور دسکتاپ موجود است',
          ),
          UpdateCompatibility.appUpdateRequired => tr(
            context,
            'A newer upstream version requires a signed app update',
            'نسخهٔ جدید موتور به به‌روزرسانی امضاشدهٔ برنامه نیاز دارد',
          ),
        },
      if (check?.latest case final latest?)
        '${tr(context, 'Upstream yt-dlp', 'نسخهٔ منتشرشدهٔ yt-dlp')} $latest',
      if (checkedAt != null)
        '${tr(context, 'Last checked', 'آخرین بررسی')} ${localizations.formatMediumDate(checkedAt)} ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(checkedAt))}',
      if (check?.error != null)
        tr(
          context,
          'The last update check failed. Try again later.',
          'آخرین بررسی به‌روزرسانی ناموفق بود. بعداً دوباره تلاش کنید.',
        ),
      if (button.hasError)
        tr(
          context,
          'Could not load update settings.',
          'تنظیمات به‌روزرسانی بارگیری نشد.',
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr(context, 'Extraction engine', 'موتور استخراج'),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (inventory.value case final value?)
          _InventoryDetails(
            inventory: value,
            standalone: android?.standalone == true,
          )
        else if (inventory.hasError)
          ListTile(
            title: Text(
              tr(
                context,
                'Engine status unavailable',
                'وضعیت موتور در دسترس نیست',
              ),
            ),
            trailing: IconButton(
              tooltip: tr(
                context,
                'Refresh engine status',
                'تازه‌سازی وضعیت موتور',
              ),
              onPressed: () => ref.invalidate(engineInventoryProvider),
              icon: const Icon(Icons.refresh),
            ),
          ),
        ListTile(
          title: Text(
            tr(context, 'Check for engine updates', 'بررسی به‌روزرسانی موتور'),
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
              : const Icon(Icons.system_update_alt),
        ),
        if (android?.standalone == true)
          AndroidEngineSettings(
            status: android!,
            perform: controller.performAndroid,
          ),
        if (desktop != null)
          _DesktopUpdateDetails(status: desktop, controller: controller),
        if (approved != null)
          ListTile(
            title: Text(
              tr(context, 'Install approved runtime', 'نصب موتور تأییدشده'),
            ),
            subtitle: Text('yt-dlp ${approved.versions.ytDlp}'),
            onTap: desktopBusy ? null : () => _install(context, controller, approved),
          ),
        if (inventory.value case final value?
            when value.strategy == UpdateStrategy.reviewedDesktopBundle &&
                value.active != null &&
                value.active != value.bundled)
          ListTile(
            title: Text(
              tr(context, 'Roll back runtime', 'بازگردانی نسخهٔ موتور'),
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
                  ? tr(
                      context,
                      'Update the engine automatically',
                      'به‌روزرسانی خودکار موتور',
                    )
                  : tr(
                      context,
                      'Check automatically',
                      'بررسی خودکار به‌روزرسانی',
                    ),
            ),
            subtitle: Text(
              modular
                  ? tr(
                      context,
                      'Approved updates download and activate automatically when the extraction engine is idle',
                      'به‌روزرسانی‌های تأییدشده خودکار دریافت و پس از پایان استخراج جاری فعال می‌شوند',
                    )
                  : signedDesktop
                  ? tr(
                      context,
                      'Approved updates install while TuneHub is open',
                      'به‌روزرسانی‌های تأییدشده هنگام باز بودن تیون‌هاب نصب می‌شوند',
                    )
                  : tr(
                      context,
                      'Checks use GitHub while TuneHub is open',
                      'بررسی هنگام باز بودن برنامه از طریق گیت‌هاب انجام می‌شود',
                    ),
            ),
            value: state.preferences.automatic,
            onChanged: (enabled) => _save(context, controller, (
              automatic: enabled,
              interval: state.preferences.interval,
            )),
          ),
        if (state?.preferences.automatic == true)
          ListTile(
            title: Text(tr(context, 'Check interval', 'فاصلهٔ بین بررسی‌ها')),
            trailing: PopupMenuButton<int>(
              tooltip: tr(
                context,
                'Change check interval',
                'تغییر فاصلهٔ بین بررسی‌ها',
              ),
              onSelected: (hours) => _save(context, controller, (
                automatic: true,
                interval: Duration(hours: hours),
              )),
              itemBuilder: (context) => [
                for (final hours in [6, 12, 24, 72, 168])
                  PopupMenuItem(
                    value: hours,
                    child: Text(_hours(context, hours)),
                  ),
              ],
              child: Text(_hours(context, state!.preferences.interval.inHours)),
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
            tr(
              context,
              'Could not save update settings.',
              'تنظیمات به‌روزرسانی ذخیره نشد.',
            ),
          ),
        ),
      );
    }
  }

  String _hours(BuildContext context, int hours) =>
      '${MaterialLocalizations.of(context).formatDecimal(hours)} ${tr(context, 'hours', 'ساعت')}';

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
        'runtime_busy' => tr(
          context,
          'The engine is in use. Try again after extraction finishes.',
          'موتور در حال استفاده است. پس از پایان استخراج دوباره تلاش کنید.',
        ),
        'runtime_source_invalid' || 'runtime_missing' => tr(
          context,
          'Enter the full path to the prepared runtime folder.',
          'مسیر کامل پوشهٔ موتور آماده‌شده را وارد کنید.',
        ),
        'runtime_integrity_failed' ||
        'runtime_manifest_untrusted' ||
        'runtime_incompatible' => tr(
          context,
          'This runtime failed verification. Use the approved build for this platform.',
          'تأیید این موتور ناموفق بود. از بستهٔ تأییدشدهٔ این پلتفرم استفاده کنید.',
        ),
        _ => tr(
          context,
          'Could not change the active runtime.',
          'تغییر موتور فعال ممکن نبود.',
        ),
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
      DesktopEngineStep.checking => tr(
        context,
        'Checking TuneHub approvals',
        'در حال بررسی تأییدیه‌های تیون‌هاب',
      ),
      DesktopEngineStep.current => tr(
        context,
        'No newer approved TuneHub engine',
        'نسخهٔ تأییدشدهٔ جدیدتری در تیون‌هاب موجود نیست',
      ),
      DesktopEngineStep.available => tr(
        context,
        'Approved TuneHub engine available',
        'نسخهٔ تأییدشدهٔ موتور تیون‌هاب موجود است',
      ),
      DesktopEngineStep.downloading => tr(
        context,
        'Downloading approved engine',
        'در حال دریافت موتور تأییدشده',
      ),
      DesktopEngineStep.verifying => tr(
        context,
        'Verifying downloaded engine',
        'در حال تأیید موتور دریافت‌شده',
      ),
      DesktopEngineStep.installing => tr(
        context,
        'Installing approved engine',
        'در حال نصب موتور تأییدشده',
      ),
      DesktopEngineStep.deferred => tr(
        context,
        'Download verified. Finish extraction to install.',
        'دریافت تأیید شد. برای نصب، استخراج را به پایان برسانید.',
      ),
      DesktopEngineStep.retrying => tr(
        context,
        'Waiting to retry the engine update',
        'در انتظار تلاش دوباره برای به‌روزرسانی موتور',
      ),
      DesktopEngineStep.installed => tr(
        context,
        'Approved engine installed and active',
        'موتور تأییدشده نصب و فعال شد',
      ),
      DesktopEngineStep.failed => tr(
        context,
        'Could not check or install the approved engine',
        'بررسی یا نصب موتور تأییدشده ممکن نبود',
      ),
    };
    final error = switch (status.error) {
      'runtime_busy' => tr(
        context,
        'Finish extraction and try again.',
        'استخراج را به پایان برسانید و دوباره تلاش کنید.',
      ),
      'runtime_download_cancelled' => tr(
        context,
        'Download cancelled',
        'دریافت لغو شد',
      ),
      'runtime_download_timeout' => tr(
        context,
        'The download timed out. Check again to retry.',
        'مهلت دریافت پایان یافت. دوباره بررسی کنید.',
      ),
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
                  ? tr(
                      context,
                      'Install verified download',
                      'نصب دریافت تأییدشده',
                    )
                  : tr(
                      context,
                      'Download and install engine',
                      'دریافت و نصب موتور',
                    ),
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
              tr(context, 'Cancel engine update', 'لغو به‌روزرسانی موتور'),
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
    title: Text(tr(context, 'Install approved runtime', 'نصب موتور تأییدشده')),
    content: TextField(
      controller: _path,
      autofocus: true,
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(
        labelText: tr(
          context,
          'Full path to prepared runtime folder',
          'مسیر کامل پوشهٔ موتور آماده‌شده',
        ),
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
        child: Text(tr(context, 'Install', 'نصب')),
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
      RuntimeIntegrity.verified => tr(
        context,
        'Runtime integrity verified',
        'یکپارچگی موتور تأیید شده است',
      ),
      RuntimeIntegrity.recovered => tr(
        context,
        'Recovered using a verified fallback',
        'موتور پشتیبان تأییدشده فعال است',
      ),
      RuntimeIntegrity.appPackaged => tr(
        context,
        'Runtime included in the signed app',
        'موتور همراه برنامهٔ امضاشده نصب شده است',
      ),
      RuntimeIntegrity.unavailable => tr(
        context,
        'No verified runtime is available',
        'موتور تأییدشده‌ای در دسترس نیست',
      ),
    };
    final strategy = switch (inventory.strategy) {
      UpdateStrategy.reviewedDesktopBundle => tr(
        context,
        'Updates use approved desktop runtime bundles',
        'به‌روزرسانی با بسته‌های تأییدشدهٔ موتور دسکتاپ انجام می‌شود',
      ),
      UpdateStrategy.signedApplication => tr(
        context,
        'Update through your app distributor',
        'برنامه را از طریق توزیع‌کنندهٔ آن به‌روز کنید',
      ),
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
            Text('${tr(context, 'App build', 'ساخت برنامه')} $build'),
          Text(tr(context, 'Bundled runtime', 'موتور همراه برنامه')),
          Text(_versions(inventory.bundled), textDirection: TextDirection.ltr),
          if (inventory.active case final active?
              when inventory.platform == 'ios' ||
                  active != inventory.bundled) ...[
            Text(tr(context, 'Active runtime', 'موتور فعال')),
            Text(_versions(active), textDirection: TextDirection.ltr),
          ],
          if (!standalone) ...[Text(status), Text(strategy)],
        ],
      ),
    );
  }
}
