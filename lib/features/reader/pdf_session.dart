import 'dart:async';

import 'package:aloud_core/aloud_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../app/core_providers.dart';
import '../../data/pdf/pdf_extract.dart';
import '../../data/pdf/pdf_indexer.dart';
import '../../data/storage/pdf_index_store.dart';

/// Where the reader was looking in one view, to show the same place in the
/// other.
typedef BrowseAnchor = ({bool fromPages, int page});

/// Everything about one open PDF that must outlive its views: the page index,
/// whether the views follow the narrator, and where the reader browsed to.
/// Switching between page and text view touches none of it.
final class PdfSession extends ChangeNotifier {
  PdfSession(this._preparer) {
    _started = _start();
  }

  final PdfPreparer _preparer;
  late Future<void> _started;
  PageIndexSession? _index;
  StreamSubscription<void>? _changes;
  Object? _error;
  bool _disposed = false;

  bool _following = true;
  bool _viewOnly = false;

  /// Set by the view being hidden, if the reader had moved in it.
  BrowseAnchor? anchor;

  /// Whether the views move with the narrator. Turned off when the reader
  /// scrolls away, on again when they ask to go back.
  bool get following => _following;
  set following(bool value) {
    if (_following == value) return;
    _following = value;
    _notify();
  }

  /// The reader chose to look at pages that are not ready to be tapped.
  bool get viewOnly => _viewOnly;
  void chooseViewOnly() {
    _viewOnly = true;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _start() async {
    _error = null;
    try {
      final coverage = await _preparer.coverage();
      if (_disposed) return;
      final index = _index = PageIndexSession(coverage: coverage, prepare: _preparer.section);
      _changes = index.changes.listen((_) => _notify());
    } on Object catch (e) {
      _error = e;
    }
    _notify();
  }

  PreparationState stateOfPage(int page) =>
      _index?.stateOfPage(page) ?? (_error == null ? PreparationState.preparing : PreparationState.failed);

  /// Prepares a page; the outcome shows in [stateOfPage].
  Future<void> preparePage(int page, {bool urgent = false}) async {
    await _started;
    try {
      await _index?.ensurePage(page, urgent: urgent);
    } on Object {
      // Kept as the page's failed state.
    }
  }

  /// Prepares the section being narrated, for its highlight.
  Future<void> prepareSection(int section) async {
    await _started;
    try {
      await _index?.ensure(section);
    } on Object {
      // Its pages show the failure.
    }
  }

  Future<void> retry(int page) async {
    if (_index == null) {
      _started = _start();
      return preparePage(page, urgent: true);
    }
    try {
      await _index!.retry(page);
    } on Object {
      // Still failed, and shown as such.
    }
  }

  SectionPageIndex? indexOf(int section) => _index?.indexOf(section);
  PageHit? hit(int page, double x, double y, {required double within}) => _index?.hit(page, x, y, within: within);
  PageHit? firstOn(int page) => _index?.firstOn(page);

  void releaseMemory(int visiblePage) {
    _preparer.releaseMemory();
    _index?.release(keepPage: visiblePage);
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_changes?.cancel());
    _index?.dispose();
    super.dispose();
  }
}

/// The session of an open PDF, kept while the reader page is.
final pdfSessionProvider = Provider.autoDispose.family<PdfSession, String>((ref, docId) {
  final services = ref.watch(servicesProvider);
  Future<PdfDocument>? document;

  // Opened only if a page has to be read: imported books are already indexed.
  Future<PageWords?> extract(int page) async {
    final PdfDocument pdf;
    try {
      final doc = await services.library.getDoc(docId);
      final path = services.paths.sourceFile(docId, doc?.sourceFile ?? 'source.pdf').path;
      pdf = await (document ??= PdfDocument.openFile(path));
    } on Object {
      document = null; // Let a retry open it again.
      rethrow;
    }
    if (page < 0 || page >= pdf.pages.length) return null;
    final raw = await pdf.pages[page].loadText();
    return raw == null ? null : pageWordsOf(raw);
  }

  final session = PdfSession(PdfPreparer(
    store: PdfIndexStore(services.paths.docDir(docId)),
    shape: () async {
      final doc = await services.library.getDoc(docId);
      return (sections: doc?.sectionCount ?? 0, pages: doc?.pageCount ?? 0);
    },
    readSection: (s) => services.content.readSection(docId, s),
    extract: extract,
  ));
  ref.onDispose(() {
    session.dispose();
    final open = document;
    if (open != null) unawaited(open.then((d) => d.dispose(), onError: (Object _) {}));
  });
  return session;
});
