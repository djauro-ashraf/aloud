import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:aloud_core/aloud_core.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../pdf/pdf_extract.dart';
import 'import_exception.dart';
import 'text_importer.dart';

/// Progress callback: fraction 0‥1 and a short status line.
typedef ImportProgress = void Function(double fraction, String status);

/// Recognises text on rendered PDF pages (for scanned documents).
final class OcrService {
  OcrService({this.script = TextRecognitionScript.latin});

  final TextRecognitionScript script;

  /// The page's lines of text, and where each word of them is on the page.
  Future<({List<String> lines, PageWords words})> recognizePage(PdfPage page, Directory tmp) async {
    // ~1800px on the long edge is the sweet spot for accuracy vs. speed.
    final scale = 1800 / (page.width > page.height ? page.width : page.height);
    final image = await page.render(
      fullWidth: page.width * scale,
      fullHeight: page.height * scale,
    );
    final nothing = (lines: const <String>[], words: PageWords.empty);
    if (image == null) return nothing;
    final size = ui.Size(image.width.toDouble(), image.height.toDouble());
    // Recognition reports pixels of the rendered page; highlights and taps
    // work in the page's own coordinates.
    PageBox onPage(ui.Rect r) {
      final b = r.toPdfRect(page: page, scaledPageSize: size);
      return PageBox(b.left, b.top, b.right, b.bottom);
    }

    final recognizer = TextRecognizer(script: script);
    final file = File(p.join(tmp.path, 'ocr_${page.pageNumber}.png'));
    try {
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(image.pixels, image.width, image.height, ui.PixelFormat.bgra8888, completer.complete);
      final decoded = await completer.future;
      final png = await decoded.toByteData(format: ui.ImageByteFormat.png);
      decoded.dispose();
      if (png == null) return nothing;
      await file.writeAsBytes(png.buffer.asUint8List());
      final result = await recognizer.processImage(InputImage.fromFilePath(file.path));
      final words = PageWords.fromOcr([
        for (final block in result.blocks)
          for (final line in block.lines)
            (text: line.text, elements: [for (final e in line.elements) (text: e.text, box: onPage(e.boundingBox))]),
      ]);
      return (lines: result.text.split(RegExp(r'\r?\n')), words: words);
    } finally {
      image.dispose();
      await recognizer.close();
      if (await file.exists()) await file.delete();
    }
  }
}

/// PDF → sections, with header/footer clean-up and optional OCR.
final class PdfImporter {
  PdfImporter({this._ocr});

  final OcrService? _ocr;

  /// Pages per section when the PDF has no chapter headings.
  static const pagesPerSection = 25;

  Future<ParsedBook> parse(
    String path, {
    required String fallbackTitle,
    required Directory tmp,
    ImportProgress? onProgress,
    bool Function()? isCancelled,
    PdfCleanupConfig cleanup = const PdfCleanupConfig(),
  }) async {
    final PdfDocument doc;
    try {
      doc = await PdfDocument.openFile(path);
    } catch (e) {
      throw ImportException('Could not open this PDF (${e.toString().split('\n').first}).');
    }
    try {
      final total = doc.pages.length;
      if (total == 0) throw const ImportException('This PDF has no pages.');

      final pages = <List<String>>[];
      final words = <PageWords>[];
      var empty = 0;
      for (var i = 0; i < total; i++) {
        if (isCancelled?.call() ?? false) throw const ImportException('Import cancelled.');
        final raw = await doc.pages[i].loadText();
        final text = raw?.fullText ?? '';
        if (text.trim().length < 10) empty++;
        pages.add(text.split(RegExp(r'\r?\n')));
        words.add(raw == null ? PageWords.empty : pageWordsOf(raw));
        onProgress?.call((i + 1) / total * 0.4, 'Reading page ${i + 1} of $total');
      }

      final scanned = empty / total > 0.6;
      if (scanned) {
        final ocr = _ocr;
        if (ocr == null) {
          throw const ImportException('This PDF is a scan without a text layer. Enable OCR to read it.');
        }
        pages.clear();
        words.clear();
        for (var i = 0; i < total; i++) {
          if (isCancelled?.call() ?? false) throw const ImportException('Import cancelled.');
          final page = await ocr.recognizePage(doc.pages[i], tmp);
          pages.add(page.lines);
          words.add(page.words);
          onProgress?.call(0.4 + (i + 1) / total * 0.5, 'Recognising text on page ${i + 1} of $total');
        }
      }

      onProgress?.call(0.92, 'Cleaning up');
      final cleaned = await Isolate.run(() => PdfCleanup.clean(pages, config: cleanup));
      if (cleaned.paragraphs.isEmpty) {
        throw const ImportException('No readable text was found in this PDF.');
      }

      final blocks = [
        for (final para in cleaned.paragraphs) BlockClassifier.classify(para.text).withPage(para.page),
      ];
      final sections = _sections(blocks, fallbackTitle, total);
      return ParsedBook(
        title: fallbackTitle,
        sections: sections,
        language: Languages.detect(cleaned.paragraphs.take(30).map((e) => e.text).join(' ')),
        pageCount: total,
        pageWords: words,
        recognised: scanned,
      );
    } finally {
      await doc.dispose();
    }
  }

  static List<ReaderSection> _sections(List<ReaderBlock> blocks, String title, int pageCount) {
    final headings = blocks.where((b) => b.kind == BlockKind.heading && BlockClassifier.isChapterHeading(b.text)).length;
    if (headings >= 3) return ChapterSplitter.split(blocks, fallbackTitle: title);

    final out = <ReaderSection>[];
    for (var start = 0; start < pageCount; start += pagesPerSection) {
      final end = (start + pagesPerSection).clamp(0, pageCount);
      final slice = [
        for (final b in blocks)
          if ((b.page ?? 0) >= start && (b.page ?? 0) < end) b,
      ];
      if (slice.isEmpty) continue;
      out.add(ReaderSection(
        title: pageCount <= pagesPerSection ? title : 'Pages ${start + 1}–$end',
        blocks: slice,
      ));
    }
    return out;
  }
}
