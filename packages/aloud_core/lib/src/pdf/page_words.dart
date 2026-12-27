import 'dart:typed_data';

import '../text/word_tokens.dart';
import '../util/binary.dart';
import 'page_box.dart';

/// The words of one PDF page and where each sits, in PDF page space: the text
/// plus four numbers per word. Enough to index the page without the PDF
/// engine, and small enough to hold for a whole book during import.
final class PageWords {
  PageWords._(this.text, this.spans, this._boxes);

  /// [charBoxes] holds one box per UTF-16 code unit of [text]; null or empty
  /// boxes carry no position.
  factory PageWords.fromChars(String text, List<PageBox?> charBoxes) {
    final spans = WordTokenizer.spans(text);
    final boxes = Float32List(spans.length * 4);
    for (var i = 0; i < spans.length; i++) {
      final box = PageBox.unionOf(charBoxes.getRange(spans[i].start, spans[i].end).nonNulls);
      if (box != null) boxes.setRange(i * 4, i * 4 + 4, [box.left, box.top, box.right, box.bottom]);
    }
    return PageWords._(text, spans, boxes);
  }

  /// From text recognition: every line's text and the box of each element
  /// (roughly a word) in it, already converted to PDF page space.
  factory PageWords.fromOcr(List<({String text, List<({String text, PageBox box})> elements})> lines) {
    final text = [for (final l in lines) l.text].join('\n');
    final chars = List<PageBox?>.filled(text.length, null);
    var lineStart = 0;
    for (final line in lines) {
      var cursor = 0;
      for (final element in line.elements) {
        final at = line.text.indexOf(element.text, cursor);
        if (at < 0) continue;
        cursor = at + element.text.length;
        chars.fillRange(lineStart + at, lineStart + cursor, element.box);
      }
      lineStart += line.text.length + 1;
    }
    return PageWords.fromChars(text, chars);
  }

  static final empty = PageWords.fromChars('', const []);

  final String text;
  final List<WordSpan> spans;
  final Float32List _boxes;

  /// Box of the words overlapping characters [start, end), or null.
  PageBox? boxOfRange(int start, int end) {
    var lo = 0;
    var hi = spans.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (spans[mid].end <= start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    PageBox? out;
    for (var i = lo; i < spans.length && spans[i].start < end; i++) {
      final b = PageBox(_boxes[i * 4], _boxes[i * 4 + 1], _boxes[i * 4 + 2], _boxes[i * 4 + 3]);
      if (!b.isEmpty) out = out == null ? b : out.union(b);
    }
    return out;
  }

  Uint8List encode() {
    final w = ByteWriter()..string(text);
    w.u32(_boxes.length);
    _boxes.forEach(w.f32);
    return w.finish();
  }

  static PageWords? decode(Uint8List bytes) {
    try {
      final r = ByteReader(bytes);
      final text = r.string();
      final spans = WordTokenizer.spans(text);
      if (r.u32() != spans.length * 4) return null;
      final boxes = Float32List(spans.length * 4);
      for (var i = 0; i < boxes.length; i++) {
        boxes[i] = r.f32();
      }
      return PageWords._(text, spans, boxes);
    } on FormatException {
      return null;
    }
  }
}
