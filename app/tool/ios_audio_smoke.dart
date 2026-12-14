import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const MaterialApp(home: AudioSmoke()));
}

// Local synthetic stereo PCM; independent of yt-dlp, WebKit, and networking.
Uint8List _tone(int rate) {
  const seconds = 5;
  final frames = seconds * rate;
  final data = ByteData(44 + frames * 4);
  void tag(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      data.setUint8(offset + i, value.codeUnitAt(i));
    }
  }
  tag(0, 'RIFF');
  data.setUint32(4, data.lengthInBytes - 8, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 2, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 4, Endian.little);
  data.setUint16(32, 4, Endian.little);
  data.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  data.setUint32(40, frames * 4, Endian.little);
  for (var i = 0; i < frames; i++) {
    final sample = (2500 * math.sin(2 * math.pi * 440 * i / rate)).round();
    data.setInt16(44 + i * 4, sample, Endian.little);
    data.setInt16(46 + i * 4, sample, Endian.little);
  }
  return data.buffer.asUint8List();
}

class AudioSmoke extends StatefulWidget {
  const AudioSmoke({super.key});

  @override
  State<AudioSmoke> createState() => _AudioSmokeState();
}

class _AudioSmokeState extends State<AudioSmoke> {
  String report = 'Tap Run to play two quiet synthetic tones.';
  bool running = false;

  Future<void> run() async {
    if (running || !Platform.isIOS) return;
    setState(() => running = true);
    final directory = await Directory.systemTemp.createTemp('tunehub-tone-');
    try {
      for (final rate in [44100, 48000]) {
        final file = await File('${directory.path}/$rate.wav').writeAsBytes(_tone(rate));
        final player = Player(configuration: const PlayerConfiguration(vo: 'null'));
        var errors = 0;
        final sub = player.stream.error.listen((_) => errors++);
        try {
          final native = player.platform as NativePlayer;
          await native.future;
          // A real output is mandatory; never count ao=null as a pass.
          await native.setProperty('ao', 'audiounit');
          await native.setProperty('vid', 'no');
          await player.setVolume(50);
          await player.open(Media(file.path), play: true).timeout(const Duration(seconds: 10));
          final watch = Stopwatch()..start();
          while (player.state.position < const Duration(seconds: 2) &&
              errors == 0 && watch.elapsed < const Duration(seconds: 10)) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          final ao = await native.getProperty('current-ao');
          final sampleRate = await native.getProperty('audio-out-params/samplerate');
          final ok = errors == 0 &&
              ao == 'audiounit' &&
              (int.tryParse(sampleRate) ?? 0) > 0 &&
              player.state.position >= const Duration(seconds: 2);
          debugPrint('IOS_AUDIO rate=$rate real_output=${ao == 'audiounit'} '
              'sample_rate=$sampleRate errors=$errors pass=$ok');
          if (!ok) throw StateError('Audio output failed');
        } finally {
          await sub.cancel();
          await player.dispose();
        }
      }
      if (mounted) setState(() => report = 'Native AudioUnit checks PASS. Confirm you heard both tones.');
      debugPrint('IOS_AUDIO_SMOKE PASS (audibility requires listening)');
    } catch (error) {
      if (mounted) setState(() => report = 'Audio smoke FAIL: ${error.runtimeType}');
      debugPrint('IOS_AUDIO_SMOKE FAIL: ${error.runtimeType}');
    } finally {
      await directory.delete(recursive: true);
      if (mounted) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('iOS AudioUnit smoke')),
    body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(report),
      ElevatedButton(onPressed: running ? null : run, child: const Text('Run')),
    ])),
  );
}
