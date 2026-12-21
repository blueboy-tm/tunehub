import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A best-effort, bounded iOS execution window, not an audio session.
abstract interface class PlaybackStartupProtection {
  PlaybackStartupWindow begin(void Function() expired);
}

abstract interface class PlaybackStartupWindow {
  Future<void> get ready;
  void end();
}

final playbackStartupProtectionProvider = Provider<PlaybackStartupProtection?>(
  (ref) => Platform.isIOS ? _IosStartupProtection() : null,
);

class _IosStartupProtection implements PlaybackStartupProtection {
  _IosStartupProtection() {
    _channel.setMethodCallHandler(_handle);
  }

  static const _channel = MethodChannel('dev.tunehub/playback_startup');
  static int _nextId = 0;
  (int, void Function())? _active;

  Future<void> _handle(MethodCall call) async {
    final active = _active;
    if (call.method == 'expired' &&
        active != null &&
        call.arguments == active.$1) {
      _active = null;
      active.$2();
    }
  }

  @override
  PlaybackStartupWindow begin(void Function() expired) {
    final id = ++_nextId;
    _active = (id, expired);
    return _IosStartupWindow(_invoke('begin', id), () {
      if (_active?.$1 != id) return;
      _active = null;
      unawaited(_invoke('end', id));
    });
  }

  Future<void> _invoke(String method, int id) async {
    try {
      await _channel
          .invokeMethod<Object?>(method, id)
          .timeout(const Duration(seconds: 1));
    } on PlatformException {
      // The normal foreground pipeline must work without a granted window.
    } on MissingPluginException {
      // An older native host does not support this optional protection.
    } on TimeoutException {
      // Do not block the first resolve waiting for the platform channel.
    }
  }
}

class _IosStartupWindow implements PlaybackStartupWindow {
  _IosStartupWindow(this.ready, this._end);

  @override
  final Future<void> ready;
  final void Function() _end;

  @override
  void end() => _end();
}
