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
