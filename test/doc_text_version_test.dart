import 'package:aloud/data/models/models.dart';
import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const base = Doc(id: 'a', title: 'Report', kind: DocKind.pdf, addedAt: 1);

  group('Doc.textVersion', () {
    test('a book saved before versioning reads as version 0', () {
      final stored = Map<String, Object?>.of(base.toMap())..remove('textVersion');
      expect(Doc.fromMap(stored).textVersion, 0);
    });

    test('survives a save and load', () {
      final doc = base.copyWith(textVersion: PdfCleanup.version);
      expect(Doc.fromMap(doc.toMap()).textVersion, PdfCleanup.version);
    });

    test('an old book is stale, a re-processed one is not', () {
      expect(base.textVersion < PdfCleanup.version, isTrue);
      expect(base.copyWith(textVersion: PdfCleanup.version).textVersion < PdfCleanup.version, isFalse);
    });

    test('is not written when unused, keeping stored data small', () {
      expect(base.toMap().containsKey('textVersion'), isFalse);
    });

    test('copying a book keeps its version', () {
      final doc = base.copyWith(textVersion: 2);
      expect(doc.copyWith(title: 'Renamed').textVersion, 2);
    });
  });
}
