import 'dart:convert';
import 'dart:typed_data';

/// Normalized, bounded user artwork. Only PNG bytes are stored, never the
/// original external path, filename, URL or provider metadata.
class CustomCover {
  static const maxBytes = 2 * 1024 * 1024;
  static const maxEncodedLength = ((maxBytes + 2) ~/ 3) * 4;
  final String encoded;
  late final Uint8List bytes = base64Decode(encoded).asUnmodifiableView();

  CustomCover._(this.encoded);

  factory CustomCover.fromBytes(Uint8List bytes) {
    validatePng(bytes);
    return CustomCover._(base64Encode(bytes));
  }

  static CustomCover? read(Object? value) {
    if (value is! String || value.length > maxEncodedLength) return null;
    try {
      final cover = CustomCover._(value);
      validatePng(cover.bytes);
      return cover;
    } on FormatException {
      return null;
    }
  }

  static void validatePng(Uint8List bytes) {
    const signature = [137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length < 33 || bytes.length > maxBytes ||
        !List.generate(8, (i) => bytes[i] == signature[i]).every((v) => v) ||
        String.fromCharCodes(bytes.sublist(12, 16)) != 'IHDR') {
      throw const FormatException('Invalid custom cover');
    }
    final header = ByteData.sublistView(bytes);
    final width = header.getUint32(16), height = header.getUint32(20);
    if (width < 1 || height < 1 || width > 512 || height > 512) {
      throw const FormatException('Invalid custom cover dimensions');
    }
  }
}
