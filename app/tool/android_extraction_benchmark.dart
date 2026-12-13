import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extraction_provider.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/android_ytdlp_backend.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';

const _sc = 'https://soundcloud.com/reza-pishro-rail/mirrors';
const _ym = 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ';
const _interval = Duration(seconds: 3);
const _settle = Duration(seconds: 10);

void main() => runApp(const MaterialApp(home: _Benchmark()));

class _Memory {
  final int rss;
  final int peak;
  const _Memory(this.rss, this.peak);

  factory _Memory.read() {
    final rss = ProcessInfo.currentRss;
    final peak = ProcessInfo.maxRss;
    if (rss <= 0 || peak <= 0) {
      throw const ExtractionException('memory_metrics_unavailable');
    }
    return _Memory(rss, peak);
  }

  String get fields => 'rss_mib=${_mib(rss)} peak_rss_mib=${_mib(peak)}';
}

String _mib(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(2);

String _median(List<int> samples) {
  if (samples.isEmpty) return 'NA';
  final sorted = [...samples]..sort();
  final middle = sorted.length ~/ 2;
  final value = sorted.length.isOdd
      ? sorted[middle].toDouble()
      : (sorted[middle - 1] + sorted[middle]) / 2;
  return value.toStringAsFixed(1);
}

// Keep full metadata local to this call. Only counts and timings escape it.
Future<int> _extract(MediaExtractor extractor, String provider) async {
  final watch = Stopwatch()..start();
  final media = await extractor.extractUrl(
    provider == 'SC' ? _sc : _ym,
    provider: provider,
  );
  watch.stop();
  final audio = media.formats
      .where((f) => f.kind == MediaFormatKind.audio && !f.hasDrm)
      .length;
  final expectedId = provider == 'SC' ? '2385682923' : 'qyP_Vi_DHIQ';
  if (media.id != expectedId ||
      audio == 0 ||
      media.warnings.contains('javascript_runtime_warning')) {
    throw const ExtractionException('unexpected_result');
  }
  return watch.elapsedMilliseconds;
}

class _Benchmark extends StatefulWidget {
  const _Benchmark();

  @override
  State<_Benchmark> createState() => _BenchmarkState();
}

class _BenchmarkState extends State<_Benchmark> {
  final _lines = <String>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  void _log(String line) {
    final tagged = 'ANDROID_BENCH $line';
    debugPrint(tagged);
    if (mounted) setState(() => _lines.add(tagged));
  }

  Future<void> _run() async {
    final container = ProviderContainer();
    final times = <String, List<int>>{'SC': [], 'YM': []};
    final counts = <String, int>{'SC': 0, 'YM': 0};
    _Memory? baseline;
    String current = 'setup';
    String? failure;
    try {
      if (!Platform.isAndroid) {
        throw const ExtractionException('wrong_platform');
      }
      final backend = container.read(extractionBackendProvider);
      if (backend is! AndroidYtDlpBackend) {
        throw const ExtractionException('wrong_backend');
      }
      final extractor = MediaExtractor(
        backend: backend,
        providerEnabled: (_) => true,
        policyGeneration: () => 0,
      );
      baseline = _Memory.read();
      _log('START pid=$pid sc_target=5 ym_target=10 ${baseline.fields}');

      // First SC includes lazy startup; last four SC calls check that the
      // same process and interpreter remain usable after all YM calls.
      final sequence = ['SC', ...List.filled(10, 'YM'), ...List.filled(4, 'SC')];
      for (var index = 0; index < sequence.length; index++) {
        if (!mounted) return;
        final provider = sequence[index];
        final number = counts[provider]! + 1;
        counts[provider] = number;
        current = '$provider#$number';
        final before = _Memory.read();
        _log('BEGIN $current ${before.fields}');
        final elapsed = await _extract(extractor, provider);
        times[provider]!.add(elapsed);
        final after = _Memory.read();
        _log('PASS $current ms=$elapsed ${after.fields} '
            'rss_delta_mib=${_mib(after.rss - before.rss)}');
        if (index + 1 < sequence.length) {
          await Future<void>.delayed(_interval);
        }
      }
    } on ExtractionException catch (error) {
      failure = '$current ${error.code}';
    } catch (_) {
      failure = '$current unexpected_error';
    } finally {
      container.dispose();
    }

    if (!mounted) return;
    if (failure != null) _log('FAIL $failure');
    final sc = times['SC']!;
    final ym = times['YM']!;
    _log('SUMMARY sc_ok=${sc.length}/5 ym_ok=${ym.length}/10 '
        'sc_median_ms=${_median(sc)} '
        'sc_warm_median_ms=${_median(sc.skip(1).toList())} '
        'ym_median_ms=${_median(ym)}');
    if (baseline != null) {
      try {
        final end = _Memory.read();
        _log('END ${end.fields} '
            'rss_delta_mib=${_mib(end.rss - baseline.rss)}');
        await Future<void>.delayed(_settle);
        final idle = _Memory.read();
        _log('IDLE_10S ${idle.fields} '
            'rss_delta_mib=${_mib(idle.rss - baseline.rss)}');
      } catch (_) {
        failure ??= 'memory_metrics_unavailable';
        _log('MEMORY_UNAVAILABLE');
      }
    }
    final passed = failure == null && sc.length == 5 && ym.length == 10;
    _log(passed ? 'COMPLETE PASS' : 'COMPLETE FAIL');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: SingleChildScrollView(child: Text(_lines.join('\n'))),
    ),
  );
}
