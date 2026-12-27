// Runs the real PDF engine on a device: the page index assumes its character
// boxes are in PDF page space (origin bottom-left), which no desktop test can
// confirm.
//
//   flutter test integration_test
import 'dart:convert';
import 'dart:typed_data';

import 'package:aloud/data/pdf/pdf_extract.dart';
import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdfrx/pdfrx.dart';

/// A one-page, 612 × 792 PDF with a line near the top and one lower down.
Uint8List samplePdf() {
  const content = 'BT /F1 24 Tf 72 700 Td (Alpha begins here.) Tj ET '
      'BT /F1 24 Tf 72 300 Td (Beta ends there.) Tj ET';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R '
        '/Resources << /Font << /F1 5 0 R >> >> >>',
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (i, body) in objects.indexed) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n$body\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    out.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return ascii.encode(out.toString());
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the index places sentences where the PDF draws them', (tester) async {
    await pdfrxFlutterInitialize();
    final doc = await PdfDocument.openData(samplePdf());
    addTearDown(doc.dispose);
    final words = pageWordsOf((await doc.pages[0].loadText())!);
    final index = SectionPageIndex.build(
      const ReaderSection(title: '', blocks: [
        ReaderBlock.paragraph('Alpha begins here.', page: 0),
        ReaderBlock.paragraph('Beta ends there.', page: 0),
      ]),
      page: (_) => words,
      pageCount: 1,
    );
    expect(index.nearest(0, 90, 708, within: 20)?.sentence, 0);
    expect(index.nearest(0, 90, 308, within: 20)?.sentence, 1);
    expect(index.nearest(0, 90, 500, within: 20), isNull);
  });
}
