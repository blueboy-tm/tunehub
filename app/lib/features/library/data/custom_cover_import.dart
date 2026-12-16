import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';

import '../domain/personal_playlist.dart';

/// Native document picker, limited to explicitly selected JPEG/PNG files.
/// Re-encode a bounded static image to strip external metadata and paths.
Future<Uint8List?> pickCustomCover() async {
  const group = XTypeGroup(label: 'JPEG/PNG', extensions: ['jpg', 'jpeg', 'png'],
      mimeTypes: ['image/jpeg', 'image/png'],
      uniformTypeIdentifiers: ['public.jpeg', 'public.png']);
  final file = await openFile(acceptedTypeGroups: [group]);
  if (file == null) return null;
  const maxInput = 8 * 1024 * 1024;
  // Read through a bounded stream even if the file changes after length().
  if (await file.length() > maxInput) throw const FormatException('Cover too large');
  final collected = BytesBuilder(copy: false);
  await for (final chunk in file.openRead()) {
    if (collected.length + chunk.length > maxInput) {
      throw const FormatException('Cover too large');
    }
    collected.add(chunk);
  }
  return normalizeCustomCover(collected.takeBytes());
}

Future<Uint8List> normalizeCustomCover(Uint8List input) async {
  if (input.length < 8 || input.length > 8 * 1024 * 1024) {
    throw const FormatException('Invalid cover size');
  }
  final png = input[0] == 137 && input[1] == 80 && input[2] == 78 && input[3] == 71;
  final jpeg = input[0] == 255 && input[1] == 216 && input[2] == 255;
  if (!png && !jpeg) throw const FormatException('Unsupported cover format');
  final buffer = await ui.ImmutableBuffer.fromUint8List(input);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final width = descriptor.width, height = descriptor.height;
      if (width < 1 || height < 1 || width > 8192 || height > 8192 ||
          width * height > 32000000) {
        throw const FormatException('Cover dimensions too large');
      }
      final scale = 512 / (width > height ? width : height);
      final codec = await descriptor.instantiateCodec(
        targetWidth: scale < 1 ? (width * scale).round().clamp(1, 512).toInt() : width,
        targetHeight: scale < 1 ? (height * scale).round().clamp(1, 512).toInt() : height,
      );
      try {
        if (codec.frameCount != 1) throw const FormatException('Animated cover unsupported');
        final frame = await codec.getNextFrame();
        try {
          final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.png);
          if (bytes == null) throw const FormatException('Cover encoding failed');
          final result = bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
          PersonalPlaylist.validatePng(result);
          return result;
        } finally { frame.image.dispose(); }
      } finally { codec.dispose(); }
    } finally { descriptor.dispose(); }
  } finally { buffer.dispose(); }
}
