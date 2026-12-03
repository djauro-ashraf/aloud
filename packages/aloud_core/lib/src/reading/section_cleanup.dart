import 'reading_model.dart';

/// Clean-ups that need the whole book at once: whether something is noise or
/// meaning often depends on how often it occurs.
abstract final class SectionCleanup {
  /// Stands in for an empty paragraph while a book is being built. Some books
  /// separate scenes with a blank paragraph; others use blank paragraphs as
  /// plain spacing. [resolveSpacers] decides which, once the whole book is known.
  static const spacer = ReaderBlock(kind: BlockKind.sceneBreak, text: '');

  /// The text of a scene break, as used for an `<hr>` or a row of asterisks.
  static const _breakText = '* * *';

  /// More than this share of paragraphs being blank means they are spacing.
  static const _maxSpacerShare = 0.08;
  static const _minSpacerAllowance = 8;

  static bool _isSpacer(ReaderBlock b) => b.kind == BlockKind.sceneBreak && b.text.isEmpty;
  static bool _isText(ReaderBlock b) => b.kind == BlockKind.paragraph || b.kind == BlockKind.quote;

  /// Turns [spacer] markers into scene breaks when they are rare enough to be
  /// deliberate, and removes them otherwise.
  ///
  /// A break is kept only between two paragraphs: one at the start or end of a
  /// chapter, next to a heading or an image, or repeated in a row, is spacing.
  static List<ReaderSection> resolveSpacers(List<ReaderSection> sections) {
    var spacers = 0;
    var paragraphs = 0;
    for (final s in sections) {
      for (final b in s.blocks) {
        if (_isSpacer(b)) {
          spacers++;
        } else if (_isText(b)) {
          paragraphs++;
        }
      }
    }
    if (spacers == 0) return sections;

    final allowance = (paragraphs * _maxSpacerShare).floor();
    final deliberate = spacers <= (allowance < _minSpacerAllowance ? _minSpacerAllowance : allowance);

    return [
      for (final s in sections)
        ReaderSection(
          title: s.title,
          blocks: deliberate ? _breaksBetweenParagraphs(s.blocks) : [for (final b in s.blocks) if (!_isSpacer(b)) b],
        ),
    ];
  }

  static List<ReaderBlock> _breaksBetweenParagraphs(List<ReaderBlock> blocks) {
    final out = <ReaderBlock>[];
    var pending = false;
    for (final b in blocks) {
      if (_isSpacer(b)) {
        pending = out.isNotEmpty && _isText(out.last);
        continue;
      }
      if (pending && _isText(b)) out.add(const ReaderBlock(kind: BlockKind.sceneBreak, text: _breakText));
      pending = false;
      out.add(b);
    }
    return out;
  }

  /// Removes short paragraphs that open or close several chapters word for word
  /// — a publisher's or a site's watermark, a "back to contents" link.
  ///
  /// Only the first and last two blocks of a section are looked at, and a line
  /// must occur in at least three sections and a fifth of them, so a sentence
  /// that merely recurs in the story is safe.
  static List<ReaderSection> dropRepeatedBoilerplate(List<ReaderSection> sections) {
    if (sections.length < 4) return sections;

    final found = <String, int>{};
    for (final s in sections) {
      for (final text in {for (final i in _edgeIndexes(s.blocks)) if (_candidate(s.blocks[i])) _key(s.blocks[i].text)}) {
        found[text] = (found[text] ?? 0) + 1;
      }
    }
    final needed = (sections.length * 0.2).ceil().clamp(3, sections.length);
    final repeated = {for (final e in found.entries) if (e.value >= needed) e.key};
    if (repeated.isEmpty) return sections;

    return [
      for (final s in sections)
        ReaderSection(
          title: s.title,
          blocks: [
            for (var i = 0; i < s.blocks.length; i++)
              if (!(_edgeIndexes(s.blocks).contains(i) && _candidate(s.blocks[i]) && repeated.contains(_key(s.blocks[i].text))))
                s.blocks[i],
          ],
        ),
    ];
  }

  static const _maxBoilerplateLength = 60;

  static bool _candidate(ReaderBlock b) =>
      b.kind == BlockKind.paragraph && b.text.trim().isNotEmpty && b.text.trim().length <= _maxBoilerplateLength;

  static String _key(String text) => text.toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');

  static Set<int> _edgeIndexes(List<ReaderBlock> blocks) => {
        for (var i = 0; i < blocks.length && i < 2; i++) i,
        for (var i = blocks.length - 1; i >= 0 && i >= blocks.length - 2; i--) i,
      };
}
