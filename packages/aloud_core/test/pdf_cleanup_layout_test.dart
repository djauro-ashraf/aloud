import 'package:aloud_core/aloud_core.dart';
import 'package:test/test.dart';

/// Layouts taken from a real report PDF: a running header whose tail names the
/// section, roman-numbered front matter, a dot-leader table of contents, bullet
/// lists and numbered headings.
const _tags = ['alpha', 'bravo', 'charlie', 'delta', 'echo', 'foxtrot', 'golf', 'hotel'];

/// Body text must differ from page to page, as real prose does.
List<String> body(String tag) => [
      'The $tag section explains the work that was carried out during the training and the',
      'results that were reached with $tag, in enough words to fill each printed line of the page.',
    ];

List<List<String>> report() => [
      // Front matter: roman page numbers.
      for (var i = 0; i < 4; i++)
        [
          'Industrial Training Report • Flutter Application Development Front',
          'Front matter text number $i, long enough to look like a full printed line of text.',
          'Islamic University of Technology • Dept. of CSE ${['i', 'ii', 'iii', 'iv'][i]}',
        ],
      // Body: arabic numbers, the header carries the section name.
      for (var i = 1; i <= 8; i++)
        [
          'Industrial Training Report • Flutter Application Development ${['Alpha', 'Beta', 'Gamma', 'Delta', 'Eps', 'Zeta', 'Eta', 'Theta'][i - 1]}',
          ...body(_tags[i - 1]),
          'Islamic University of Technology • Dept. of CSE $i',
        ],
    ];

String all(PdfCleanupResult r) => r.paragraphs.map((p) => p.text).join('\n');

void main() {
  group('running headers and footers', () {
    test('a header whose tail changes from section to section is removed', () {
      final r = PdfCleanup.clean(report());
      expect(all(r).contains('Industrial Training Report'), isFalse);
    });

    test('footers numbered with roman numerals are removed', () {
      final r = PdfCleanup.clean(report());
      expect(all(r).contains('Dept. of CSE'), isFalse);
    });

    test('a body line that merely starts like a footer is kept', () {
      final pages = report();
      pages[5][pages[5].length - 1] =
          'Islamic University of Technology is where the author studies computer science and more.';
      final r = PdfCleanup.clean(pages);
      expect(all(r).contains('is where the author studies'), isTrue);
    });

    test('a footer glued to a line after a removed-hyphen mark is split off', () {
      final pages = report();
      pages[6][pages[6].length - 1] =
          'branches such as feat/plant-care-schedule\u0002Islamic University of Technology • Dept. of CSE 3';
      final r = PdfCleanup.clean(pages);
      expect(all(r).contains('Dept. of CSE'), isFalse);
      expect(all(r).contains('plant-care-schedule'), isTrue);
    });

    test('a glued phrase that is not a known footer is never cut', () {
      final pages = report();
      pages[6][pages[6].length - 1] = 'the word develop\u0002ment stays whole in the middle of a line of text here';
      final r = PdfCleanup.clean(pages);
      expect(all(r).contains('development stays whole'), isTrue);
    });
  });

  group('alternating running heads', () {
    /// Left pages carry the book title, right pages the chapter title, and the
    /// chapter title changes with the chapter, so each shows on few pages.
    List<List<String>> book() {
      final pages = <List<String>>[];
      const chapters = ['Chapter 1', 'Chapter 2', 'Chapter 3'];
      for (var i = 0; i < 18; i++) {
        final chapter = i ~/ 6;
        pages.add([
          if (i % 6 == 0) chapters[chapter] else if (i.isEven) 'THE LONG VOYAGE' else 'The Journey Part $chapter',
          'Body of page $i, written as ordinary flowing prose that fills the line, number ${_tags[i % 8]}.',
          'More prose on page $i continues here with different words each time, ${_tags[(i + 3) % 8]} indeed.',
          '${i + 1}',
        ]);
      }
      return pages;
    }

    test('a chapter title repeated on a few pages is removed', () {
      final r = PdfCleanup.clean(book());
      expect(all(r).contains('The Journey Part'), isFalse);
      expect(all(r).contains('THE LONG VOYAGE'), isFalse);
    });

    test('numbered chapter openings are kept', () {
      final r = PdfCleanup.clean(book());
      for (final c in ['Chapter 1', 'Chapter 2', 'Chapter 3']) {
        expect(all(r).contains(c), isTrue, reason: '$c was lost');
      }
    });
  });

  group('table of contents', () {
    List<List<String>> withToc() => [
          for (var i = 0; i < 5; i++) ['Plain page ${_tags[i]} has a sentence that reaches roughly the full width of the line.'],
          [
            'Table of Contents',
            'Acknowledgement . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . i',
            '1 Executive Summary . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . 1',
            '4.2 Project 1 Student ID Card Interface . . . . . . . . . . . . . . . . . . . . . 5',
            '4.3 A long title that wraps onto a second printed line of the contents page and',
            'ends here . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . . 7',
          ],
        ];

    test('each entry is its own paragraph, without leaders or page numbers', () {
      final r = PdfCleanup.clean(withToc());
      final toc = [for (final p in r.paragraphs) if (p.page == 5) p.text];
      expect(toc, [
        'Table of Contents',
        'Acknowledgement',
        '1 Executive Summary',
        '4.2 Project 1 Student ID Card Interface',
        '4.3 A long title that wraps onto a second printed line of the contents page and ends here',
      ]);
    });

    test('an ellipsis in prose is not mistaken for a leader', () {
      final r = PdfCleanup.clean([
        ['He paused... and then went on speaking for a while about the plan.'],
      ]);
      expect(all(r), 'He paused... and then went on speaking for a while about the plan.');
    });
  });

  group('paragraph structure', () {
    test('bullets and numbered headings stand alone', () {
      final r = PdfCleanup.clean([
        [
          'The introduction runs across the full width of the printed page and then ends.',
          '4.8.2 Technology used and changes from the plan',
          'The final application follows the planning document closely, with some small',
          'differences that are listed below in the table.',
          '• Setting up Flutter in Visual Studio Code and running projects in a browser.',
          '• Building a user interface from small, reusable custom widgets.',
        ],
      ]);
      expect([for (final p in r.paragraphs) p.text], [
        'The introduction runs across the full width of the printed page and then ends.',
        '4.8.2 Technology used and changes from the plan',
        'The final application follows the planning document closely, with some small differences that are listed below in the table.',
        '• Setting up Flutter in Visual Studio Code and running projects in a browser.',
        '• Building a user interface from small, reusable custom widgets.',
      ]);
    });

    test('a short title wrapped over two lines stays together', () {
      final r = PdfCleanup.clean([
        [
          'The previous paragraph ends here with enough words to be a full line of printed text.',
          'Software',
          'development',
          'Built a small project with an animation and a flip card that turns around.',
        ],
      ]);
      expect(r.paragraphs[1].text, 'Software development');
    });

    test('figure and table captions start a paragraph', () {
      final r = PdfCleanup.clean([
        [
          'The previous paragraph ends here with enough words to be a full line of printed text.',
          'Figure 4.1: Front face of the ID card, running in a web browser.',
        ],
      ]);
      expect(r.paragraphs.length, 2);
    });

    test('ordinary wrapped prose stays one paragraph', () {
      final r = PdfCleanup.clean([
        [
          'This is an ordinary paragraph that wraps over several printed lines of the same',
          'width, as most books do, and it keeps going without any special structure at all',
          'until the sentence finally reaches its natural end after a few more words here.',
        ],
      ]);
      expect(r.paragraphs.length, 1);
    });

    test('a paragraph never spans more than two pages', () {
      // Lines without punctuation, as in a list of titles: nothing else would stop the join.
      final pages = [
        for (var p = 0; p < 6; p++)
          [for (var l = 0; l < 4; l++) 'Line $l of page $p keeps going without any stop at all and so on and on']
      ];
      final r = PdfCleanup.clean(pages);
      for (var i = 0; i < r.paragraphs.length; i++) {
        final start = r.paragraphs[i].page;
        final end = i + 1 < r.paragraphs.length ? r.paragraphs[i + 1].page : 5;
        expect(end - start <= 2, isTrue, reason: 'paragraph $i starts on $start, next starts on $end');
      }
    });

    test('a very long run of sentences is cut at a sentence end', () {
      const sentence = 'This sentence is exactly as long as a normal printed line is.';
      final r = PdfCleanup.clean([
        [for (var i = 0; i < 60; i++) sentence],
      ]);
      expect(r.paragraphs.length > 1, isTrue);
      expect(r.paragraphs.every((p) => p.text.length < 2700), isTrue);
    });
  });

  group('ordinal headings', () {
    // Typeset as "1<sup>st</sup> Time": the engine returns a number line and a suffix line.
    List<List<String>> chapters() => [
          ['The previous scene ends here, with enough words to look like a full printed line.'],
          [
            '1',
            'st Time',
            '“Hello,” she said, and then went on speaking for long enough to fill a whole line.',
            'He answered quietly and the conversation continued for a while after that moment.',
          ],
          [
            'More story follows on this page, written as flowing prose across the full line.',
            '27, 753',
            'rd Time',
            'The next scene begins here and carries on with enough words to fill the line.',
          ],
        ];

    test('a number and its ordinal suffix are joined into one heading', () {
      final r = PdfCleanup.clean(chapters());
      final texts = r.paragraphs.map((p) => p.text).toList();
      expect(texts, contains('1st Time'));
      expect(texts, contains('27,753rd Time'));
    });

    test('the number is not thrown away as a page number', () {
      final r = PdfCleanup.clean(chapters());
      expect(all(r).contains('st Time'), isTrue);
      expect(r.removed.any((l) => l.text.trim() == '1'), isFalse);
    });

    test('the heading stands alone, not glued to the story around it', () {
      final r = PdfCleanup.clean(chapters());
      final i = r.paragraphs.indexWhere((p) => p.text == '1st Time');
      expect(r.paragraphs[i - 1].text.startsWith('The previous scene'), isTrue);
      expect(r.paragraphs[i + 1].text.startsWith('“Hello,”'), isTrue);
    });

    test('a real page number followed by ordinary text is still removed', () {
      final r = PdfCleanup.clean([
        for (var i = 0; i < 5; i++) ['Page ${_tags[i]} text that fills the line well enough for a body.', '${i + 12}'],
      ]);
      expect(r.removed.where((l) => l.reason == 'page number').length, 5);
    });
  });

  group('characters', () {
    test('a removed-hyphen mark joins the two halves of the word', () {
      final r = PdfCleanup.clean([
        ['We set up our develop\u0002ment environment in Visual Studio Code today.'],
      ]);
      expect(all(r), 'We set up our development environment in Visual Studio Code today.');
    });

    test('other control characters and private-use glyphs become spaces', () {
      final r = PdfCleanup.clean([
        ['Group CSE\uee553\uee47 Flutter and a stray\u0001mark are tidied up here.'],
      ]);
      expect(all(r), 'Group CSE 3 Flutter and a stray mark are tidied up here.');
    });

    test('the version is exposed for stale-book detection', () {
      expect(PdfCleanup.version >= 2, isTrue);
    });
  });
}
