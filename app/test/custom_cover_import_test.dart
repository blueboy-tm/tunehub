import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/library/data/custom_cover_import.dart';
import 'package:tunehub_app/features/library/domain/personal_playlist.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('normalizes a local static image without keeping external metadata', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff234567), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(800, 600);
    try {
      final input = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final normalized = await normalizeCustomCover(input.buffer.asUint8List(input.offsetInBytes, input.lengthInBytes));
      PersonalPlaylist.validatePng(normalized);
      final data = ByteData.sublistView(normalized);
      expect(data.getUint32(16), 512);
      expect(data.getUint32(20), 384);
      expect(base64Decode(base64Encode(normalized)), normalized);
    } finally { image.dispose(); picture.dispose(); }
  });
  test('rejects invalid or oversized input', () async {
    await expectLater(normalizeCustomCover(Uint8List(12)), throwsFormatException);
    await expectLater(normalizeCustomCover(Uint8List(8 * 1024 * 1024 + 1)), throwsFormatException);
  });
}
