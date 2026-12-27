import 'dart:typed_data';

/// Detects MP3 data that was cut off mid-stream.
abstract final class Mp3Check {
  static const _v1 = [
    [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320], // III
    [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384], // II
    [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448], // I
  ];
  static const _v2 = [
    [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],
    [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],
    [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256],
  ];
  static const _rates = {
    3: [44100, 48000, 32000], // MPEG-1
    2: [22050, 24000, 16000], // MPEG-2
    0: [11025, 12000, 8000], // MPEG-2.5
  };

  /// True if [bytes] starts with MPEG audio and no frame is cut short.
  /// Trailing tags or padding after the last frame are accepted.
  static bool isComplete(Uint8List bytes) {
    var pos = 0;
    if (bytes.length >= 10 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) {
      final size = (bytes[6] << 21) | (bytes[7] << 14) | (bytes[8] << 7) | bytes[9];
      pos = 10 + size;
    }
    var frames = 0;
    while (pos < bytes.length) {
      if (bytes[pos] != 0xFF) break;
      if (pos + 4 > bytes.length) return false;
      final length = _frameLength(bytes[pos + 1], bytes[pos + 2]);
      if (length == null) break;
      if (pos + length > bytes.length) return false;
      pos += length;
      frames++;
    }
    return frames > 0;
  }

  static int? _frameLength(int b1, int b2) {
    if (b1 & 0xE0 != 0xE0) return null;
    final version = (b1 >> 3) & 3;
    final layer = (b1 >> 1) & 3; // 1 = III, 2 = II, 3 = I
    final bitrateIndex = b2 >> 4;
    final rateIndex = (b2 >> 2) & 3;
    final rates = _rates[version];
    if (rates == null || layer == 0 || bitrateIndex == 0 || bitrateIndex == 15 || rateIndex == 3) return null;
    final bitrate = (version == 3 ? _v1 : _v2)[layer - 1][bitrateIndex] * 1000;
    final rate = rates[rateIndex];
    final padding = (b2 >> 1) & 1;
    if (layer == 3) return (12 * bitrate ~/ rate + padding) * 4;
    final samples = layer == 1 && version != 3 ? 72 : 144;
    return samples * bitrate ~/ rate + padding;
  }
}
