import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';

typedef DiagnosticsView = ({
  String report,
  Future<String> Function(String)? saveReport,
});

/// Snapshot on entry; avoid rebuilding an open report for each network event.
final diagnosticsViewProvider = Provider.autoDispose<DiagnosticsView>((ref) {
  final session = ref.watch(discoveryProvider);
  return (report: session.exportDiagnostics(), saveReport: session.saveReport);
});
