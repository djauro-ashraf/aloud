import 'dart:async';
import 'dart:math' as math;

import 'page_coverage.dart';
import 'page_index.dart';

/// Whether a page's taps and highlighting work yet.
enum PreparationState { unprepared, preparing, ready, failed }

/// A sentence found on a page.
typedef PageHit = ({int section, int sentence});

/// Page-level readiness and lookups over per-section indexes, which are
/// prepared on demand, one at a time, most urgent first. Only the most
/// recently used indexes stay in memory.
///
/// A page is ready only when every section on it is. Neither a failure nor a
/// timeout ever counts as ready.
final class PageIndexSession {
  PageIndexSession({
    required this.coverage,
    required this._prepare,
    int capacity = 12,
    this.timeout = const Duration(minutes: 1),
  }) : capacity = math.max(capacity, 2 * coverage.mostSectionsOnAPage);

  final PageCoverage coverage;
  final Future<SectionPageIndex> Function(int section) _prepare;

  /// Indexes kept in memory; never fewer than a page could need.
  final int capacity;
  final Duration timeout;

  /// Insertion order is usage order, oldest first.
  final _ready = <int, SectionPageIndex>{};
  final _failed = <int, Object>{};
  final _queue = <int>[];
  final _pending = <int, Completer<void>>{};
  final _changes = StreamController<void>.broadcast();
  bool _busy = false;
  bool _disposed = false;

  /// Fires (asynchronously) whenever a state may have changed.
  Stream<void> get changes => _changes.stream;

  void _notify() {
    if (!_disposed) _changes.add(null);
  }

  /// The index if it is in memory, marking it as just used.
  SectionPageIndex? indexOf(int section) {
    final index = _ready.remove(section);
    if (index != null) _ready[section] = index;
    return index;
  }

  PreparationState stateOf(int section) {
    if (indexOf(section) != null) return PreparationState.ready;
    if (_failed.containsKey(section)) return PreparationState.failed;
    return _pending.containsKey(section) ? PreparationState.preparing : PreparationState.unprepared;
  }

  PreparationState stateOfPage(int page) {
    final states = [for (final s in coverage.sectionsOn(page)) stateOf(s)];
    if (states.contains(PreparationState.failed)) return PreparationState.failed;
    if (states.every((s) => s == PreparationState.ready)) return PreparationState.ready;
    if (states.contains(PreparationState.preparing)) return PreparationState.preparing;
    return PreparationState.unprepared;
  }

  /// Completes when [section] is ready. Concurrent requests share one job. A
  /// failed section stays failed until [retry].
  Future<void> ensure(int section, {bool urgent = false}) {
    if (_disposed || indexOf(section) != null) return Future<void>.value();
    final failure = _failed[section];
    if (failure != null) return Future<void>.error(failure)..ignore();
    var job = _pending[section];
    if (job == null) {
      job = _pending[section] = Completer<void>();
      job.future.ignore(); // Callers that care await it.
      _queue.add(section);
      _notify();
    }
    if (urgent && _queue.remove(section)) _queue.insert(0, section);
    unawaited(_pump());
    return job.future;
  }

  Future<void> ensurePage(int page, {bool urgent = false}) =>
      Future.wait([for (final s in coverage.sectionsOn(page)) ensure(s, urgent: urgent)]);

  Future<void> retry(int page) {
    coverage.sectionsOn(page).forEach(_failed.remove);
    _notify();
    return ensurePage(page, urgent: true);
  }

  Future<void> _pump() async {
    if (_busy) return;
    _busy = true;
    while (_queue.isNotEmpty && !_disposed) {
      final section = _queue.removeAt(0);
      try {
        final index = await _prepare(section).timeout(timeout);
        if (_disposed) break;
        _ready[section] = index;
        while (_ready.length > capacity) {
          _ready.remove(_ready.keys.first);
        }
        _pending.remove(section)?.complete();
      } on Object catch (e) {
        _failed[section] = e;
        _pending.remove(section)?.completeError(e);
      }
      _notify();
    }
    _busy = false;
  }

  /// The sentence nearest a point, among all sections on the page. Null if
  /// there is none within reach, or the page is not ready. Never does I/O.
  PageHit? hit(int page, double x, double y, {required double within}) {
    if (stateOfPage(page) != PreparationState.ready) return null;
    PageHit? best;
    var bestDistance = within;
    for (final s in coverage.sectionsOn(page)) {
      final found = _ready[s]!.nearest(page, x, y, within: bestDistance);
      if (found != null && (best == null || found.distance < bestDistance)) {
        best = (section: s, sentence: found.sentence);
        bestDistance = found.distance;
      }
    }
    return best;
  }

  /// The first sentence on exactly [page], in reading order; never a later
  /// page's. Null if there is none or the page is not ready.
  PageHit? firstOn(int page) {
    if (stateOfPage(page) != PreparationState.ready) return null;
    for (final s in coverage.sectionsOn(page)) {
      final sentence = _ready[s]!.firstSentenceOn(page);
      if (sentence != null) return (section: s, sentence: sentence);
    }
    return null;
  }

  /// Drops every index except those of [keepPage] (memory pressure).
  void release({int? keepPage}) {
    final keep = keepPage == null ? const <int>[] : coverage.sectionsOn(keepPage);
    _ready.removeWhere((s, _) => !keep.contains(s));
    _notify();
  }

  void dispose() {
    _disposed = true;
    _queue.clear();
    for (final job in _pending.values) {
      job.complete();
    }
    _pending.clear();
    _ready.clear();
    unawaited(_changes.close());
  }
}
