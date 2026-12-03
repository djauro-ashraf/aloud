import 'pdf_placement.dart';

/// Where blocks of one section sit on the PDF, found in reading order.
///
/// Each block is looked for after the end of the nearest block before it, so a
/// repeated line lands on the right occurrence. Placements are remembered.
///
/// Page text must already be available through [pageText] for the pages a
/// block can touch; a block whose first page has no text yet is left
/// unplaced *and not remembered*, so it can be tried again once the text loads.
final class SectionPlacer {
  SectionPlacer({
    required this.blocks,
    required this.pageCount,
    required this.pageText,
    this.maxPages = 4,
  });

  /// The text and starting page (zero-based, null if unknown) of every block.
  final List<({String text, int? page})> blocks;
  final int pageCount;
  final String? Function(int page) pageText;
  final int maxPages;

  /// How many blocks back to look for one that is already placed. A page of
  /// short dialogue lines can hold well over a hundred blocks.
  static const _lookBack = 150;

  final _cache = <int, BlockPlacement?>{};
  final _tokens = <int, PageTokens>{};

  /// The first block of those before [index] that must be placed first: the
  /// blocks that can share a page with it, back to one already placed.
  int firstNeededFor(int index) {
    final page = blocks[index].page;
    if (page == null) return index;
    var first = index;
    while (first > 0 && !_cache.containsKey(first - 1) && index - first < _lookBack) {
      final before = blocks[first - 1].page;
      if (before == null || before < page - 1) break;
      first--;
    }
    return first;
  }

  /// Placement of block [index], or null when it cannot be found.
  BlockPlacement? placementOf(int index) {
    if (_cache.containsKey(index)) return _cache[index];
    for (var i = firstNeededFor(index); i <= index; i++) {
      if (!_cache.containsKey(i)) _place(i);
    }
    return _cache[index];
  }

  void _place(int index) {
    final block = blocks[index];
    final page = block.page;
    if (page == null || block.text.isEmpty) {
      _cache[index] = null;
      return;
    }
    // Nothing to match against yet: try again later rather than remember "none".
    if (pageText(page) == null) return;

    final placement = PdfBlockAligner.align(
      blockText: block.text,
      startPage: page,
      pageCount: pageCount,
      pageText: pageText,
      maxPages: maxPages,
      after: _endBefore(index, page),
      tokenCache: _tokens,
    );
    _cache[index] = placement.isPlaced ? placement : null;
  }

  /// Where the nearest placed block before [index] ended, if that is on [page].
  ({int page, int token})? _endBefore(int index, int page) {
    for (var j = index - 1; j >= 0 && index - j <= _lookBack; j--) {
      final placed = _cache[j];
      if (placed == null) continue;
      final end = placed.end;
      return end != null && end.page == page ? end : null;
    }
    return null;
  }
}
