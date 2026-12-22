import 'dart:typed_data';

int mp3FrameSize(Uint8List bytes, int i) {
  if (i + 3 >= bytes.length || bytes[i] != 0xff) return 0;
  final b1 = bytes[i + 1], b2 = bytes[i + 2];
  final version = (b1 >> 3) & 3;
  final bitrateIndex = b2 >> 4, sampleIndex = (b2 >> 2) & 3;
  if ((b1 & 0xe6) != 0xe2 ||
      version == 1 ||
      bitrateIndex == 0 ||
      bitrateIndex == 15 ||
      sampleIndex == 3) {
    return 0;
  }
  const bitrates1 = [
    0,
    32,
    40,
    48,
    56,
    64,
    80,
    96,
    112,
    128,
    160,
    192,
    224,
    256,
    320,
  ];
  const bitrates2 = [
    0,
    8,
    16,
    24,
    32,
    40,
    48,
    56,
    64,
    80,
    96,
    112,
    128,
    144,
    160,
  ];
  final samples =
      const [44100, 48000, 32000][sampleIndex] >>
      (version == 3
          ? 0
          : version == 2
          ? 1
          : 2);
  final bitrate = (version == 3 ? bitrates1 : bitrates2)[bitrateIndex];
  return (version == 3 ? 144000 : 72000) * bitrate ~/ samples + ((b2 >> 1) & 1);
}

/// A structurally complete ADTS header with a valid declared frame length.
int adtsFrameSize(Uint8List bytes, int offset) {
  if (offset < 0 ||
      offset + 7 > bytes.length ||
      bytes[offset] != 0xff ||
      (bytes[offset + 1] & 0xf6) != 0xf0 ||
      (bytes[offset + 2] & 0x3c) == 0x3c) {
    return 0;
  }
  final size =
      ((bytes[offset + 3] & 3) << 11) |
      (bytes[offset + 4] << 3) |
      (bytes[offset + 5] >> 5);
  final header = (bytes[offset + 1] & 1) != 0 ? 7 : 9;
  return size > header ? size : 0;
}
