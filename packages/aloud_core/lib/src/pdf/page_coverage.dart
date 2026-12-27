import 'dart:convert';
import 'dart:math' as math;

import '../reading/reading_model.dart';

typedef PageRange = ({int first, int last});

/// Which sections have text on which pages. A page can belong to several
/// (a chapter ending and the next one starting on it).
final class PageCoverage {
  const PageCoverage(this.ranges);

  /// By section; null for a section without paged text.
  final List<PageRange?> ranges;

  /// The pages a section's text can touch. A paragraph starts on the page its
  /// block records and runs at most onto the next.
  static PageRange? rangeOf(ReaderSection section) {
    int? first;
    int? last;
    for (final b in section.blocks) {
      final p = b.page;
      if (p == null) continue;
      if (first == null || p < first) first = p;
      if (last == null || p > last) last = p;
    }
    return first == null ? null : (first: first, last: last! + 1);
  }

  /// Sections that may have text on [page], in reading order.
  List<int> sectionsOn(int page) => [
        for (var i = 0; i < ranges.length; i++)
          if (ranges[i] case (:final first, :final last) when page >= first && page <= last) i,
      ];

  /// The most sections any one page belongs to.
  int get mostSectionsOnAPage {
    var most = 0;
    for (final r in ranges) {
      if (r != null) most = math.max(most, sectionsOn(r.first).length);
    }
    return most;
  }

  String encode() => jsonEncode([for (final r in ranges) r == null ? null : [r.first, r.last]]);

  static PageCoverage? decode(String raw, {required int sectionCount}) {
    try {
      final list = jsonDecode(raw) as List<Object?>;
      if (list.length != sectionCount) return null;
      return PageCoverage([
        for (final r in list) r == null ? null : (first: (r as List)[0] as int, last: r[1] as int),
      ]);
    } on Object {
      return null;
    }
  }
}
