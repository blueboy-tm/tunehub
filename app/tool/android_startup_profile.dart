import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('dev.tunehub/android_python_smoke');

/// Offline timing only: does not request any external service.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(
    home: Scaffold(body: Center(child: Text('Android startup profile'))),
  ));
  try {
    if (!Platform.isAndroid) throw StateError('Android required');
    for (var i = 1; i <= 3; i++) {
      final watch = Stopwatch()..start();
      final raw = await _channel.invokeMethod<String>('smoke').timeout(
        const Duration(seconds: 90),
      );
      watch.stop();
      final report = jsonDecode(raw!) as Map<String, dynamic>;
      if (report['ok'] != true || report['platform'] != 'android' ||
          report['python'] != '3.14.10' || report['calls'] != i) {
        throw StateError('Unexpected Python smoke result');
      }
      debugPrint('ANDROID_STARTUP call=$i total_ms=${watch.elapsedMilliseconds}');
    }
    debugPrint('ANDROID_STARTUP COMPLETE PASS');
  } catch (error) {
    debugPrint('ANDROID_STARTUP COMPLETE FAIL type=${error.runtimeType}');
  }
}
