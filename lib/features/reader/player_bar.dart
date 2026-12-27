import 'dart:async';

import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/core_providers.dart';
import '../../core/prefs.dart';
import '../../core/util/format.dart';
import '../../data/models/models.dart';
import 'reader_sheets.dart';
import 'reading_controller.dart';

/// Transport controls under the text: where you are in the book, play/pause,
/// skips by sentence and paragraph, speed, sleep timer and the settings sheet.
class PlayerBar extends ConsumerWidget {
  const PlayerBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(readingProvider);
    final ctrl = ref.read(readingProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final speed = ref.pref(Prefs.speed);
    final busy = s.loading || s.translating;
    final preparing = s.preparingAudio;
    final starting = preparing || s.isPlaying;
    final position = _Position.of(s);

    return Material(
      color: scheme.surfaceContainer,
      elevation: 3,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ProgressLine(position: position, status: preparing ? 'Preparing audio…' : null),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () => showListenSheet(context),
                    child: Text(Fmt.speed(speed)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_previous),
                    tooltip: 'Previous paragraph',
                    onPressed: ctrl.previousParagraph,
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_left),
                    iconSize: 32,
                    tooltip: 'Previous sentence',
                    onPressed: ctrl.previousSentence,
                  ),
                  SizedBox(
                    width: 64,
                    height: 64,
                    child: _Delayed(
                      busy: busy,
                      busyChild: const Padding(padding: EdgeInsets.all(18), child: CircularProgressIndicator()),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          IconButton.filled(
                            iconSize: 36,
                            icon: Icon(starting ? Icons.pause : Icons.play_arrow),
                            tooltip: preparing ? 'Preparing audio (tap to cancel)' : (s.isPlaying ? 'Pause' : 'Play'),
                            onPressed: ctrl.toggle,
                          ),
                          // Wanted, but not yet audible.
                          if (preparing) const IgnorePointer(child: CircularProgressIndicator(strokeWidth: 3)),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_right),
                    iconSize: 32,
                    tooltip: 'Next sentence',
                    onPressed: ctrl.nextSentence,
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next),
                    tooltip: 'Next paragraph',
                    onPressed: ctrl.nextParagraph,
                  ),
                  IconButton(
                    icon: Badge(
                      isLabelVisible: s.sleepEnd != null || s.sleepAtChapterEnd,
                      smallSize: 8,
                      child: const Icon(Icons.bedtime_outlined),
                    ),
                    tooltip: 'Sleep timer & settings',
                    onPressed: () => showListenSheet(context),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the reader is in the book, as something a person would say.
///
/// A PDF is described by its page ("Page 12 of 51"), anything else by its
/// chapter ("Chapter 3 of 12"). The figure is how far through the whole book
/// the current sentence is.
final class _Position {
  const _Position({required this.fraction, this.label});

  final double fraction;
  final String? label;

  static const none = _Position(fraction: 0);

  static _Position of(ReadingState s) {
    final index = s.index;
    if (index == null || index.isEmpty) return none;

    final page = _page(s);
    final pages = s.doc?.pageCount ?? 0;
    if (page != null && pages > 0) {
      return _Position(fraction: (page / pages).clamp(0.0, 1.0), label: 'Page $page of $pages');
    }
    return _Position(
      fraction: ReadingProgress.fraction(
        section: s.section,
        sectionCount: s.sectionCount,
        sentence: s.cursor,
        sentenceCount: index.length,
      ),
      label: s.sectionCount > 1 ? 'Chapter ${s.section + 1} of ${s.sectionCount}' : null,
    );
  }

  /// The printed page of the current sentence, counted from 1.
  static int? _page(ReadingState s) {
    final content = s.content;
    final index = s.index;
    if (content == null || index == null || index.isEmpty || s.doc?.kind != DocKind.pdf) return null;
    final page = content.blocks[index.sentences[s.cursor.clamp(0, index.length - 1)].block].page;
    return page == null ? null : page + 1;
  }
}

/// A thin, read-only progress bar with its label. It reports; it is not a
/// control, so nothing about it can be dragged and left doing nothing.
class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.position, this.status});

  final _Position position;

  /// Replaces the position label while something is being waited for.
  final String? status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
      child: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(value: position.fraction, minHeight: 3),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(status ?? position.label ?? '', style: style),
              Text('${(position.fraction * 100).floor()}%', style: style),
            ],
          ),
        ],
      ),
    );
  }
}

/// Shows [busyChild] only once work has taken long enough to be worth saying
/// so; a chapter that is already prepared loads before that.
class _Delayed extends StatefulWidget {
  const _Delayed({required this.busy, required this.busyChild, required this.child});

  final bool busy;
  final Widget busyChild;
  final Widget child;

  @override
  State<_Delayed> createState() => _DelayedState();
}

class _DelayedState extends State<_Delayed> {
  static const _threshold = Duration(milliseconds: 150);
  Timer? _timer;
  bool _show = false;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_Delayed old) {
    super.didUpdateWidget(old);
    if (old.busy != widget.busy) _sync();
  }

  void _sync() {
    _timer?.cancel();
    _show = false;
    if (widget.busy) {
      _timer = Timer(_threshold, () {
        if (mounted) setState(() => _show = true);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.busy && _show ? widget.busyChild : widget.child;
}
