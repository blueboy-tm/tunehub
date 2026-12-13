import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extraction_provider.dart';
import 'package:tunehub_app/features/media_extraction/application/media_extractor.dart';
import 'package:tunehub_app/features/media_extraction/data/android_ytdlp_backend.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';

void main() => runApp(const MaterialApp(home: _Smoke()));

class _Smoke extends StatefulWidget {
  const _Smoke();
  @override
  State<_Smoke> createState() => _SmokeState();
}

class _SmokeState extends State<_Smoke> {
  String report = 'Starting…';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => run());
  }

  Future<void> run() async {
    final container = ProviderContainer();
    final lines = <String>[];
    var current = 'setup';
    try {
      final backend = container.read(extractionBackendProvider);
      if (backend is! AndroidYtDlpBackend) {
        throw const ExtractionException('wrong_backend');
      }
      final extractor = MediaExtractor(backend: backend,
          providerEnabled: (_) => true, policyGeneration: () => 0);
      for (final (provider, url, id) in [
        ('SC', 'https://soundcloud.com/reza-pishro-rail/mirrors', '2385682923'),
        ('YM', 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ', 'qyP_Vi_DHIQ'),
      ]) {
        for (var i = 1; i <= 3; i++) {
          current = '$provider #$i';
          final watch = Stopwatch()..start();
          final media = await extractor.extractUrl(url, provider: provider);
          final audio = media.formats.where((f) => f.kind == MediaFormatKind.audio && !f.hasDrm).length;
          if (media.id != id || audio == 0 || media.warnings.contains('javascript_runtime_warning')) {
            throw const ExtractionException('unexpected_result');
          }
          final line = '$provider #$i ${watch.elapsedMilliseconds}ms '
              'raw=${(media.raw["formats"] as List).length} filtered=${media.formats.length} audio=$audio '
              'warnings=${media.warnings.join(",")}';
          lines.add(line);
          debugPrint(line);
        }
      }
      lines.add('ANDROID_EXTRACTION PASS');
    } on ExtractionException catch (error) {
      lines.add('ANDROID_EXTRACTION FAIL: $current ${error.code}');
    } catch (_) {
      lines.add('ANDROID_EXTRACTION FAIL: $current unexpected_error');
    } finally {
      container.dispose();
    }
    debugPrint(lines.last);
    if (mounted) setState(() => report = lines.join('\n'));
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: SafeArea(child: SingleChildScrollView(child: Text(report))));
}
