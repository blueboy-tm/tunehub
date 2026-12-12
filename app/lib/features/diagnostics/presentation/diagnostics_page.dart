import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';

class DiagnosticsScreen extends StatelessWidget {
  final Discovery discovery;
  const DiagnosticsScreen({super.key, required this.discovery});

  @override
  Widget build(BuildContext context) {
    final report = discovery.exportDiagnostics();
    return Scaffold(
      appBar: AppBar(
        title: Text(
          tr(context, 'Developer diagnostics', 'عیب‌یابی توسعه‌دهنده'),
        ),
        actions: [
          if (discovery.saveReport case final save?)
            IconButton(
              tooltip: tr(context, 'Save JSON report', 'ذخیرهٔ گزارش JSON'),
              icon: const Icon(Icons.save_alt),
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
                          tr(
                            context,
                            'Could not save the report.',
                            'ذخیرهٔ گزارش ممکن نبود.',
                          ),
                        ),
                      ),
                    );
                  }
                }
              },
            ),

          IconButton(
            tooltip: tr(context, 'Copy JSON report', 'کپی گزارش JSON'),
            icon: const Icon(Icons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(tr(context, 'Report copied', 'گزارش کپی شد')),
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
