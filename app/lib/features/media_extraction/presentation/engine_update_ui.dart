import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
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
        Icons.warning_amber_rounded,
        tr(context, 'Engine recovery required', 'بازیابی موتور لازم است'),
      ),
      (final a?, _) when a.requiresRestart => (
        Icons.restart_alt,
        tr(context, 'Restart required', 'راه‌اندازی مجدد لازم است'),
      ),
      (final a?, _) when a.state == 'trial_activation' => (
        Icons.hourglass_top,
        tr(context, 'Verifying engine on startup', 'در حال تأیید موتور هنگام راه‌اندازی'),
      ),
      (final a?, _) when a.operation == 'downloading' => (
        Icons.downloading,
        tr(context, 'Downloading engine', 'در حال دریافت موتور'),
      ),
      (final a?, _) when a.operation != null => (
        Icons.sync,
        tr(context, 'Engine update in progress', 'به‌روزرسانی موتور در حال انجام است'),
      ),
      (_, final d?) when d.step == DesktopEngineStep.downloading => (
        Icons.downloading,
        tr(context, 'Downloading engine', 'در حال دریافت موتور'),
      ),
      (_, final d?) when d.step == DesktopEngineStep.retrying => (
        Icons.schedule,
        tr(context, 'Waiting to retry', 'در انتظار تلاش دوباره'),
      ),
      (_, final d?) when d.step == DesktopEngineStep.deferred => (
        Icons.hourglass_top,
        tr(context, 'Verified download waiting to install', 'دریافت تأییدشده در انتظار نصب است'),
      ),
      (_, final d?) when const {
        DesktopEngineStep.checking,
        DesktopEngineStep.verifying,
        DesktopEngineStep.installing,
      }.contains(d.step) => (
        Icons.sync,
        tr(context, 'Engine update in progress', 'به‌روزرسانی موتور در حال انجام است'),
      ),
      (final a?, _) when a.failure != null || a.updateFailure != null => (
        Icons.info_outline,
        tr(context, 'Engine update needs attention', 'به‌روزرسانی موتور نیاز به بررسی دارد'),
      ),
      (_, final d?) when d.step == DesktopEngineStep.failed => (
        Icons.info_outline,
        tr(context, 'Engine update needs attention', 'به‌روزرسانی موتور نیاز به بررسی دارد'),
      ),
      (final a?, _) when a.enabled && a.update != null => (
        Icons.system_update_alt,
        tr(context, 'Verified update available', 'به‌روزرسانی تأییدشده موجود است'),
      ),
      (_, final d?) when d.step == DesktopEngineStep.available => (
        Icons.system_update_alt,
        tr(context, 'Verified update available', 'به‌روزرسانی تأییدشده موجود است'),
      ),
      (_, final d?) when d.step == DesktopEngineStep.installed => (
        Icons.check_circle_outline,
        tr(context, 'Engine installed and active', 'موتور نصب و فعال شده است'),
      ),
      (_, final d?) when d.step == DesktopEngineStep.current => (
        Icons.verified_outlined,
        tr(context, 'No newer approved engine', 'موتور تأییدشدهٔ جدیدتری موجود نیست'),
      ),
      _ when loadFailed => (
        Icons.info_outline,
        tr(context, 'Engine status unavailable', 'وضعیت موتور در دسترس نیست'),
      ),
      _ when state == null || (inventory == null && !standalone) => (
        Icons.hourglass_top,
        tr(context, 'Loading engine status', 'در حال دریافت وضعیت موتور'),
      ),
      _ when independent => (
        Icons.shield_outlined,
        tr(context, 'Signed engine updates', 'به‌روزرسانی امضاشدهٔ موتور'),
      ),
      _ when inventory?.strategy == UpdateStrategy.reviewedDesktopBundle => (
        Icons.info_outline,
        tr(context, 'Signed downloads not configured for this build', 'دریافت امضاشده برای این ساخت تنظیم نشده است'),
      ),
      _ => (
        Icons.system_update,
        tr(context, 'Updates through a signed app release', 'به‌روزرسانی از طریق نسخهٔ امضاشدهٔ برنامه'),
      ),
    };
    final pending = android?.pending;
    final automatic = state?.preferences.automatic;
    return ListTile(
      leading: Icon(icon),
      title: Text(tr(context, 'Engine updates', 'به‌روزرسانی موتور')),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (active != null)
            Text('yt-dlp $active', textDirection: TextDirection.ltr)
          else if (state != null && (standalone || inventory != null))
            Text(tr(context, 'No active engine reported', 'موتور فعالی گزارش نشده است')),
          Text(message),
          if (android?.requiresRestart == true && pending != null)
            Text('→ yt-dlp $pending', textDirection: TextDirection.ltr),
          if (automatic != null)
            Text(independent
                ? (automatic
                    ? tr(context, 'Automatic updates on', 'به‌روزرسانی خودکار روشن است')
                    : tr(context, 'Automatic updates off', 'به‌روزرسانی خودکار خاموش است'))
                : (automatic
                    ? tr(context, 'Automatic checks on', 'بررسی خودکار روشن است')
                    : tr(context, 'Automatic checks off', 'بررسی خودکار خاموش است'))),
        ],
      ),
      trailing: onTap == null ? null : const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

String engineBytes(BuildContext context, int bytes) {
  // MiB is explicit; it is not the decimal MB unit.
  if (bytes < 1024 * 1024) {
    return '${MaterialLocalizations.of(context).formatDecimal(bytes)} ${tr(context, 'bytes', 'بایت')}';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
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
        : '${MaterialLocalizations.of(context).formatDecimal((progress * 100).round())}%';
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
          value: progress,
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
        ? tr(context, 'Restore bundled engine?', 'موتور همراه برنامه بازگردانده شود؟')
        : tr(context, 'Roll back engine?', 'نسخهٔ قبلی موتور بازگردانده شود؟')),
    content: Text(restart
        ? tr(context, 'TuneHub reloads only the extraction engine when it is idle. Your music library and settings are kept.', 'تیون‌هاب فقط موتور استخراج را پس از پایان کار جاری بازراه‌اندازی می‌کند. کتابخانه و تنظیمات شما حفظ می‌شوند.')
        : tr(context, 'TuneHub will select a previously verified engine. Your music library and settings are kept.', 'تیون‌هاب یک موتور قبلاً تأییدشده را انتخاب می‌کند. کتابخانه و تنظیمات شما حفظ می‌شوند.')),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
      ),
      FilledButton(
        key: const Key('confirm-engine-recovery'),
        onPressed: () => Navigator.pop(context, true),
        child: Text(tr(context, 'Confirm', 'تأیید')),
      ),
    ],
  ),
) == true;
