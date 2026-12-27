import 'dart:convert';
import 'dart:typed_data';

int _fnv1a(Uint8List bytes, int length) {
  var h = 0x811c9dc5;
  for (var i = 0; i < length; i++) {
    h = ((h ^ bytes[i]) * 0x01000193) & 0xffffffff;
  }
  return h;
}

/// Little-endian binary with a trailing checksum, so a damaged file is
/// detected and rebuilt instead of trusted.
final class ByteWriter {
  final _out = BytesBuilder();
  final _scratch = ByteData(4);

  void _take(int n) => _out.add(Uint8List.fromList(_scratch.buffer.asUint8List(0, n)));
  void u8(int v) => _out.addByte(v);
  void u16(int v) {
    _scratch.setUint16(0, v, Endian.little);
    _take(2);
  }

  void u32(int v) {
    _scratch.setUint32(0, v, Endian.little);
    _take(4);
  }

  void f32(double v) {
    _scratch.setFloat32(0, v, Endian.little);
    _take(4);
  }

  void string(String s) {
    final bytes = utf8.encode(s);
    u32(bytes.length);
    _out.add(bytes);
  }

  Uint8List finish() {
    final body = _out.toBytes();
    u32(_fnv1a(body, body.length));
    return _out.takeBytes();
  }
}

/// Reads what [ByteWriter] wrote; throws [FormatException] on damage.
final class ByteReader {
  ByteReader(this._bytes) : _data = ByteData.sublistView(_bytes), _end = _bytes.length - 4 {
    if (_end < 0 || _data.getUint32(_end, Endian.little) != _fnv1a(_bytes, _end)) {
      throw const FormatException('Damaged data.');
    }
  }

  final Uint8List _bytes;
  final ByteData _data;
  final int _end;
  var _pos = 0;

  int _advance(int n) {
    final at = _pos;
    if (n < 0 || at + n > _end) throw const FormatException('Truncated data.');
    _pos += n;
    return at;
  }

  int u8() => _data.getUint8(_advance(1));
  int u16() => _data.getUint16(_advance(2), Endian.little);
  int u32() => _data.getUint32(_advance(4), Endian.little);
  double f32() => _data.getFloat32(_advance(4), Endian.little);
  String string() {
    final n = u32();
    final at = _advance(n);
    return utf8.decode(Uint8List.sublistView(_bytes, at, at + n));
  }
}
