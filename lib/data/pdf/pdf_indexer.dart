import 'dart:isolate';

import 'package:aloud_core/aloud_core.dart';

import '../storage/pdf_index_store.dart';

/// A page whose text could not be read, as opposed to a page without text.
final class PdfTextException implements Exception {
  const PdfTextException(this.page);
  final int page;

  @override
  String toString() => 'The text of page ${page + 1} could not be read.';
}

// Top-level, so the isolate's closure captures only what it needs.
Future<SectionPageIndex> _build(ReaderSection content, Map<int, PageWords> pages, int pageCount) =>
    Isolate.run(() => SectionPageIndex.build(content, page: (p) => pages[p], pageCount: pageCount));

Future<List<SectionPageIndex>> _buildAll(List<ReaderSection> sections, List<PageWords> pages) => Isolate.run(() => [
      for (final s in sections)
        SectionPageIndex.build(s, page: (p) => p < pages.length ? pages[p] : null, pageCount: pages.length),
    ]);

/// Writes the indexes of a freshly imported or re-processed PDF from the text
/// already extracted, so its pages are ready the first time they are opened.
///
/// [keepWords] stores the words themselves too: for scanned pages they are the
/// only record of where the recognised text sits.
Future<void> writePdfIndexes(
  PdfIndexStore store,
  List<ReaderSection> sections,
  List<PageWords> pages, {
  bool keepWords = false,
}) async {
  await store.clear();
  if (keepWords) {
    for (var p = 0; p < pages.length; p++) {
      await store.saveWords(p, pages[p]);
    }
  }
  final built = await _buildAll(sections, pages);
  for (var i = 0; i < sections.length; i++) {
    await store.save(i, built[i], SectionPageIndex.fingerprintOf(sections[i]));
  }
  await store.saveCoverage(PageCoverage([for (final s in sections) PageCoverage.rangeOf(s)]));
}

/// Loads a section's page index, or builds it the first time.
final class PdfPreparer {
  PdfPreparer({
    required this.store,
    required this._shape,
    required this._readSection,
    required this._extract,
  });

  final PdfIndexStore store;
  final Future<({int sections, int pages})> Function() _shape;
  final Future<ReaderSection> Function(int section) _readSection;

  /// Reads a page's words from the PDF's own text layer; null if it cannot.
  final Future<PageWords?> Function(int page) _extract;

  /// Neighbouring sections share pages.
  static const _maxCachedPages = 60;
  final _words = <int, PageWords>{};

  Future<PageCoverage> coverage() async {
    final count = (await _shape()).sections;
    final stored = await store.loadCoverage(count);
    if (stored != null) return stored;
    final coverage = PageCoverage([for (var s = 0; s < count; s++) PageCoverage.rangeOf(await _readSection(s))]);
    await store.saveCoverage(coverage);
    return coverage;
  }

  Future<PageWords> _page(int page) async {
    final cached = _words.remove(page);
    if (cached != null) return _words[page] = cached;
    final found = await store.loadWords(page) ?? await _extract(page);
    if (found == null) throw PdfTextException(page);
    while (_words.length >= _maxCachedPages) {
      _words.remove(_words.keys.first);
    }
    return _words[page] = found;
  }

  Future<SectionPageIndex> section(int section) async {
    final content = await _readSection(section);
    final fingerprint = SectionPageIndex.fingerprintOf(content);
    final stored = await store.load(section, fingerprint);
    if (stored != null) return stored;

    final range = PageCoverage.rangeOf(content);
    final count = (await _shape()).pages;
    final pages = <int, PageWords>{};
    if (range != null) {
      for (var p = range.first; p <= range.last && p < count; p++) {
        pages[p] = await _page(p);
      }
    }
    final index = await _build(content, pages, count);
    await store.save(section, index, fingerprint);
    return index;
  }

  void releaseMemory() => _words.clear();
}
