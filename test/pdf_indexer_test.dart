import 'dart:io';

import 'package:aloud/data/pdf/pdf_indexer.dart';
import 'package:aloud/data/storage/pdf_index_store.dart';
import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// A page with one line of text per entry, 5 pt per character, top line first.
PageWords page(List<String> lines) {
  final boxes = <PageBox?>[];
  for (final (i, line) in lines.indexed) {
    if (i > 0) boxes.add(null);
    final y = 700.0 - i * 20;
    for (var c = 0; c < line.length; c++) {
      boxes.add(line[c] == ' ' ? null : PageBox(c * 5, y + 10, c * 5 + 5, y));
    }
  }
  return PageWords.fromChars(lines.join('\n'), boxes);
}

ReaderSection chapter(int pageNumber, String text) =>
    ReaderSection(title: '', blocks: [ReaderBlock.paragraph(text, page: pageNumber)]);

void main() {
  late Directory dir;
  final chapters = [chapter(0, 'Alpha begins here.'), chapter(1, 'Beta begins there.')];
  final pages = [page(['Alpha begins here.']), page(['Beta begins there.'])];
  final extracted = <int>[];
  var readable = true;

  PdfPreparer preparer([List<ReaderSection>? content]) => PdfPreparer(
        store: PdfIndexStore(dir),
        shape: () async => (sections: chapters.length, pages: pages.length),
        readSection: (s) async => (content ?? chapters)[s],
        extract: (p) async {
          extracted.add(p);
          return readable ? pages[p] : null;
        },
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('aloud_idx');
    extracted.clear();
    readable = true;
  });
  tearDown(() async => dir.delete(recursive: true));

  File indexFile(int s) => File('${dir.path}/pdfindex/s$s.idx');

  test('an imported book needs no extraction to be tapped', () async {
    await writePdfIndexes(PdfIndexStore(dir), chapters, pages);
    final p = preparer();
    final session = PageIndexSession(coverage: await p.coverage(), prepare: p.section);
    await session.ensurePage(1);
    expect(session.hit(1, 2, 705, within: 10), (section: 1, sentence: 0));
    expect(extracted, isEmpty);
  });

  test('an older book is indexed once; after a restart it is just loaded', () async {
    await preparer().section(0);
    expect(extracted, isNotEmpty);
    extracted.clear();
    final again = await preparer().section(0);
    expect(again.hasWordsOn(0), isTrue);
    expect(extracted, isEmpty);
  });

  test('a damaged index is rebuilt', () async {
    await preparer().section(0);
    final bytes = indexFile(0).readAsBytesSync();
    indexFile(0).writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2));
    extracted.clear();
    expect((await preparer().section(0)).hasWordsOn(0), isTrue);
    expect(extracted, isNotEmpty);
    expect(indexFile(0).readAsBytesSync(), bytes);
  });

  test('changed text makes the index stale', () async {
    await preparer().section(0);
    final before = indexFile(0).readAsBytesSync();
    await preparer([chapter(0, 'Alpha begins.'), chapters[1]]).section(0);
    expect(indexFile(0).readAsBytesSync(), isNot(before));
  });

  test('recognised words of a scan survive a rebuild', () async {
    await writePdfIndexes(PdfIndexStore(dir), chapters, pages, keepWords: true);
    indexFile(0).writeAsBytesSync([1, 2, 3]);
    readable = false; // a scan has no text layer to go back to
    expect((await preparer().section(0)).hasWordsOn(0), isTrue);
    expect(extracted, isEmpty);
  });

  test('a page that cannot be read is a failure, and nothing is stored', () async {
    readable = false;
    final p = preparer();
    final session = PageIndexSession(coverage: await p.coverage(), prepare: p.section);
    await expectLater(session.ensurePage(0), throwsA(isA<PdfTextException>()));
    expect(session.stateOfPage(0), PreparationState.failed);
    expect(indexFile(0).existsSync(), isFalse);
  });
}
