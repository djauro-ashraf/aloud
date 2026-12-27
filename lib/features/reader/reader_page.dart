import 'dart:async';

import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../app/core_providers.dart';
import '../../core/prefs.dart';
import '../../core/ui/widgets.dart';
import '../../data/models/models.dart';
import '../comics/comic_reader_view.dart';
import '../library/import_flow.dart';
import '../web_import/browser_page.dart';
import '../web_import/web_import_service.dart';
import 'highlight_sheet.dart';
import 'pdf_reader_view.dart';
import 'pdf_session.dart';
import 'player_bar.dart';
import 'reader_sheets.dart';
import 'reading_controller.dart';
import 'text_reader_view.dart';

/// Reader for one document. Picks the right view for the document kind.
class ReaderPage extends ConsumerStatefulWidget {
  const ReaderPage({super.key, required this.docId});

  final String docId;

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

/// Books already offered a re-process during this run, so the offer is made once.
final _offeredReprocess = <String>{};

class _ReaderPageState extends ConsumerState<ReaderPage> with WidgetsBindingObserver {
  final _pdf = PdfViewerController();

  /// The open PDF's index and view state; outlives both views.
  PdfSession? _session;

  /// Views are built when first shown, then kept.
  bool _pagesShown = false;
  bool _textShown = false;
  bool _pageMode = true;
  bool _fetching = false;

  /// Changes after a re-process so the page view starts afresh on the new text.
  Key _pageViewKey = UniqueKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(Future<void>.microtask(() => ref.read(readingProvider.notifier).open(widget.docId)));
    ref.listenManual<Doc?>(docProvider(widget.docId), (_, doc) => _offerReprocess(doc), fireImmediately: true);
    ref.listenManual<bool>(
      settingsProvider.select((m) => Prefs.keepScreenOn.read(m)),
      (_, keepOn) => unawaited(keepOn ? WakelockPlus.enable() : WakelockPlus.disable()),
      fireImmediately: true,
    );
  }

  @override
  void didHaveMemoryPressure() {
    if (!_pdf.isReady) return;
    _session?.releaseMemory((_pdf.pageNumber ?? 1) - 1);
    _pdf.releaseCachedImages();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(WakelockPlus.disable());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doc = ref.watch(docProvider(widget.docId));
    final ctrl = ref.read(readingProvider.notifier);

    ref.listen<String?>(readingProvider.select((s) => s.notice), (_, n) {
      if (n == null) return;
      context.snack(
        n,
        action: ref.read(readingProvider).chooseLanguage
            ? SnackBarAction(label: 'Choose', onPressed: () => unawaited(showSourceLanguageSheet(context)))
            : null,
      );
      ctrl.clearNotice();
    });
    ref.listen<String?>(readingProvider.select((s) => s.error), (_, e) {
      if (e == null) return;
      context.snack(
        e,
        action: SnackBarAction(label: 'Voices', onPressed: () => context.push('/voices')),
      );
      ctrl.clearError();
    });
    // Playback was closed from the notification / mini-player: leave the reader.
    ref.listen<bool>(readingProvider.select((s) => s.doc == null && !s.loading), (prev, closed) {
      if (prev == false && closed && context.canPop()) context.pop();
    });
    if (doc == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const EmptyState(icon: Icons.error_outline, title: 'This item no longer exists'),
      );
    }
    if (doc.kind == DocKind.comic) return ComicReaderView(doc: doc);

    final s = ref.watch(readingProvider);
    final isPdf = doc.kind == DocKind.pdf;
    // Translated speech no longer matches the printed page, so show the text.
    final showPages = isPdf && _pageMode && !s.translated;
    // Watching keeps the session for as long as this page is open.
    _session = isPdf ? ref.watch(pdfSessionProvider(doc.id)) : null;
    if (showPages) _pagesShown = true;
    if (isPdf && !showPages) _textShown = true;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(doc.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium),
            if (s.sectionTitle.isNotEmpty && s.sectionCount > 1)
              Text(s.sectionTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        actions: [
          if (isPdf)
            IconButton(
              tooltip: _pageMode ? 'Text view' : 'Page view',
              icon: Icon(_pageMode ? Icons.subject : Icons.picture_as_pdf_outlined),
              onPressed: () => setState(() => _pageMode = !_pageMode),
            ),
          if (s.sectionCount > 1)
            IconButton(
              tooltip: 'Chapters',
              icon: const Icon(Icons.list),
              onPressed: () => showChaptersSheet(context),
            ),
          if (showPages)
            IconButton(
              tooltip: 'Highlight & tapping',
              icon: const Icon(Icons.highlight),
              onPressed: () => showHighlightSheet(context, pdf: true),
            )
          else
            IconButton(
              tooltip: 'Appearance',
              icon: const Icon(Icons.text_fields),
              onPressed: () => showAppearanceSheet(context),
            ),
          if (s.translating)
            IconButton(
              tooltip: 'Cancel translation',
              icon: const Icon(Icons.close),
              onPressed: () => unawaited(ctrl.cancelTranslation()),
            )
          else
            IconButton(
              tooltip: s.translated ? 'Show original' : 'Translate',
              icon: Icon(Icons.translate, color: s.translated ? Theme.of(context).colorScheme.primary : null),
              onPressed: () => ctrl.setTranslated(!s.translated),
            ),
          PopupMenuButton<String>(
            onSelected: (v) => _onMenu(v, doc),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'voices', child: Text('Voice & engine')),
              const PopupMenuItem(value: 'rules', child: Text('Listening rules')),
              const PopupMenuItem(value: 'language', child: Text('Source language')),
              const PopupMenuItem(value: 'translation', child: Text('Translation settings')),
              if (doc.kind == DocKind.web && doc.nextUrl != null)
                const PopupMenuItem(value: 'more', child: Text('Fetch more chapters')),
              if (doc.kind == DocKind.web && (doc.nextUrl ?? doc.sourceUrl) != null)
                const PopupMenuItem(value: 'browse', child: Text('Browse & add chapters')),
              if (isPdf) const PopupMenuItem(value: 'reprocess', child: Text('Re-process text')),
              if (doc.sourceUrl != null) const PopupMenuItem(value: 'open', child: Text('Open original page')),
            ],
          ),
        ],
        bottom: s.translating
            ? PreferredSize(
                preferredSize: const Size.fromHeight(4),
                child: LinearProgressIndicator(value: s.translateProgress),
              )
            : null,
      ),
      // Both views of a PDF stay alive, so switching keeps zoom, scroll
      // position and everything prepared.
      body: !isPdf
          ? const TextReaderView(bottomPadding: 40)
          : Stack(
              fit: StackFit.expand,
              children: [
                if (_pagesShown)
                  _Pane(
                    key: const ValueKey('pages'),
                    shown: showPages,
                    child: PdfReaderView(
                      key: _pageViewKey,
                      doc: doc,
                      controller: _pdf,
                      session: _session!,
                      visible: showPages,
                    ),
                  ),
                if (_textShown)
                  _Pane(
                    key: const ValueKey('text'),
                    shown: !showPages,
                    child: TextReaderView(bottomPadding: 40, visible: !showPages, session: _session),
                  ),
              ],
            ),
      bottomNavigationBar: _fetching ? const LinearProgressIndicator() : const PlayerBar(),
    );
  }

  /// A PDF prepared by an older text clean-up keeps its old paragraphs, which
  /// can make highlighting and tapping unreliable. Offers once to rebuild them.
  void _offerReprocess(Doc? doc) {
    if (doc == null || doc.kind != DocKind.pdf || doc.textVersion >= PdfCleanup.version) return;
    if (!_offeredReprocess.add(doc.id)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.snack(
        'This PDF was prepared with an older text clean-up. Re-process it for cleaner reading and highlighting.',
        duration: const Duration(seconds: 12),
        action: SnackBarAction(label: 'Re-process', onPressed: () => unawaited(_reprocess(doc, askFirst: false))),
      );
    });
  }

  /// Rebuilds the PDF's text with the current clean-up and reopens it where the
  /// reader was.
  Future<void> _reprocess(Doc doc, {bool askFirst = true}) async {
    if (askFirst) {
      final ok = await confirm(
        context,
        title: 'Re-process this PDF?',
        message: 'The book is read again with the latest text clean-up, which removes headers and footers and '
            'improves highlighting and tapping. Your place is kept.',
        confirmLabel: 'Re-process',
      );
      if (!ok || !mounted) return;
    }
    final ctrl = ref.read(readingProvider.notifier);
    await ctrl.pause(); // stops speaking and stores the exact place
    if (!mounted) return;
    final fresh = await ref.read(servicesProvider).library.getDoc(doc.id) ?? doc;
    if (!mounted) return;
    final updated = await reprocessPdfWithProgress(context, ref, fresh);
    if (!mounted) return;
    if (updated != null) {
      await ctrl.reloadFromStorage();
      if (!mounted) return;
      // Everything prepared for the old text is stale.
      ref.invalidate(pdfSessionProvider(doc.id));
      setState(() => _pageViewKey = UniqueKey());
      context.snack('Text re-processed.');
    }
  }

  Future<void> _onMenu(String v, Doc doc) async {
    switch (v) {
      case 'voices':
        unawaited(context.push('/voices'));
      case 'rules':
        unawaited(context.push('/rules'));
      case 'translation':
        unawaited(context.push('/settings/translation'));
      case 'language':
        await showSourceLanguageSheet(context);
      case 'open':
        final u = Uri.tryParse(doc.sourceUrl ?? '');
        if (u != null) await launchUrl(u, mode: LaunchMode.externalApplication);
      case 'reprocess':
        await _reprocess(doc);
      case 'browse':
        // Opens the site at the next chapter; whatever is saved there joins this book.
        final start = doc.nextUrl ?? doc.sourceUrl!;
        await context.push<BrowserResult>(
          Uri(path: '/browser', queryParameters: {'url': start, 'book': doc.id}).toString(),
        );
        if (mounted) await ref.read(readingProvider.notifier).reloadDocMeta();
      case 'more':
        setState(() => _fetching = true);
        try {
          await ref.read(webImportServiceProvider).appendNext(doc, count: 5);
          await ref.read(readingProvider.notifier).reloadDocMeta();
          if (mounted) context.snack('Chapters added.');
        } on Object catch (e) {
          if (mounted) context.snack('$e');
        } finally {
          if (mounted) setState(() => _fetching = false);
        }
    }
  }
}

/// One of the two views of a PDF: kept while hidden, but not painted or
/// animated.
class _Pane extends StatelessWidget {
  const _Pane({super.key, required this.shown, required this.child});

  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) => Offstage(offstage: !shown, child: TickerMode(enabled: shown, child: child));
}
