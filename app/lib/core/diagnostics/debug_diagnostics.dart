import 'dart:io';

import 'package:flutter/foundation.dart';

/// The message callback must build its output from safe fields only.
void debugDiagnostic(String stage, String Function() message) {
  if (kDebugMode) debugPrint('[TuneHub] $stage ${message()}');
}

void debugDiagnosticError(
  String stage,
  Object error,
  StackTrace stack, {
  required String category,
  String? code,
}) {
  if (!kDebugMode) return;
  // Emit only recognized Dart stack frames. Absolute paths, URLs, arguments
  // and arbitrary text supplied by an exception never go to the console.
  final frames = _stackFrame.allMatches(stack.toString()).take(12);
  debugDiagnostic(
    stage,
    () => [
      'failure=$category exception=${error.runtimeType}${code == null ? '' : ' code=$code'}',
      for (final frame in frames) '  ${frame[1]} (${frame[2]})',
    ].join('\n'),
  );
}

final _stackFrame = RegExp(
  r'^#\d+ +([\w.$<> ]+) +\(((?:package:(?:tunehub_app|tunehub_ytdlp|media_kit)/|dart:)[\w/.-]+(?::\d+){1,2})\)\r?$',
  multiLine: true,
);


/// Explicit opt-in for temporary native-device diagnosis. Keep messages to
/// fixed stage names, enum names, status codes and numeric playback timing.
void switchTrace(String stage, String Function() message) {
  if (const bool.fromEnvironment('TUNEHUB_SWITCH_TRACE')) {
    final line = '[TuneHubSwitch] $stage ${message()}';
    debugPrint(line);
    // Release-mode stdout is not always routed into the USB console.
    // The temporary file is opt-in and contains only the same sanitized lines.
    try {
      final file = File('${Directory.systemTemp.path}/tunehub-switch-trace.txt');
      if (file.existsSync() && file.lengthSync() > 64 * 1024) {
        file.writeAsStringSync('');
      }
      file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    } on FileSystemException {
      // Diagnostic storage must never affect playback.
    }
  }
}

/// Opt-in stdout trace. Callers supply only fixed stages and safe scalar fields.
void recommendationTrace(String stage, String Function() message) {
  if (const bool.fromEnvironment('TUNEHUB_RECOMMENDATION_TRACE')) {
    debugPrint('[TuneHubRecommendation] $stage ${message()}');
  }
}
