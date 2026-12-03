import 'package:aloud_core/aloud_core.dart';
import 'package:test/test.dart';

ReaderBlock p(String t) => ReaderBlock.paragraph(t);
ReaderSection sec(String title, List<ReaderBlock> b) => ReaderSection(title: title, blocks: b);
List<String> texts(ReaderSection s) => [for (final b in s.blocks) b.kind == BlockKind.sceneBreak ? '<break:${b.text}>' : b.text];

void main() {
  group('resolveSpacers', () {
    List<ReaderSection> book(int paragraphs, List<int> spacerAfter) => [
          sec('One', [
            for (var i = 0; i < paragraphs; i++) ...[p('Paragraph $i.'), if (spacerAfter.contains(i)) SectionCleanup.spacer],
          ]),
        ];

    test('a blank paragraph between two paragraphs becomes a scene break', () {
      final r = SectionCleanup.resolveSpacers(book(40, [5, 20]));
      expect(texts(r.single).where((t) => t == '<break:* * *>').length, 2);
      final i = texts(r.single).indexOf('<break:* * *>');
      expect(texts(r.single).sublist(i - 1, i + 2), ['Paragraph 5.', '<break:* * *>', 'Paragraph 6.']);
    });

    test('blank paragraphs used as spacing everywhere are dropped', () {
      final r = SectionCleanup.resolveSpacers(book(40, [for (var i = 0; i < 40; i++) i]));
      expect(texts(r.single).any((t) => t.startsWith('<break')), isFalse);
      expect(r.single.blocks.length, 40);
    });

    test('a blank paragraph at the start or end of a chapter is dropped', () {
      final r = SectionCleanup.resolveSpacers([
        sec('One', [SectionCleanup.spacer, p('First.'), p('Second.'), SectionCleanup.spacer]),
      ]);
      expect(texts(r.single), ['First.', 'Second.']);
    });

    test('several blanks in a row make one break', () {
      final r = SectionCleanup.resolveSpacers([
        sec('One', [p('A.'), SectionCleanup.spacer, SectionCleanup.spacer, p('B.')]),
      ]);
      expect(texts(r.single), ['A.', '<break:* * *>', 'B.']);
    });

    test('a blank next to a heading is spacing, not a scene break', () {
      final r = SectionCleanup.resolveSpacers([
        sec('One', [const ReaderBlock.heading('One'), SectionCleanup.spacer, p('Text.')]),
      ]);
      expect(r.single.blocks.length, 2);
    });

    test('a real scene break from the source is left alone', () {
      const hr = ReaderBlock(kind: BlockKind.sceneBreak, text: '* * *');
      final r = SectionCleanup.resolveSpacers([
        sec('One', [p('A.'), hr, p('B.')]),
      ]);
      expect(texts(r.single), ['A.', '<break:* * *>', 'B.']);
    });

    test('a book without blanks is returned untouched', () {
      final input = book(5, const []);
      expect(identical(SectionCleanup.resolveSpacers(input), input), isTrue);
    });
  });

  group('dropRepeatedBoilerplate', () {
    List<ReaderSection> chapters({int count = 6, bool watermark = true}) => [
          for (var i = 0; i < count; i++)
            sec('Chapter $i', [
              if (watermark) p('OceanofPDF.com'),
              ReaderBlock.heading('Chapter $i'),
              p('Story paragraph one of chapter $i.'),
              p('Story paragraph two of chapter $i.'),
              if (watermark) p('OceanofPDF.com'),
            ]),
        ];

    test('a watermark opening and closing every chapter is removed', () {
      final r = SectionCleanup.dropRepeatedBoilerplate(chapters());
      for (final s in r) {
        expect(texts(s).any((t) => t.contains('OceanofPDF')), isFalse);
        expect(s.blocks.length, 3);
      }
    });

    test('the story text is untouched', () {
      final r = SectionCleanup.dropRepeatedBoilerplate(chapters());
      expect(texts(r[2]), ['Chapter 2', 'Story paragraph one of chapter 2.', 'Story paragraph two of chapter 2.']);
    });

    test('matching ignores case and spacing', () {
      final input = chapters();
      final r = SectionCleanup.dropRepeatedBoilerplate([
        sec('x', [p('  oceanofpdf.COM '), ...input[0].blocks.sublist(1)]),
        ...input.sublist(1),
      ]);
      expect(texts(r[0]).any((t) => t.toLowerCase().contains('oceanofpdf')), isFalse);
    });

    test('a short line that recurs only mid-chapter is kept', () {
      final r = SectionCleanup.dropRepeatedBoilerplate([
        for (var i = 0; i < 6; i++)
          sec('c$i', [
            p('Opening line number $i of the chapter.'),
            p('Middle $i.'),
            p('Yes.'),
            p('More middle $i.'),
            p('Closing line number $i of the chapter.'),
          ]),
      ]);
      expect(r.every((s) => texts(s).contains('Yes.')), isTrue);
    });

    test('a line at the edge of only one or two chapters is kept', () {
      final input = chapters(watermark: false);
      final r = SectionCleanup.dropRepeatedBoilerplate([
        sec('a', [p('Courtesy of the publisher'), ...input[0].blocks]),
        sec('b', [p('Courtesy of the publisher'), ...input[1].blocks]),
        ...input.sublist(2),
      ]);
      expect(texts(r[0]).first, 'Courtesy of the publisher');
    });

    test('long paragraphs are never treated as boilerplate', () {
      const long = 'This sentence is deliberately longer than any watermark could ever be, by far, indeed.';
      final r = SectionCleanup.dropRepeatedBoilerplate([
        for (var i = 0; i < 6; i++) sec('c$i', [p(long), p('Body $i.'), p('More body $i.')]),
      ]);
      expect(r.every((s) => texts(s).contains(long)), isTrue);
    });

    test('a book with very few chapters is left alone', () {
      final input = chapters(count: 3);
      expect(identical(SectionCleanup.dropRepeatedBoilerplate(input), input), isTrue);
    });
  });
}
