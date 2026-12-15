import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/diagnostics/application/diagnostics_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';

class DiagnosticsScreen extends ConsumerWidget {
  const DiagnosticsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(diagnosticsViewProvider);
    final report = view.report;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          AppLocalizations.of(context)!.developerDiagnostics,
        ),
        actions: [
          if (view.saveReport case final save?)
            IconButton(
              tooltip: AppLocalizations.of(context)!.saveJsonReport,
              icon: const Icon(AppIcons.downloadSimple),
              onPressed: () async {
                try {
                  final path = await save(report);
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(path)));
                  }
                } on Exception {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          AppLocalizations.of(context)!.couldNotSaveTheReport,
                        ),
                      ),
                    );
                  }
                }
              },
            ),

          IconButton(
            tooltip: AppLocalizations.of(context)!.copyJsonReport,
            icon: const Icon(AppIcons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(AppLocalizations.of(context)!.reportCopied),
                  ),
                );
              }
            },
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SelectableText(report, textDirection: TextDirection.ltr),
        ),
      ),
    );
  }
}
