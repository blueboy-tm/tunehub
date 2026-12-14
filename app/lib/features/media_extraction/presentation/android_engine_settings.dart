import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';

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
      'trial_activation' => tr(
        context,
        'Testing engine on startup',
        'در حال آزمایش موتور هنگام راه‌اندازی',
      ),
      'rollback_required' => tr(
        context,
        'Engine recovery required',
        'بازیابی موتور لازم است',
      ),
      _ when status.verified => tr(
        context,
        'Active modular engine verified',
        'یکپارچگی موتور فعال تأیید شده است',
      ),
      _ => tr(context, 'Bundled engine', 'موتور همراه برنامه'),
    };
    final operation = switch (status.operation) {
      'checking' => tr(
        context,
        'Checking approved releases',
        'در حال بررسی نسخه‌های تأییدشده',
      ),
      'downloading' => tr(context, 'Downloading engine', 'در حال دریافت موتور'),
      'verifying' || 'staged' => tr(
        context,
        'Verifying and preparing engine',
        'در حال تأیید و آماده‌سازی موتور',
      ),
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (status.ytDlp case final active?)
          ListTile(
            title: Text(tr(context, 'Active engine', 'موتور فعال')),
            subtitle: Text(
              'yt-dlp $active · EJS ${status.ejs ?? '–'}',
              textDirection: TextDirection.ltr,
            ),
          ),
        ListTile(
          title: Text(integrity),
          subtitle: Text(
            status.enabled
                ? tr(
                    context,
                    'Standalone engine updates',
                    'به‌روزرسانی مستقل موتور',
                  )
                : tr(
                    context,
                    'This build or Android version uses signed app updates',
                    'این ساخت یا نسخهٔ اندروید از به‌روزرسانی امضاشدهٔ برنامه استفاده می‌کند',
                  ),
          ),
        ),
        if (status.requiresRestart)
          ListTile(
            leading: const Icon(Icons.refresh),
            title: Text(
              tr(
                context,
                'Restart TuneHub to finish the engine change',
                'برای تکمیل تغییر موتور، برنامه را دوباره راه‌اندازی کنید',
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (status.pending != null)
                  Text('yt-dlp ${status.pending}', textDirection: TextDirection.ltr),
                Text(tr(context,
                  'Please fully close and reopen TuneHub. If the change remains pending, use Force stop in Android App info, then reopen. Do not clear app data.',
                  'تیون‌هاب را کاملاً ببندید و دوباره باز کنید. اگر تغییر همچنان در انتظار است، از توقف اجباری در اطلاعات برنامهٔ اندروید استفاده کنید و دوباره برنامه را باز کنید. داده‌های برنامه را پاک نکنید.',
                )),
              ],
            ),
          ),
        if (reason != null)
          ListTile(
            title: Text(_reason(context, reason)),
            leading: const Icon(Icons.info_outline),
          ),
        if (busy && operation != null) ...[
          ListTile(
            title: Text(operation),
            trailing: status.operation == 'staged'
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
              tr(context, 'Download verified engine', 'دریافت موتور تأییدشده'),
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
              tr(
                context,
                'Roll back to previous verified engine',
                'بازگردانی موتور تأییدشدهٔ قبلی',
              ),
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
              tr(
                context,
                'Restore bundled engine',
                'بازگردانی موتور همراه برنامه',
              ),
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
    'activation_interrupted' || 'engine_initialization_failed' => tr(
      context,
      'Engine startup failed. TuneHub will use a verified fallback.',
      'راه‌اندازی موتور ناموفق بود. برنامه از موتور پشتیبان تأییدشده استفاده می‌کند.',
    ),
    'integrity_invalid' ||
    'archive_invalid' ||
    'signature_invalid' ||
    'checksum_invalid' ||
    'manifest_invalid' ||
    'release_revoked' => tr(
      context,
      'The engine package failed verification',
      'بستهٔ موتور تأیید نشد',
    ),
    'runtime_incompatible' || 'components_incompatible' => tr(
      context,
      'The engine is incompatible with this app version',
      'موتور با این نسخهٔ برنامه سازگار نیست',
    ),
    'cancelled' => tr(context, 'Download cancelled', 'دریافت لغو شد'),
    'network_timeout' || 'network_transient' => tr(
      context,
      'Temporary network problem. Automatic updates may retry; you can also check again later.',
      'اختلال موقت شبکه. به‌روزرسانی خودکار ممکن است دوباره تلاش کند؛ بعداً نیز می‌توانید بررسی کنید.',
    ),
    'release_unavailable' => tr(
      context,
      'The approved release feed is unavailable. Try again later.',
      'مسیر انتشار تأییدشده در دسترس نیست. بعداً دوباره تلاش کنید.',
    ),
    'storage_invalid' => tr(
      context,
      'Engine update storage is unavailable',
      'فضای ذخیره‌سازی به‌روزرسانی موتور در دسترس نیست',
    ),
    _ => tr(
      context,
      'Engine update could not be completed',
      'به‌روزرسانی موتور کامل نشد',
    ),
  };
}
