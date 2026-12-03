/// A line removed by clean-up, kept so the user can review/undo.
final class RemovedLine {
  const RemovedLine({required this.page, required this.text, required this.reason});

  final int page;
  final String text;
  final String reason;
}

/// A reflowed paragraph with the page it starts on.
final class PdfParagraph {
  const PdfParagraph(this.text, this.page);

  final String text;

  /// 0-based page index where the paragraph begins.
  final int page;
}

final class PdfCleanupConfig {
  const PdfCleanupConfig({
    this.removeRepeatedEdges = true,
    this.removePageNumbers = true,
    this.joinHyphenation = true,
    this.edgeLines = 3,
    this.minRepeatRatio = 0.3,
    this.minPagesForRepeats = 4,
    this.extraRemove = const [],
  });

  final bool removeRepeatedEdges;
  final bool removePageNumbers;
  final bool joinHyphenation;

  /// How many lines at the top and bottom of each page are inspected.
  final int edgeLines;

  /// A line is a header/footer if it repeats on at least this share of pages.
  final double minRepeatRatio;
  final int minPagesForRepeats;

  /// User-defined extra patterns that are always removed.
  final List<RegExp> extraRemove;
}

final class PdfCleanupResult {
  const PdfCleanupResult({required this.paragraphs, required this.removed});

  final List<PdfParagraph> paragraphs;
  final List<RemovedLine> removed;
}

/// Cleans text extracted from PDFs for listening: removes running headers,
/// footers and page numbers, re-joins hyphenated words and rebuilds
/// paragraphs from hard-wrapped lines (including across page breaks).
///
/// A paragraph never spans more than two pages, so every paragraph can be
/// located on the page it came from.
abstract final class PdfCleanup {
  /// Bumped whenever the clean-up changes what it produces, so books prepared
  /// by an older version can be offered a re-process.
  static const version = 3;

  static final _pageNumber = RegExp(
    r'^\s*(?:page\s*)?\d{1,4}(?:\s*(?:/|of)\s*\d{1,4})?\s*$|^\s*[-–—]\s*\d{1,4}\s*[-–—]\s*$|^\s*[ivxlc]{1,6}\s*$',
    caseSensitive: false,
  );
  static final _terminal = RegExp(r'[.!?…:"”’)\]]\s*$');
  static final _startsNew = RegExp(r'^(?:[A-Z"“‘(\[]|\d+[.)]\s|[•\-–—*]\s)');

  /// A list item always stands on its own.
  static final _bullet = RegExp(r'^[•▪◦‣∙●○■□]\s*\S');

  /// A line that clearly goes on: it ends with a comma, a dash or a connector.
  static final _continues = RegExp(r'(?:[,;:\-–—(/&]|\b(?:and|or|of|the|a|an|to|in|for|with|by|on|at))\s*$', caseSensitive: false);

  /// A numbered or named section heading: "4.8.2 Backend design", "1st Time",
  /// "Chapter 3 …".
  static final _heading = RegExp(
    r'^(?:\d+(?:\.\d+)*\.?|\d[\d,]*(?:st|nd|rd|th)|[A-Z]|(?:Chapter|Section|Appendix|Part)\s+\w+)\s+\p{Lu}',
    unicode: true,
  );

  /// A superscript ordinal ("1<sup>st</sup> Time") reaches the text as two
  /// lines, a number and a suffix. The number alone looks like a page number,
  /// so the pair is joined first.
  static final _digitsOnly = RegExp(r'^\d[\d,\s]*$');
  static final _ordinalSuffix = RegExp(r'^(?:st|nd|rd|th)\b');

  static final _startsUpper = RegExp(r'^\p{Lu}', unicode: true);

  /// A figure, table or listing caption: "Figure 4.2: …", "Table 3.1 …".
  static final _caption = RegExp(r'^(?:Figure|Fig\.|Table|Listing|Algorithm)\s+[A-Z]?\d+(?:\.\d+)*\s*[:.]?\s');

  /// A table-of-contents entry: a title, a run of dot leaders, a page reference.
  static final _leader = RegExp(
    r'^(?<title>.*?)\s*(?:\.\s*){4,}\s*(?:\d{1,4}|[ivxlcdm]{1,6})\s*$',
    caseSensitive: false,
  );

  /// U+0002 is how PDFium marks a hyphen it removed at a line break: the two
  /// word halves are joined, but only after edge lines have been examined,
  /// because a footer can follow the marker on the same line.
  static const _hyphenMark = '\u0002';
  static final _joinMark = RegExp(r'(?<=\p{L})\u0002(?=\p{L})', unicode: true);

  /// Other control characters PDF engines leave behind.
  static final _controls = RegExp(r'[\u0000\u0001\u0003-\u0008\u000B\u000C\u000E-\u001F\u007F]');

  /// Glyphs in a font's private-use area carry no readable meaning.
  static final _privateUse = RegExp(r'[\uE000-\uF8FF]');
  static final _spaces = RegExp(r'[ \t]{2,}');

  /// A paragraph is cut at the next sentence end once it grows past this.
  static const _maxParagraph = 2500;

  /// Words that identify a running header or footer even when its tail changes.
  static const _prefixWords = 4;

  static PdfCleanupResult clean(List<List<String>> pages, {PdfCleanupConfig config = const PdfCleanupConfig()}) {
    final removed = <RemovedLine>[];
    final kept = <List<_Line>>[];

    final tidy = [
      for (final page in pages) _joinOrdinals([for (final l in page) _tidy(l)]),
    ];
    final repeats = config.removeRepeatedEdges ? _RepeatedEdges.detect(tidy, config) : _RepeatedEdges.none;

    for (var p = 0; p < tidy.length; p++) {
      final lines = tidy[p];
      final nonEmptyIdx = [for (var i = 0; i < lines.length; i++) if (lines[i].trim().isNotEmpty) i];
      final top = nonEmptyIdx.take(config.edgeLines).toSet();
      final bottom = nonEmptyIdx.reversed.take(config.edgeLines).toSet();
      // A header is the first line of a page and a footer one of the last two.
      final first = nonEmptyIdx.take(_RepeatedEdges.headerLines).toSet();
      final last = nonEmptyIdx.reversed.take(_RepeatedEdges.footerLines).toSet();
      final pageKept = <_Line>[];
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trim().isEmpty) {
          pageKept.add(_Line('', p));
          continue;
        }
        final isEdge = top.contains(i) || bottom.contains(i);
        if (config.extraRemove.any((rx) => rx.hasMatch(line))) {
          removed.add(RemovedLine(page: p, text: line, reason: 'custom pattern'));
          continue;
        }
        if (isEdge && config.removePageNumbers && _pageNumber.hasMatch(line)) {
          removed.add(RemovedLine(page: p, text: line, reason: 'page number'));
          continue;
        }
        if (isEdge && repeats.matches(line, header: first.contains(i), footer: last.contains(i))) {
          removed.add(RemovedLine(page: p, text: line, reason: 'repeated header/footer'));
          continue;
        }
        var text = line;
        if (isEdge && text.contains(_hyphenMark)) {
          // A footer glued on after a hyphen marker: split it off and keep the
          // hyphen, so the word can still be joined across the page break.
          final cut = repeats.footerAfterMark(text);
          if (cut >= 0) {
            removed.add(RemovedLine(page: p, text: text.substring(cut + 1).trim(), reason: 'repeated header/footer'));
            text = '${text.substring(0, cut)}-';
          }
        }
        text = _finish(text);
        final leader = _leader.firstMatch(text);
        if (leader != null) {
          // Keep the entry's title; the dots and the page number are noise
          // when listening.
          final title = leader.namedGroup('title')!.trim();
          if (title.isNotEmpty) pageKept.add(_Line(title, p, leader: true));
          continue;
        }
        pageKept.add(_Line(text, p));
      }
      kept.add(pageKept);
    }

    return PdfCleanupResult(
      paragraphs: _rebuild(kept, config),
      removed: removed,
    );
  }

  /// One extracted line without control characters, private-use glyphs and
  /// runs of spaces. Hyphen marks stay until [_finish].
  static String _tidy(String line) => line
      .replaceAll('\u00AD', '')
      .replaceAll(_controls, ' ')
      .replaceAll(_privateUse, ' ')
      .replaceAll(_spaces, ' ')
      .trimRight();

  static List<String> _joinOrdinals(List<String> lines) {
    final out = <String>[];
    for (var i = 0; i < lines.length; i++) {
      final number = lines[i].trim();
      if (i + 1 < lines.length && _digitsOnly.hasMatch(number) && _ordinalSuffix.hasMatch(lines[i + 1].trim())) {
        out.add('${number.replaceAll(RegExp(r'\s+'), '')}${lines[i + 1].trim()}');
        i++;
      } else {
        out.add(lines[i]);
      }
    }
    return out;
  }

  /// Joins the halves of words split at a removed hyphen.
  static String _finish(String line) =>
      line.replaceAll(_joinMark, '').replaceAll(_hyphenMark, ' ').replaceAll(_spaces, ' ').trimRight();

  static List<PdfParagraph> _rebuild(List<List<_Line>> pages, PdfCleanupConfig config) {
    // Typical full-line width, used to tell a wrapped line from a paragraph end.
    final lengths = <int>[
      for (final p in pages)
        for (final l in p)
          if (l.text.trim().length > 20) l.text.trim().length,
    ]..sort();
    final full = lengths.isEmpty ? 60 : lengths[(lengths.length * 0.9).floor().clamp(0, lengths.length - 1)];

    final out = <PdfParagraph>[];
    final buf = StringBuffer();
    var startPage = 0;
    var prev = '';
    var prevLeader = false;
    var prevHeading = false;

    // A numbered heading ("4.2 Backend"), or a short capitalised line with no
    // punctuation ("References", "Table of Contents").
    bool isHeading(String line) {
      if (_terminal.hasMatch(line) || _continues.hasMatch(line)) return false;
      if (line.length < full * 0.8 && _heading.hasMatch(line)) return true;
      return line.length < full * 0.45 && _startsUpper.hasMatch(line);
    }

    void flush() {
      final t = buf.toString().trim();
      if (t.isNotEmpty) out.add(PdfParagraph(t, startPage));
      buf.clear();
      prev = '';
      prevLeader = false;
      prevHeading = false;
    }

    void begin(_Line l) {
      startPage = l.page;
      buf.write(l.text.trim());
      prev = l.text.trim();
      prevLeader = l.leader;
      prevHeading = isHeading(prev);
    }

    for (final page in pages) {
      for (final l in page) {
        final line = l.text.trim();
        if (line.isEmpty) {
          // Blank lines inside a page separate paragraphs.
          flush();
          continue;
        }
        if (buf.isEmpty) {
          begin(l);
          continue;
        }
        // A paragraph may run onto the next page, but not further: past that
        // the text is a different passage, and a block must stay findable.
        final crossesTooFar = l.page > startPage + 1;
        final prevEnds = _terminal.hasMatch(prev);
        final newPara = crossesTooFar ||
            prevLeader ||
            // A heading is followed by a new paragraph, but a lower-case line
            // after a short title just continues the same phrase.
            (prevHeading && _startsNew.hasMatch(line)) ||
            (prevEnds && isHeading(line)) ||
            (!prevEnds && _heading.hasMatch(line) && isHeading(line)) ||
            _caption.hasMatch(line) ||
            l.leader && prev.length < full * 0.6 ||
            _bullet.hasMatch(line) ||
            (prevEnds && prev.length < full * 0.7 && _startsNew.hasMatch(line)) ||
            (!prevEnds && prev.length < full * 0.6 && !_continues.hasMatch(prev) && _startsNew.hasMatch(line));
        if (newPara) {
          flush();
          begin(l);
          continue;
        }
        if (config.joinHyphenation &&
            prev.endsWith('-') &&
            prev.length > 2 &&
            RegExp(r'\p{L}-$', unicode: true).hasMatch(prev) &&
            RegExp(r'^\p{Ll}', unicode: true).hasMatch(line)) {
          final s = buf.toString();
          buf
            ..clear()
            ..write(s.substring(0, s.length - 1))
            ..write(line);
        } else {
          buf
            ..write(' ')
            ..write(line);
        }
        prev = line;
        prevLeader = l.leader;
        prevHeading = false;
        if (buf.length > _maxParagraph && _terminal.hasMatch(line)) flush();
      }
    }
    flush();
    return out;
  }
}

/// A line on its page; [leader] marks a table-of-contents entry.
final class _Line {
  const _Line(this.text, this.page, {this.leader = false});

  final String text;
  final int page;
  final bool leader;
}

/// Running headers and footers found by looking across all pages.
///
/// A line is one when it repeats on many pages, allowing for the parts that
/// legitimately change: arabic or roman page numbers, and a section title
/// tacked onto the end of a header.
final class _RepeatedEdges {
  const _RepeatedEdges._(this._exact, this._topPrefixes, this._bottomPrefixes, this._identical);

  static const none = _RepeatedEdges._({}, {}, {}, {});

  /// The same short line at the very top or bottom of this many pages is a
  /// running head, even when it is a small share of a long book (a chapter
  /// title that shows on a few pages).
  static const _minIdentical = 3;
  static const _maxIdenticalLength = 90;

  /// The line as written, lower-cased and spaced evenly. Digits are kept, so
  /// "Chapter 1" and "Chapter 2" stay different lines.
  static String raw(String line) => line.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');

  /// A line recognised by its start must also be about as long as the typical
  /// header or footer that shares it, so a body line that happens to begin
  /// with the same words is never mistaken for one. The typical length is a
  /// median, so one odd line cannot stretch it.
  static bool _fits(int length, int typical) => length >= typical * 0.6 && length <= typical * 1.4 + 8;

  /// How many lines at the top and bottom can be recognised by their start.
  static const headerLines = 1;
  static const footerLines = 2;

  final Set<String> _exact;

  /// Short lines found word for word at the top or bottom of several pages.
  final Set<String> _identical;

  /// Frequent line starts, with the typical (median) length of lines using each.
  final Map<String, int> _topPrefixes;
  final Map<String, int> _bottomPrefixes;

  static final _roman = RegExp(r'^(?=[mdclxvi])m{0,3}(?:cm|cd|d?c{0,3})(?:xc|xl|l?x{0,3})(?:ix|iv|v?i{0,3})$');

  /// Lower-case, with digits and roman page numbers at either end collapsed,
  /// so "CSE 12", "CSE 13" and "CSE xii" all match.
  static String signature(String line) {
    final words = line.toLowerCase().trim().split(RegExp(r'\s+'));
    if (words.length > 1) {
      if (_roman.hasMatch(words.last)) words[words.length - 1] = '#';
      if (_roman.hasMatch(words.first)) words[0] = '#';
    }
    return words.join(' ').replaceAll(RegExp(r'\d+'), '#');
  }

  /// The first few words, for headers whose tail changes from page to page.
  /// Null when the line is too short to identify a header by its start.
  static String? prefix(String line) {
    final words = signature(line).split(' ');
    if (words.length <= PdfCleanup._prefixWords) return null;
    return words.take(PdfCleanup._prefixWords).join(' ');
  }

  static _RepeatedEdges detect(List<List<String>> pages, PdfCleanupConfig c) {
    if (pages.length < c.minPagesForRepeats) return none;
    final exact = <String, int>{};
    final tops = <String, List<int>>{};
    final bottoms = <String, List<int>>{};
    final identical = <String, int>{};

    void note(Map<String, List<int>> into, String line) {
      final pre = prefix(line);
      if (pre != null) (into[pre] ??= []).add(line.length);
    }

    for (final page in pages) {
      final lines = [for (final l in page) if (l.trim().isNotEmpty) l];
      final edge = [...lines.take(c.edgeLines), ...lines.reversed.take(c.edgeLines)];
      for (final sig in {for (final l in edge) signature(l)}) {
        if (sig.length < 2 || sig.length > 120) continue;
        exact[sig] = (exact[sig] ?? 0) + 1;
      }
      lines.take(headerLines).forEach((l) => note(tops, l));
      lines.reversed.take(footerLines).forEach((l) => note(bottoms, l));
      final positional = {
        for (final l in [...lines.take(headerLines), ...lines.reversed.take(footerLines)])
          if (l.trim().length <= _maxIdenticalLength && !PdfCleanup._terminal.hasMatch(l)) raw(l),
      };
      for (final r in positional) {
        identical[r] = (identical[r] ?? 0) + 1;
      }
    }

    final threshold = (pages.length * c.minRepeatRatio).ceil();
    bool frequent(int count) => count >= threshold && count >= 3;
    int median(List<int> v) => (v..sort())[v.length ~/ 2];
    return _RepeatedEdges._(
      {for (final e in exact.entries) if (frequent(e.value)) e.key},
      {for (final e in tops.entries) if (frequent(e.value.length)) e.key: median(e.value)},
      {for (final e in bottoms.entries) if (frequent(e.value.length)) e.key: median(e.value)},
      {for (final e in identical.entries) if (e.value >= _minIdentical && e.key.length >= 3) e.key},
    );
  }

  /// Index of the hyphen mark in [line] after which a known footer follows,
  /// or -1. Only a repeated footer qualifies, so body text that merely
  /// contains the same words is never cut.
  int footerAfterMark(String line) {
    for (var i = line.indexOf(PdfCleanup._hyphenMark); i >= 0; i = line.indexOf(PdfCleanup._hyphenMark, i + 1)) {
      final rest = line.substring(i + 1).trim();
      if (rest.isNotEmpty && matches(rest, header: false, footer: true)) return i;
    }
    return -1;
  }

  bool matches(String line, {required bool header, required bool footer}) {
    if (_exact.contains(signature(line))) return true;
    if ((header || footer) && _identical.contains(raw(line))) return true;
    final pre = prefix(line);
    if (pre == null) return false;
    final top = _topPrefixes[pre];
    final bottom = _bottomPrefixes[pre];
    return (header && top != null && _fits(line.length, top)) || (footer && bottom != null && _fits(line.length, bottom));
  }
}
