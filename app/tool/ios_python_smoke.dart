import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const MaterialApp(home: PythonSmoke()));

class PythonSmoke extends StatefulWidget {
  const PythonSmoke({super.key});

  @override
  State<PythonSmoke> createState() => _PythonSmokeState();
}

class _PythonSmokeState extends State<PythonSmoke> {
  static const _channel = MethodChannel('dev.tunehub/python_smoke');
  String _report = 'Starting…';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    final lines = <String>[];
    var passed = true;
    try {
      for (var i = 1; i <= 3; i++) {
        final watch = Stopwatch()..start();
        final raw = await _channel.invokeMethod<String>('smoke');
        final data = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
        watch.stop();
        passed = passed && data['ok'] == true && data['calls'] == i && data['platform'] == 'ios';
        final line = 'PYTHON #$i ${watch.elapsedMilliseconds}ms ${jsonEncode(data)}';
        debugPrint(line);
        lines.add(line);
      }
    } catch (error) {
      passed = false;
      lines.add('Python bridge failed: ${error.runtimeType}');
    }
    lines.add(passed ? 'PYTHON_SMOKE PASS' : 'PYTHON_SMOKE FAIL');
    debugPrint(lines.last);
    if (passed) {
      try {
        final watch = Stopwatch()..start();
        final raw = await _channel.invokeMethod<String>('httpsSmoke');
        final data = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
        watch.stop();
        final ok = data['ok'] == true &&
            data['verify_hostname'] == true &&
            data['verify_required'] == true;
        lines.add('PYTHON_HTTPS ${watch.elapsedMilliseconds}ms ${jsonEncode(data)}');
        debugPrint(lines.last);
        lines.add(ok ? 'PYTHON_HTTPS PASS' : 'PYTHON_HTTPS FAIL');
      } catch (error) {
        lines.add('PYTHON_HTTPS FAIL: ${error.runtimeType}');
      }
    } else {
      lines.add('PYTHON_HTTPS SKIP: Python smoke failed');
    }
    debugPrint(lines.last);
    if (passed && lines.last == 'PYTHON_HTTPS PASS') {
      var extracted = true;
      for (var i = 1; i <= 3; i++) {
        try {
          final watch = Stopwatch()..start();
          final raw = await _channel.invokeMethod<String>('soundcloudSmoke');
          final data = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
          watch.stop();
          extracted = extracted && data['ok'] == true && data['version'] == '2026.12.06';
          lines.add('SOUNDCLOUD #$i ${watch.elapsedMilliseconds}ms ${jsonEncode(data)}');
        } catch (error) {
          extracted = false;
          lines.add('SOUNDCLOUD #$i FAIL: ${error.runtimeType}');
        }
        debugPrint(lines.last);
        if (!extracted) break;
      }
      lines.add(extracted ? 'SOUNDCLOUD_SMOKE PASS' : 'SOUNDCLOUD_SMOKE FAIL');
    } else {
      lines.add('SOUNDCLOUD_SMOKE SKIP: Python/HTTPS gate failed');
    }
    debugPrint(lines.last);
    // Independent of network availability: this tests only the native engine.
    try {
      final watch = Stopwatch()..start();
      final raw = await _channel.invokeMethod<String>('quickjsSmoke');
      final data = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
      watch.stop();
      final ok = data['ok'] == true && data['version'] == '0.18.0' &&
          data['eval'] == true && data['exception'] == true &&
          data['interrupted'] == true && data['recovery'] == true;
      lines.add('QUICKJS ${watch.elapsedMilliseconds}ms ${jsonEncode(data)}');
      debugPrint(lines.last);
      lines.add(ok ? 'QUICKJS_SMOKE PASS' : 'QUICKJS_SMOKE FAIL');
    } catch (error) {
      lines.add('QUICKJS_SMOKE FAIL: ${error.runtimeType}');
    }
    debugPrint(lines.last);
    try {
      final watch = Stopwatch()..start();
      final raw = await _channel.invokeMethod<String>('pythonQuickjsSmoke');
      final data = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
      watch.stop();
      final ok = data['ok'] == true && data['version'] == '0.18.0' &&
          data['builtin'] == true && data['eval'] == true &&
          data['unicode'] == true && data['exception'] == true &&
          data['interrupted'] == true && data['recovery'] == true &&
          data['isolated'] == true && data['limits'] == true;
      lines.add('PYTHON_QUICKJS ${watch.elapsedMilliseconds}ms ${jsonEncode(data)}');
      debugPrint(lines.last);
      lines.add(ok ? 'PYTHON_QUICKJS_SMOKE PASS' : 'PYTHON_QUICKJS_SMOKE FAIL');
    } catch (error) {
      lines.add('PYTHON_QUICKJS_SMOKE FAIL: ${error.runtimeType}');
    }
    debugPrint(lines.last);
    if (lines.last == 'PYTHON_QUICKJS_SMOKE PASS' &&
        lines.contains('PYTHON_HTTPS PASS')) {
      var ejsPassed = true;
      const requestedRounds = int.fromEnvironment('TUNEHUB_EJS_ROUNDS', defaultValue: 3);
      final ejsRounds = requestedRounds.clamp(1, 10);
      for (var i = 1; i <= ejsRounds; i++) {
        try {
          final watch = Stopwatch()..start();
          final raw = await _channel.invokeMethod<String>('ejsSmoke');
          final data = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
          watch.stop();
          ejsPassed = ejsPassed && data['ok'] == true &&
              data['version'] == '2026.12.06' && data['ejs'] == '0.9.0' &&
              data['quickjs'] == '0.18.0' &&
              (data['js_successful_responses'] as int? ?? 0) > 0 &&
              data['js_errors'] == 0;
          lines.add('YOUTUBE_MUSIC #$i ${watch.elapsedMilliseconds}ms ${jsonEncode(data)}');
        } catch (error) {
          ejsPassed = false;
          lines.add('YOUTUBE_MUSIC #$i FAIL: ${error.runtimeType}');
        }
        debugPrint(lines.last);
        if (!ejsPassed) break;
        if (i < ejsRounds && ejsRounds > 3) {
          await Future<void>.delayed(const Duration(seconds: 3));
        }
      }
      lines.add(ejsPassed ? 'EJS_SMOKE PASS' : 'EJS_SMOKE FAIL');
    } else {
      lines.add('EJS_SMOKE SKIP: HTTPS/QuickJS gate failed');
    }
    debugPrint(lines.last);
    if (mounted) setState(() => _report = lines.join('\n\n'));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('TuneHub Python smoke')),
    body: SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: SelectableText(_report))),
  );
}
