import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('dev.tunehub/android_python_smoke');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('Android Python smoke')))));
  try {
    if (!Platform.isAndroid) throw StateError('Android required');
    final mainInfo = jsonDecode((await _channel.invokeMethod<String>('mainProcessInfo'))!) as Map<String, dynamic>;
    final workerInfo = jsonDecode((await _channel.invokeMethod<String>('processInfo'))!) as Map<String, dynamic>;
    if (mainInfo['pid'] == workerInfo['pid'] || workerInfo['pid'] is! int ||
        !(workerInfo['process'] as String).endsWith(':extraction')) {
      throw StateError('Extraction is not in its own process');
    }
    final large = await _channel.invokeMethod<String>('largeReplySmoke');
    if (large == null || large.length != 2 * 1024 * 1024 ||
        large.codeUnits.any((value) => value != 120)) {
      throw StateError('Large IPC reply mismatch');
    }
    debugPrint('ANDROID_EXTRACTION_IPC PASS main=${mainInfo["pid"]} worker=${workerInfo["pid"]}');
    for (var i = 1; i <= 3; i++) {
      final watch = Stopwatch()..start();
      final raw = await _channel.invokeMethod<String>('smoke').timeout(
        const Duration(seconds: 90),
      );
      watch.stop();
      final report = jsonDecode(raw!) as Map<String, dynamic>;
      debugPrint('ANDROID_PYTHON #$i ${watch.elapsedMilliseconds}ms $raw');
      if (report['ok'] != true || report['python'] != '3.14.10' ||
          report['platform'] != 'android' || report['calls'] != i) {
        throw StateError('Unexpected Python smoke report');
      }
    }
    debugPrint('ANDROID_PYTHON_SMOKE PASS');
    final watch = Stopwatch()..start();
    final raw = await _channel.invokeMethod<String>('httpsSmoke').timeout(
      const Duration(seconds: 60),
    );
    watch.stop();
    final report = jsonDecode(raw!) as Map<String, dynamic>;
    debugPrint('ANDROID_PYTHON_HTTPS ${watch.elapsedMilliseconds}ms $raw');
    if (report['ok'] != true || report['status'] != 200 ||
        report['verify_required'] != true || report['verify_hostname'] != true ||
        (report['default_ca_count'] as int? ?? 0) <= 0) {
      throw StateError('Unexpected HTTPS smoke report');
    }
    debugPrint('ANDROID_PYTHON_HTTPS PASS');
    for (var i = 1; i <= 3; i++) {
      final scWatch = Stopwatch()..start();
      final scRaw = await _channel.invokeMethod<String>('soundcloudSmoke').timeout(
        const Duration(seconds: 90),
      );
      scWatch.stop();
      final scReport = jsonDecode(scRaw!) as Map<String, dynamic>;
      debugPrint('ANDROID_SOUNDCLOUD #$i ${scWatch.elapsedMilliseconds}ms $scRaw');
      if (scReport['ok'] != true || scReport['version'] != '2026.12.06' ||
          scReport['platform'] != 'android' ||
          scReport['extractor'] != 'Soundcloud' ||
          scReport['id'] != '2385682923' ||
          scReport['errors'] != 0 ||
          (scReport['audio_formats'] as int? ?? 0) <= 0) {
        throw StateError('Unexpected SoundCloud smoke report');
      }
    }
    debugPrint('ANDROID_SOUNDCLOUD_SMOKE PASS');
  } catch (error) {
    debugPrint('ANDROID_PYTHON_HTTPS_OR_SOUNDCLOUD FAIL: $error');
  }
  // Offline V8 and Python-to-V8 boundary, including timeout and recovery.
  try {
    final watch = Stopwatch()..start();
    final raw = await _channel.invokeMethod<String>('v8Smoke').timeout(
      const Duration(seconds: 90),
    );
    watch.stop();
    final report = jsonDecode(raw!) as Map<String, dynamic>;
    debugPrint('ANDROID_V8 ${watch.elapsedMilliseconds}ms $raw');
    const checks = [
      'ok', 'builtin', 'eval', 'unicode', 'exception', 'interrupted',
      'recovery', 'isolated', 'limits', 'clone', 'no_host',
    ];
    if (report['version'] != '6.0.2' ||
        !checks.every((key) => report[key] == true)) {
      throw StateError('Unexpected V8 smoke report');
    }
    debugPrint('ANDROID_V8_SMOKE PASS');
  } catch (error) {
    debugPrint('ANDROID_V8_SMOKE FAIL: ${error.runtimeType}');
  }
  // Real YouTube Music metadata extraction through the bundled EJS provider.
  try {
    for (var i = 1; i <= 3; i++) {
      final watch = Stopwatch()..start();
      final raw = await _channel.invokeMethod<String>('ejsSmoke').timeout(
        const Duration(seconds: 120),
      );
      watch.stop();
      final report = jsonDecode(raw!) as Map<String, dynamic>;
      debugPrint('ANDROID_EJS #$i ${watch.elapsedMilliseconds}ms $raw');
      if (report['ok'] != true || report['version'] != '2026.12.06' ||
          report['ejs'] != '0.9.0' || report['javet'] != '6.0.2' ||
          report['platform'] != 'android' || report['id'] != 'qyP_Vi_DHIQ' ||
          report['errors'] != 0 || report['js_errors'] != 0 ||
          (report['js_calls'] as int? ?? 0) <= 0 ||
          (report['js_successful_responses'] as int? ?? 0) <= 0 ||
          (report['audio_formats'] as int? ?? 0) <= 0) {
        throw StateError('Unexpected EJS smoke report');
      }
    }
    debugPrint('ANDROID_EJS_SMOKE PASS');
  } catch (error) {
    debugPrint('ANDROID_EJS_SMOKE FAIL: ${error.runtimeType}');
  }
}
