import 'package:aloud_core/aloud_core.dart';
import 'package:pdfrx/pdfrx.dart';

/// The words of a page and where they are. Without positions when the engine's
/// character boxes cannot be lined up with its text.
PageWords pageWordsOf(PdfPageRawText raw) {
  final rects = perCodeUnit(raw.fullText, raw.charRects);
  if (rects == null) return PageWords.empty;
  return PageWords.fromChars(raw.fullText, [for (final r in rects) PageBox(r.left, r.top, r.right, r.bottom)]);
}
