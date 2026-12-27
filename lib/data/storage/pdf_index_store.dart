import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aloud_core/aloud_core.dart';
import 'package:path/path.dart' as p;

/// The page indexes of one PDF on disk, in `<document>/pdfindex/`: one file
/// per section, plus the recognised words of scanned pages (which cannot be
/// read from the PDF again).
final class PdfIndexStore {
  PdfIndexStore(Directory documentDir) : dir = Directory(p.join(documentDir.path, 'pdfindex'));

  final Directory dir;
  int _writes = 0;

  File _section(int section) => File(p.join(dir.path, 's$section.idx'));
  File _words(int page) => File(p.join(dir.path, 'ocr', '$page.words'));
  File get _coverage => File(p.join(dir.path, 'coverage.json'));

  Future<Uint8List?> _read(File f) async {
    try {
      return await f.exists() ? await f.readAsBytes() : null;
    } on IOException {
      return null;
    }
  }

  /// Atomic. A failed write only means the work is redone next time.
  Future<void> _write(File f, List<int> bytes) async {
    final tmp = File('${f.path}.${_writes++}.tmp');
    try {
      await f.parent.create(recursive: true);
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(f.path);
    } on IOException {
      try {
        await tmp.delete();
      } on IOException {
        // Never created.
      }
    }
  }

  /// Null when missing, damaged or built for other content.
  Future<SectionPageIndex?> load(int section, String fingerprint) async {
    final bytes = await _read(_section(section));
    return bytes == null ? null : SectionPageIndex.decode(bytes, fingerprint);
  }

  Future<void> save(int section, SectionPageIndex index, String fingerprint) =>
      _write(_section(section), index.encode(fingerprint));

  Future<PageWords?> loadWords(int page) async {
    final bytes = await _read(_words(page));
    return bytes == null ? null : PageWords.decode(bytes);
  }

  Future<void> saveWords(int page, PageWords words) => _write(_words(page), words.encode());

  Future<PageCoverage?> loadCoverage(int sectionCount) async {
    final bytes = await _read(_coverage);
    if (bytes == null) return null;
    return PageCoverage.decode(utf8.decode(bytes, allowMalformed: true), sectionCount: sectionCount);
  }

  Future<void> saveCoverage(PageCoverage coverage) => _write(_coverage, utf8.encode(coverage.encode()));

  Future<void> clear() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
