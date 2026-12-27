import 'dart:async';

import 'package:aloud_core/aloud_core.dart';
import 'package:test/test.dart';

/// Lays lines out on a page: each character 5 pt wide and 10 tall, starting at
/// (x, y) in PDF space (y grows upward).
PageWords layout(List<(double x, double y, String line)> lines) {
  final boxes = <PageBox?>[];
  for (final (i, (x, y, line)) in lines.indexed) {
    if (i > 0) boxes.add(null);
    for (var c = 0; c < line.length; c++) {
      boxes.add(line[c] == ' ' ? null : PageBox(x + c * 5, y + 10, x + c * 5 + 5, y));
    }
  }
  return PageWords.fromChars([for (final l in lines) l.$3].join('\n'), boxes);
}

ReaderSection section(List<(int page, String text)> blocks) =>
    ReaderSection(title: '', blocks: [for (final (page, text) in blocks) ReaderBlock.paragraph(text, page: page)]);

SectionPageIndex build(ReaderSection s, List<PageWords> pages) =>
    SectionPageIndex.build(s, page: (p) => p < pages.length ? pages[p] : null, pageCount: pages.length);

/// The centre of the [n]-th character of a line laid out at (x, y).
(double, double) at(double x, double y, int n) => (x + n * 5 + 2.5, y + 5);

int? tap(SectionPageIndex i, int page, (double, double) p) => i.nearest(page, p.$1, p.$2, within: 4)?.sentence;

void main() {
  group('SectionPageIndex', () {
    test('resolves a point to its sentence, and nothing far from text', () {
      final i = build(section([(0, 'First one here. Second one here.')]), [
        layout([(0, 100, 'First one here. Second one here.')]),
      ]);
      expect(tap(i, 0, at(0, 100, 1)), 0);
      expect(tap(i, 0, at(0, 100, 18)), 1);
      expect(tap(i, 0, (300, 300)), isNull);
      expect(tap(i, 1, at(0, 100, 1)), isNull, reason: 'no such page');
    });

    test('a repeated line lands on the occurrence that was tapped', () {
      final i = build(section([(0, 'What?'), (0, 'He left the room.'), (0, 'What?')]), [
        layout([(0, 300, 'What?'), (0, 200, 'He left the room.'), (0, 100, 'What?')]),
      ]);
      expect(tap(i, 0, at(0, 300, 1)), 0);
      expect(tap(i, 0, at(0, 100, 1)), 2);
    });

    test('two columns at the same height stay apart', () {
      final i = build(section([(0, 'Left column starts here and ends here.'), (0, 'Right side has other words entirely.')]), [
        layout([
          (0, 200, 'Left column starts here'),
          (0, 185, 'and ends here.'),
          (300, 200, 'Right side has other'),
          (300, 185, 'words entirely.'),
        ]),
      ]);
      expect(tap(i, 0, at(0, 185, 1)), 0);
      expect(tap(i, 0, at(300, 200, 1)), 1);
      expect(tap(i, 0, at(300, 185, 7)), 1);
    });

    test('a sentence running over a page break is on both pages', () {
      final i = build(section([(0, 'This sentence begins on one page and finishes on the next one. Then more.')]), [
        layout([(0, 20, 'This sentence begins on one page')]),
        layout([(0, 700, 'and finishes on the next one. Then more.')]),
      ]);
      expect(i.sentenceLines(0).keys, [0, 1]);
      expect(tap(i, 1, at(0, 700, 5)), 0);
      expect(i.firstSentenceOn(1), 0);
      expect(i.wordBoxes(0, 0)[0], [const PageBox(0, 30, 20, 20)]);
      expect(i.wordBoxes(0, 6).keys, [1], reason: '"and" is the seventh word, on page two');
    });

    final s = section([(0, 'Persist me please.')]);
    final index = build(s, [layout([(0, 10, 'Persist me please.')])]);
    final fingerprint = SectionPageIndex.fingerprintOf(s);

    test('survives a round trip', () {
      final back = SectionPageIndex.decode(index.encode(fingerprint), fingerprint)!;
      expect(back.sentenceLines(0), index.sentenceLines(0));
    });

    test('rejects damaged, truncated or outdated data', () {
      final bytes = index.encode(fingerprint);
      expect(SectionPageIndex.decode(bytes.sublist(0, bytes.length - 3), fingerprint), isNull);
      expect(SectionPageIndex.decode(bytes.sublist(0, 2), fingerprint), isNull);
      expect(SectionPageIndex.decode(bytes..[20] = bytes[20] ^ 1, fingerprint), isNull);
      final changed = SectionPageIndex.fingerprintOf(section([(0, 'Persist me, changed.')]));
      expect(SectionPageIndex.decode(index.encode(fingerprint), changed), isNull);
    });

    test('page words round-trip, and can come from text recognition', () {
      final words = PageWords.fromOcr([
        (text: 'Scanned words', elements: [
          (text: 'Scanned', box: const PageBox(0, 20, 70, 10)),
          (text: 'words', box: const PageBox(80, 20, 130, 10)),
        ]),
        (text: 'here.', elements: [(text: 'here.', box: const PageBox(0, 8, 50, 0))]),
      ]);
      final back = PageWords.decode(words.encode())!;
      final i = build(section([(0, 'Scanned words here.')]), [back]);
      expect(tap(i, 0, (100, 15)), 0);
      expect(i.sentenceLines(0)[0], [const PageBox(0, 20, 130, 10), const PageBox(0, 8, 50, 0)]);
    });
  });

  test('coverage lists every section on a page and round-trips', () {
    final coverage = PageCoverage([
      PageCoverage.rangeOf(section([(0, 'a'), (2, 'b')])),
      null,
      PageCoverage.rangeOf(section([(2, 'c'), (5, 'd')])),
    ]);
    expect(coverage.sectionsOn(2), [0, 2]);
    expect(coverage.sectionsOn(4), [2]);
    expect(coverage.sectionsOn(9), isEmpty);
    expect(PageCoverage.decode(coverage.encode(), sectionCount: 3)!.sectionsOn(2), [0, 2]);
    expect(PageCoverage.decode(coverage.encode(), sectionCount: 4), isNull);
    expect(PageCoverage.decode('[[1', sectionCount: 1), isNull);
  });

  group('PageIndexSession', () {
    // Two chapters share page 0; a third is on page 3.
    final chapters = [
      section([(0, 'Chapter one ends here.')]),
      section([(0, 'Chapter two begins below.')]),
      section([(3, 'Far away text.')]),
    ];
    final pages = [
      layout([(0, 200, 'Chapter one ends here.'), (0, 100, 'Chapter two begins below.')]),
      PageWords.empty,
      PageWords.empty,
      layout([(0, 100, 'Far away text.')]),
    ];
    final coverage = PageCoverage([for (final c in chapters) PageCoverage.rangeOf(c)]);

    late List<int> prepared;
    Completer<void>? gate;
    Object? failWith;

    PageIndexSession session({int capacity = 6, Duration timeout = const Duration(minutes: 1)}) => PageIndexSession(
          coverage: coverage,
          capacity: capacity,
          timeout: timeout,
          prepare: (s) async {
            prepared.add(s);
            await gate?.future;
            final f = failWith;
            if (f != null) throw f;
            return build(chapters[s], pages);
          },
        );

    setUp(() {
      prepared = [];
      gate = null;
      failWith = null;
    });

    test('a page is ready only when every chapter on it is', () async {
      final s = session();
      expect(s.stateOfPage(0), PreparationState.unprepared);
      await s.ensure(0);
      expect(s.stateOfPage(0), PreparationState.unprepared);
      expect(s.hit(0, 2, 205, within: 4), isNull, reason: 'half-prepared pages do not answer');
      await s.ensurePage(0);
      expect(s.stateOfPage(0), PreparationState.ready);
    });

    test('a tap is matched against all chapters on the page, not the open one first', () async {
      final s = session();
      await s.ensurePage(0);
      expect(s.hit(0, 2, 105, within: 200), (section: 1, sentence: 0));
      expect(s.hit(0, 2, 205, within: 200), (section: 0, sentence: 0));
      expect(s.firstOn(0), (section: 0, sentence: 0));
    });

    test('reading from a page never jumps to a later one', () async {
      final s = session();
      await s.ensurePage(1);
      await s.ensurePage(3);
      expect(s.stateOfPage(1), PreparationState.ready);
      expect(s.firstOn(1), isNull);
    });

    test('a failure is never ready, and can be retried', () async {
      failWith = StateError('no text');
      final s = session();
      await expectLater(s.ensurePage(3), throwsStateError);
      expect(s.stateOfPage(3), PreparationState.failed);
      expect(s.hit(3, 2, 105, within: 4), isNull);
      await expectLater(s.ensurePage(3), throwsStateError);
      expect(prepared, [2], reason: 'no silent retry loop');
      failWith = null;
      await s.retry(3);
      expect(s.stateOfPage(3), PreparationState.ready);
    });

    test('a timeout is a failure', () async {
      gate = Completer<void>();
      final s = session(timeout: const Duration(milliseconds: 20));
      await expectLater(s.ensurePage(3), throwsA(isA<TimeoutException>()));
      expect(s.stateOfPage(3), PreparationState.failed);
    });

    test('identical requests share one job, and urgent ones go first', () async {
      gate = Completer<void>();
      final s = session();
      final jobs = [s.ensure(0), s.ensure(0), s.ensure(1), s.ensure(2, urgent: true)];
      expect(s.stateOfPage(3), PreparationState.preparing);
      gate!.complete();
      await Future.wait(jobs);
      expect(prepared, [0, 2, 1]);
    });

    test('keeps a bounded number of indexes, least recently used out first', () async {
      final apart = PageCoverage([for (var i = 0; i < 3; i++) (first: i * 3, last: i * 3 + 1)]);
      final s = PageIndexSession(coverage: apart, capacity: 2, prepare: (_) async => SectionPageIndex({}));
      await s.ensure(0);
      await s.ensure(1);
      s.indexOf(0);
      await s.ensure(2);
      expect([for (var i = 0; i < 3; i++) s.indexOf(i) != null], [true, false, true]);
      s.release(keepPage: 6);
      expect([for (var i = 0; i < 3; i++) s.indexOf(i) != null], [false, false, true]);
    });

    test('a page with many short chapters still becomes ready', () async {
      final many = PageCoverage([for (var i = 0; i < 12; i++) (first: 0, last: 1)]);
      final s = PageIndexSession(coverage: many, capacity: 2, prepare: (_) async => SectionPageIndex({}));
      await s.ensurePage(0);
      expect(s.stateOfPage(0), PreparationState.ready);
    });

    test('disposing releases anyone still waiting', () async {
      gate = Completer<void>();
      final s = session();
      final job = s.ensure(0);
      s.dispose();
      await job;
      gate!.complete();
    });
  });

  test('PlayGate holds until opened', () async {
    final gate = PlayGate();
    await gate.wait();
    gate.pause();
    var passed = false;
    final waiting = gate.wait().then((_) => passed = true);
    await Future<void>.delayed(Duration.zero);
    expect(passed, isFalse);
    gate.open();
    await waiting;
    expect(gate.isPaused, isFalse);
  });
}
