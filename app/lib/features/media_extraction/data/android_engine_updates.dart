import 'package:flutter/services.dart';

enum AndroidEngineAction { check, install, cancel, rollback, restore, reload }

class AndroidEngineStatus {
  AndroidEngineStatus.fromMap(Map<Object?, Object?> values)
    : standalone = values['standalone'] == true,
      enabled = values['enabled'] == true,
      verified = values['verifiedModular'] == true,
      requiresRestart = values['restartRequired'] == true,
      canRestore = values['canRestore'] == true,
      state = values['state'] as String? ?? 'bundled',
      operation = values['operation'] as String?,
      failure = values['failure'] as String?,
      updateFailure = values['updateFailure'] as String?,
      ytDlp = values['activeYtDlp'] as String?,
      ejs = values['activeEjs'] as String?,
      previous = values['previous'] as String?,
      pending = values['pending'] as String?,
      update = values['updateVersion'] as String?,
      updateEjs = values['updateEjs'] as String?,
      downloaded = values['receivedBytes'] as int? ?? 0,
      size = values['downloadBytes'] as int?;

  final bool standalone, enabled, verified, requiresRestart, canRestore;
  final String state;
  final String? operation,
      failure,
      updateFailure,
      ytDlp,
      ejs,
      previous,
      pending,
      update,
      updateEjs;
  final int downloaded;
  final int? size;

  double? get progress {
    final total = size;
    return total != null && total > 0 ? (downloaded / total).clamp(0, 1) : null;
  }
}

class AndroidEngineUpdates {
  const AndroidEngineUpdates([
    this.channel = const MethodChannel('dev.tunehub/engine_updates'),
  ]);
  final MethodChannel channel;

  Future<AndroidEngineStatus> status() => _invoke('status');
  Future<AndroidEngineStatus> perform(AndroidEngineAction action) =>
      _invoke(action.name);

  Future<AndroidEngineStatus> _invoke(String method) async {
    final values = await channel.invokeMapMethod<Object?, Object?>(method);
    return AndroidEngineStatus.fromMap(values ?? const {});
  }
}
