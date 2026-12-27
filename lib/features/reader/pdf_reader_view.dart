import 'dart:async';
import 'dart:developer';

import 'package:aloud_core/aloud_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../app/core_providers.dart';
import '../../core/highlight.dart';
import '../../core/prefs.dart';
import '../../core/ui/widgets.dart';
import '../../data/models/models.dart';
import 'pdf_session.dart';
import 'reading_controller.dart';

/// What to paint on the pages: rectangles in PDF page space, keyed by the
/// zero-based page index they belong to.
final class PdfHighlight {
  const PdfHighlight({this.lines = const {}, this.words = const {}, this.markedPage});

  /// One box per text line of the sentence being read.
  final Map<int, List<PageBox>> lines;

  /// The word being spoken, when the voice reports one.
  final Map<int, List<PageBox>> words;

  /// A page to mark as a whole because the sentence cannot be located on it.
  final int? markedPage;

  static const none = PdfHighlight();
}

/// The PDF as it was printed, with the spoken sentence (and, with the device
/// voice, the spoken word) marked on the page.
///
/// Everything it needs about text positions comes from the [PdfSession], which
/// outlives this widget. A page is covered until its taps and highlighting
/// work; after that a tap is a lookup, with no reading of the PDF.
class PdfReaderView extends ConsumerStatefulWidget {
  const PdfReaderView({
    super.key,
    required this.doc,
    required this.controller,
    required this.session,
    required this.visible,
  });

  final Doc doc;
  final PdfViewerController controller;
  final PdfSession session;

  /// False while the text view is shown instead. The view is kept, with its
  /// zoom and position, but does no work.
  final bool visible;

  @override
  ConsumerState<PdfReaderView> createState() => _PdfReaderViewState();
}

class _PdfReaderViewState extends ConsumerState<PdfReaderView> {
  /// How far from a fingertip's centre a word may be and still count as tapped.
  static const _fingertipDp = 40.0;

  late final String _path;
  late final PdfViewerParams _params;
  final _highlight = ValueNotifier<PdfHighlight>(PdfHighlight.none);
  late final ValueNotifier<PdfHighlightStyle> _style;

  bool _viewerReady = false;
  bool _restored = false;

  /// The reader has scrolled or zoomed here since the view was last shown.
  bool _moved = false;

  /// The last build, reused while hidden.
  Widget? _shownContent;

  /// The sentence being narrated, once its section is indexed.
  SectionPageIndex? _index;
  int _sentence = 0;

  /// Page of the narrated paragraph, and whether to outline it.
  int? _page;
  bool _unlocated = false;

  /// What was last scrolled to, so preparation finishing doesn't move the view.
  (int, int)? _followed;

  PdfSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _path = ref.read(servicesProvider).paths.sourceFile(widget.doc.id, widget.doc.sourceFile ?? 'source.pdf').path;
    _style = ValueNotifier(PdfHighlightStyle.from(ref.read(settingsProvider)));
    _params = PdfViewerParams(
      onGeneralTap: _onGeneralTap,
      pageOverlaysBuilder: _pageOverlays,
      viewerOverlayBuilder: _viewerOverlays,
      onInteractionStart: (_) => _userMoved(),
      onPageChanged: _onPageChanged,
      onViewerReady: (_, _) {
        _viewerReady = true;
        final anchor = _session.anchor;
        if (anchor != null && !anchor.fromPages) {
          // First opened after browsing in the text view.
          _session.anchor = null;
          _restored = true;
          _scrollToPage(anchor.page);
        }
        _restore();
        _onPageChanged(widget.controller.pageNumber);
      },
    );
    _session.addListener(_onSession);
    ref
      ..listenManual(readingProvider.select((s) => (s.content, s.section, s.cursor, s.translated)),
          (_, _) => _update(), fireImmediately: true)
      // Pressing play means "show me what is being read".
      ..listenManual(readingProvider.select((s) => s.isPlaying), (was, playing) {
        if (!playing || was == true || !widget.visible) return;
        _moved = false;
        _followed = null;
        _session.following = true;
        _update();
      })
      ..listenManual(wordCursorProvider, (_, _) => _publish())
      ..listenManual(settingsProvider.select((m) => Prefs.highlightMode.read(m)), (_, _) => _publish())
      ..listenManual(settingsProvider.select(PdfHighlightStyle.from), (_, style) => _style.value = style);
  }

  @override
  void didUpdateWidget(PdfReaderView old) {
    super.didUpdateWidget(old);
    if (!identical(old.session, widget.session)) {
      old.session.removeListener(_onSession);
      _session.addListener(_onSession);
      _index = null;
    }
    // Post-frame: these move the viewer, which must not happen during build.
    if (old.visible && !widget.visible) WidgetsBinding.instance.addPostFrameCallback((_) => _onHidden());
    // A turn later than the other view's "hidden" callback, which records where
    // the reader was there.
    if (!old.visible && widget.visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) => Timer.run(_onShown));
    }
  }

  @override
  void dispose() {
    _session.removeListener(_onSession);
    _highlight.dispose();
    _style.dispose();
    super.dispose();
  }

  void _onSession() {
    if (!mounted || !widget.visible) return;
    setState(() {});
    _update();
  }

  void _userMoved() {
    _moved = true;
    _session.following = false;
  }

  // ── Switching views ────────────────────────────────────────────────────

  void _onHidden() {
    if (!mounted || !_viewerReady || !widget.controller.isReady) return;
    final page = widget.controller.pageNumber;
    if (_moved && page != null) _session.anchor = (fromPages: true, page: page - 1);
    _moved = false;
    // Keep what is on screen, so coming back is instant; free the rest.
    widget.controller.releaseCachedImages();
  }

  void _onShown() {
    if (!mounted) return;
    _update();
    final anchor = _session.anchor;
    if (anchor != null && !anchor.fromPages && widget.controller.isReady) {
      // The reader browsed in the text view: show the same place.
      _session.anchor = null;
      if (widget.controller.pageNumber != anchor.page + 1) _scrollToPage(anchor.page);
    } else if (_session.following) {
      _show();
    }
  }

  /// Puts the top of [page] at the top of the view without changing the zoom.
  void _scrollToPage(int page) {
    final c = widget.controller;
    if (!c.isReady || page < 0 || page >= c.layout.pageLayouts.length) return;
    final visible = c.visibleRect;
    final top = c.layout.pageLayouts[page].top;
    unawaited(c.goTo(c.calcMatrixFor(Offset(visible.center.dx, top + visible.height / 2))));
  }

  // ── Highlight ──────────────────────────────────────────────────────────

  /// Works out what to paint from the index. Never reads the PDF.
  void _update() {
    if (!mounted || !widget.visible) return;
    final s = ref.read(readingProvider);
    final content = s.content;
    final index = s.index;
    _index = null;
    _page = null;
    _unlocated = false;
    // Translated text no longer matches the printed page.
    if (content == null || index == null || index.isEmpty || s.translated) {
      _publish();
      return;
    }
    final sentence = index.sentences[s.cursor.clamp(0, index.length - 1)];
    _page = content.blocks[sentence.block].page;
    _sentence = sentence.index;
    _index = _session.indexOf(s.section);
    if (_index == null) {
      unawaited(_session.prepareSection(s.section)); // notifies when ready
    } else {
      // Outline the page only when there are words to find but none were.
      _unlocated = _index!.sentenceLines(_sentence).isEmpty && WordTokenizer.spans(sentence.text).isNotEmpty;
    }
    _publish();
    _restore();
    final at = (s.section, sentence.index);
    if (_followed != at && _index != null) {
      _followed = at;
      if (_session.following && Prefs.autoScroll.read(ref.read(settingsProvider))) _show();
    }
  }

  void _publish() {
    if (!mounted || !widget.visible) return;
    final mode = HighlightMode.parse(Prefs.highlightMode.read(ref.read(settingsProvider)));
    final index = _index;
    if (mode == HighlightMode.off || index == null) {
      _highlight.value = PdfHighlight.none;
      return;
    }
    if (_unlocated) {
      _highlight.value = PdfHighlight(markedPage: _page);
      return;
    }
    final word = ref.read(wordCursorProvider);
    final words = word == null ? const <int, List<PageBox>>{} : index.wordBoxes(_sentence, word);
    final hasWord = words.isNotEmpty;
    _highlight.value = PdfHighlight(
      lines: mode.showsSentence(hasWord: hasWord) ? index.sentenceLines(_sentence) : const {},
      words: mode.showsWord(hasWord: hasWord) ? words : const {},
    );
  }

  /// Brings the narrated sentence into view.
  void _show() {
    final c = widget.controller;
    if (!c.isReady) return;
    final lines = _index?.sentenceLines(_sentence);
    if (lines != null && lines.isNotEmpty) {
      final page = lines.keys.reduce((a, b) => a < b ? a : b);
      final box = lines[page]!.first;
      final target = c.calcRectForRectInsidePage(
        pageNumber: page + 1,
        rect: PdfRect(box.left, box.top, box.right, box.bottom),
      );
      unawaited(c.ensureVisible(target, margin: 96));
    } else if (_page != null && c.pageNumber != _page! + 1) {
      _scrollToPage(_page!);
    }
  }

  /// Opens on the page the reader left off at.
  void _restore() {
    if (_restored || !_viewerReady || _page == null) return;
    _restored = true;
    final page = _index?.sentenceLines(_sentence).keys.firstOrNull ?? _page!;
    if (page > 0) unawaited(widget.controller.goToPage(pageNumber: page + 1, duration: Duration.zero));
  }

  void _onPageChanged(int? pageNumber) {
    if (pageNumber == null) return;
    final page = pageNumber - 1;
    unawaited(_session.preparePage(page, urgent: true));
    // The neighbours, so scrolling on finds them ready.
    unawaited(_session.preparePage(page + 1));
    if (page > 0) unawaited(_session.preparePage(page - 1));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {}); // the "read from this page" button
    });
  }

  // ── Reading from a tap ─────────────────────────────────────────────────

  bool _onGeneralTap(BuildContext context, PdfViewerController controller, PdfViewerGeneralTapHandlerDetails details) {
    final mode = TapToRead.parse(Prefs.tapToRead.read(ref.read(settingsProvider)));
    final wanted = switch (mode) {
      TapToRead.doubleTap => PdfViewerGeneralTapType.doubleTap,
      TapToRead.singleTap => PdfViewerGeneralTapType.tap,
      TapToRead.off => null,
    };
    if (wanted == null || details.type != wanted) return false;
    final hit = controller.getPdfPageHitTestResult(details.documentPosition, useDocumentLayoutCoordinates: true);
    if (hit == null) return false;
    _readAt(hit);
    // A single tap is also used for links and the like; only a double tap is ours alone.
    return mode == TapToRead.doubleTap;
  }

  void _readAt(PdfPageHitTestResult hit) {
    final page = hit.page.pageNumber - 1;
    switch (_session.stateOfPage(page)) {
      case PreparationState.failed:
        context.snack('This page could not be prepared. Use "Try again" on it.');
        return;
      case PreparationState.unprepared || PreparationState.preparing:
        unawaited(_session.preparePage(page, urgent: true));
        context.snack('This page is still being prepared.');
        return;
      case PreparationState.ready:
        break;
    }
    final found = Timeline.timeSync(
      'aloud.tap',
      () => _session.hit(page, hit.offset.x, hit.offset.y, within: _reachInPoints(hit.page)),
    );
    if (found != null) {
      _read(found);
    } else if (_session.firstOn(page) == null) {
      context.snack('This page has no text to tap. If it is a scan, try "Re-process text".');
    } else {
      context.snack('No readable text there. Double-tap on the text itself.');
    }
  }

  void _read(PageHit found) {
    _moved = false;
    _followed = null;
    _session.following = true;
    unawaited(ref.read(readingProvider.notifier).readFrom(found.section, found.sentence));
  }

  /// A fingertip's reach, in PDF points at the current zoom.
  double _reachInPoints(PdfPage page) {
    final c = widget.controller;
    final onScreen = c.layout.pageLayouts[page.pageNumber - 1].width * c.currentZoom;
    return _fingertipDp * page.width / onScreen;
  }

  // ── Viewer hooks ───────────────────────────────────────────────────────

  List<Widget> _pageOverlays(BuildContext context, Rect pageRect, PdfPage page) => [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _HighlightPainter(page: page, highlight: _highlight, style: _style)),
          ),
        ),
        Positioned.fill(
          child: _PageGate(key: ValueKey(page.pageNumber), session: _session, page: page.pageNumber - 1),
        ),
      ];

  List<Widget> _viewerOverlays(BuildContext context, Size size, PdfViewerHandleLinkTap handleLinkTap) => [
        PdfViewerScrollThumb(
          controller: widget.controller,
          orientation: ScrollbarOrientation.right,
          thumbSize: const Size(48, 30),
          thumbBuilder: (context, thumbSize, pageNumber, controller) =>
              Listener(onPointerDown: (_) => _userMoved(), child: _PageHandle(page: pageNumber)),
        ),
      ];

  Widget? _readButton() {
    final c = widget.controller;
    if (!_viewerReady || !c.isReady) return null;
    final page = (c.pageNumber ?? 1) - 1;
    if (_session.stateOfPage(page) != PreparationState.ready) return null; // the page says why
    final first = _session.firstOn(page);
    if (first == null) return null;
    return FloatingActionButton.extended(
      onPressed: () => _read(first),
      icon: const Icon(Icons.record_voice_over),
      label: const Text('Read from this page'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final last = _shownContent;
    if (!widget.visible && last != null) return last;
    final button = _readButton();
    return _shownContent = Stack(
      children: [
        Positioned.fill(
          child: PdfViewer.file(_path, controller: widget.controller, initialPageNumber: 1, params: _params),
        ),
        if (!_session.following)
          Positioned(
            right: 16,
            bottom: 84,
            child: FloatingActionButton.small(
              heroTag: null,
              tooltip: 'Back to the spoken sentence',
              onPressed: () {
                _moved = false;
                _session.following = true;
                _show();
              },
              child: const Icon(Icons.my_location),
            ),
          ),
        if (button != null) Positioned(left: 0, right: 0, bottom: 16, child: Center(child: button)),
      ],
    );
  }
}

/// What lies over one page: nothing once it is ready, otherwise an honest
/// account of why it cannot be tapped yet.
class _PageGate extends StatefulWidget {
  const _PageGate({super.key, required this.session, required this.page});

  final PdfSession session;
  final int page;

  @override
  State<_PageGate> createState() => _PageGateState();
}

class _PageGateState extends State<_PageGate> {
  @override
  void initState() {
    super.initState();
    widget.session.addListener(_changed);
    // Any page on screen (or about to be) gets prepared.
    unawaited(widget.session.preparePage(widget.page));
  }

  @override
  void dispose() {
    widget.session.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final state = session.stateOfPage(widget.page);
    switch (state) {
      case PreparationState.ready:
        return session.firstOn(widget.page) == null
            ? const _Note('No selectable text on this page')
            : const SizedBox.shrink();
      case PreparationState.unprepared:
        // Dropped from memory since it was on screen: load it again.
        WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(session.preparePage(widget.page)));
      case PreparationState.preparing || PreparationState.failed:
        break;
    }
    final failed = state == PreparationState.failed;
    final retry = FilledButton.tonal(
      onPressed: () => unawaited(session.retry(widget.page)),
      child: const Text('Try again'),
    );
    if (session.viewOnly) {
      return failed
          ? Align(alignment: Alignment.topCenter, child: Padding(padding: const EdgeInsets.all(8), child: retry))
          : const _Note('View only: tapping is not ready yet');
    }
    final theme = Theme.of(context);
    return Stack(
      children: [
        // Scrolling still works over the cover; only the buttons take touches.
        Positioned.fill(
          child: IgnorePointer(
            child: ColoredBox(
              color: theme.scaffoldBackgroundColor,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (failed)
                        Icon(Icons.error_outline, size: 32, color: theme.colorScheme.error)
                      else
                        const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3)),
                      const SizedBox(height: 12),
                      Text(
                        failed ? "Couldn't prepare page ${widget.page + 1}" : 'Preparing page ${widget.page + 1}…',
                        style: theme.textTheme.titleSmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Align(
          alignment: const Alignment(0, 0.45),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (failed) ...[retry, const SizedBox(width: 8)],
                TextButton(onPressed: session.chooseViewOnly, child: const Text('View without tapping')),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A small notice at the top of a page.
class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.topCenter,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            margin: const EdgeInsets.all(6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: scheme.inverseSurface.withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(text, style: TextStyle(color: scheme.onInverseSurface, fontSize: 12)),
          ),
        ),
      ),
    );
  }
}

/// Paints the sentence and word marks over one page.
class _HighlightPainter extends CustomPainter {
  _HighlightPainter({required this.page, required this.highlight, required this.style})
      : super(repaint: Listenable.merge([highlight, style]));

  final PdfPage page;
  final ValueListenable<PdfHighlight> highlight;
  final ValueListenable<PdfHighlightStyle> style;

  @override
  void paint(Canvas canvas, Size size) {
    final h = highlight.value;
    final st = style.value;
    final index = page.pageNumber - 1;
    final color = Color(st.color);

    if (h.markedPage == index) {
      final frame = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)).deflate(st.thickness / 2);
      canvas.drawRRect(
        frame,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = st.thickness
          ..color = color.withValues(alpha: 0.7),
      );
    }

    final lines = h.lines[index];
    if (lines != null) {
      final fill = Paint()..color = color.withValues(alpha: 0.22);
      for (final box in lines) {
        canvas.drawRRect(_rounded(box, size, st), fill);
      }
    }

    final words = h.words[index];
    if (words != null) {
      final outline = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = st.thickness
        ..color = color;
      for (final box in words) {
        canvas.drawRRect(_rounded(box, size, st), outline);
      }
    }
  }

  RRect _rounded(PageBox box, Size size, PdfHighlightStyle st) {
    final r = PdfRect(box.left, box.top, box.right, box.bottom).toRect(page: page, scaledPageSize: size);
    return RRect.fromRectAndRadius(
      Rect.fromLTRB(r.left - st.padH, r.top - st.padV + st.offsetY, r.right + st.padH, r.bottom + st.padV + st.offsetY),
      const Radius.circular(3),
    );
  }

  @override
  bool shouldRepaint(_HighlightPainter old) =>
      old.page != page || old.highlight != highlight || old.style != style;
}

/// The draggable handle that shows the page being scrolled to.
class _PageHandle extends StatelessWidget {
  const _PageHandle({required this.page});

  final int? page;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Center(
        child: Text(
          page == null ? '' : '$page',
          style: TextStyle(color: scheme.onPrimary, fontWeight: FontWeight.w600, fontSize: 13),
        ),
      ),
    );
  }
}
