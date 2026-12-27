import 'dart:typed_data';

import '../reading/reading_model.dart';
import '../text/hashing.dart';
import '../util/binary.dart';
import 'page_box.dart';
import 'page_words.dart';
import 'pdf_placement.dart';
import 'section_placer.dart';

/// One word of one sentence, where it sits on a page.
final class IndexedWord {
  const IndexedWord(this.sentence, this.ordinal, this.box);

  /// Flat sentence index within the section (as [SectionIndex] numbers them).
  final int sentence;

  /// Which word of that sentence this is.
  final int ordinal;
  final PageBox box;
}

/// For one section of a PDF: which words of which sentences are on which page.
///
/// Built once (at import or on first view) so that tapping and highlighting
/// are plain lookups: no text extraction, no alignment.
final class SectionPageIndex {
  SectionPageIndex(this._pages);

  /// Bump when the way an index is built or stored changes.
  static const version = 1;
  static const _magic = 0x58495041; // "APIX"

  final Map<int, List<IndexedWord>> _pages;

  late final Map<int, List<(int page, IndexedWord word)>> _bySentence = () {
    final out = <int, List<(int, IndexedWord)>>{};
    for (final page in _pages.keys.toList()..sort()) {
      for (final w in _pages[page]!) {
        (out[w.sentence] ??= []).add((page, w));
      }
    }
    return out;
  }();

  /// Changes whenever the section's text or paging does.
  static String fingerprintOf(ReaderSection section) => Hashing.hex64(
        '$version\u0001${section.blocks.map((b) => '${b.page}:${b.kind.index}:${b.text}').join('\u0001')}',
      );

  /// Aligns every sentence of [section] with the words on its pages. Pure, so
  /// it can run on another isolate.
  static SectionPageIndex build(
    ReaderSection section, {
    required PageWords? Function(int page) page,
    required int pageCount,
  }) {
    final sentences = SectionIndex.build(section);
    final placer = SectionPlacer(
      blocks: [for (final b in section.blocks) (text: b.text, page: b.page)],
      pageCount: pageCount,
      pageText: (p) => page(p)?.text,
    );
    final pages = <int, List<IndexedWord>>{};
    for (var b = 0; b < section.blocks.length; b++) {
      final placement = placer.placementOf(b);
      if (placement == null) continue;
      for (final sentence in sentences.inBlock(b)) {
        final first = placement.wordAtOrAfter(sentence.start);
        if (first == null) continue;
        for (var w = first; w < placement.words.length && placement.words[w].start < sentence.end; w++) {
          for (final piece in placement.piecesOf(w) ?? const <PagePiece>[]) {
            final box = page(piece.page)?.boxOfRange(piece.start, piece.end);
            if (box != null) (pages[piece.page] ??= []).add(IndexedWord(sentence.index, w - first, box));
          }
        }
      }
    }
    return SectionPageIndex(pages);
  }

  bool hasWordsOn(int page) => _pages[page]?.isNotEmpty ?? false;

  /// The first sentence, in reading order, with a word on exactly [page].
  int? firstSentenceOn(int page) {
    int? first;
    for (final w in _pages[page] ?? const <IndexedWord>[]) {
      if (first == null || w.sentence < first) first = w.sentence;
    }
    return first;
  }

  /// The sentence whose word is nearest to ([x], [y]) on [page], no further
  /// than [within] points.
  ({int sentence, double distance})? nearest(int page, double x, double y, {required double within}) {
    IndexedWord? best;
    var bestDistance = within;
    for (final w in _pages[page] ?? const <IndexedWord>[]) {
      final d = w.box.distanceTo(x, y);
      if (d < bestDistance || (best == null && d == bestDistance)) {
        best = w;
        bestDistance = d;
      }
    }
    return best == null ? null : (sentence: best.sentence, distance: bestDistance);
  }

  /// One box per text line of [sentence], by page.
  Map<int, List<PageBox>> sentenceLines(int sentence) {
    final byPage = <int, List<PageBox>>{};
    for (final (page, w) in _bySentence[sentence] ?? const <(int, IndexedWord)>[]) {
      (byPage[page] ??= []).add(w.box);
    }
    return {for (final e in byPage.entries) e.key: TextLines.group(e.value)};
  }

  /// Boxes of the [ordinal]-th word of [sentence] (two if hyphenated).
  Map<int, List<PageBox>> wordBoxes(int sentence, int ordinal) {
    final out = <int, List<PageBox>>{};
    for (final (page, w) in _bySentence[sentence] ?? const <(int, IndexedWord)>[]) {
      if (w.ordinal == ordinal) (out[page] ??= []).add(w.box);
    }
    return out;
  }

  Uint8List encode(String fingerprint) {
    final w = ByteWriter()
      ..u32(_magic)
      ..u8(version)
      ..string(fingerprint)
      ..u32(_pages.length);
    for (final MapEntry(key: page, value: words) in _pages.entries) {
      w
        ..u32(page)
        ..u32(words.length);
      for (final word in words) {
        w
          ..u32(word.sentence)
          ..u16(word.ordinal.clamp(0, 0xffff))
          ..f32(word.box.left)
          ..f32(word.box.top)
          ..f32(word.box.right)
          ..f32(word.box.bottom);
      }
    }
    return w.finish();
  }

  /// Null if [bytes] are damaged, of another version or for other content.
  static SectionPageIndex? decode(Uint8List bytes, String fingerprint) {
    try {
      final r = ByteReader(bytes);
      if (r.u32() != _magic || r.u8() != version || r.string() != fingerprint) return null;
      final pages = <int, List<IndexedWord>>{};
      for (var p = r.u32(); p > 0; p--) {
        final page = r.u32();
        pages[page] = [
          for (var n = r.u32(); n > 0; n--)
            IndexedWord(r.u32(), r.u16(), PageBox(r.f32(), r.f32(), r.f32(), r.f32())),
        ];
      }
      return SectionPageIndex(pages);
    } on FormatException {
      return null;
    }
  }
}
