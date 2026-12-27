import 'dart:async';
import 'dart:math';

import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/core_providers.dart';
import '../../app/services.dart';
import '../../core/prefs.dart';
import '../../core/util/ids.dart';
import '../../data/models/models.dart';
import '../listen/audio_handler.dart';
import '../listen/backend_factory.dart';
import '../listen/engines/speech_backend.dart';
import '../listen/narrator.dart';
import '../web_import/web_import_service.dart';

const _keep = Object();

/// Everything the reader and player UI need to know.
final class ReadingState {
  const ReadingState({
    this.doc,
    this.toc = const [],
    this.section = 0,
    this.content,
    this.index,
    this.cursor = 0,
    this.status = NarratorStatus.idle,
    this.loading = false,
    this.error,
    this.notice,
    this.translated = false,
    this.translating = false,
    this.translateProgress,
    this.chooseLanguage = false,
    this.preparingAudio = false,
    this.sleepEnd,
    this.sleepAtChapterEnd = false,
    this.prepareProgress,
  });

  final Doc? doc;
  final List<String> toc;
  final int section;
  final ReaderSection? content;
  final SectionIndex? index;

  /// Flat sentence index within [content] currently read/highlighted.
  final int cursor;
  final NarratorStatus status;
  final bool loading;

  /// Last playback error (shown once, then cleared).
  final String? error;

  /// Informational message to show once (snackbar).
  final String? notice;
  final bool translated;
  final bool translating;

  /// 0‥1 once the first batch is back; null while preparing.
  final double? translateProgress;

  /// The last [notice] asks the user to say what language the text is in.
  final bool chooseLanguage;

  /// Playback was asked for but nothing can be heard yet.
  final bool preparingAudio;
  final DateTime? sleepEnd;
  final bool sleepAtChapterEnd;

  /// 0‥1 while the chapter's audio is being prepared for offline use.
  final double? prepareProgress;

  bool get isPlaying => status == NarratorStatus.playing;
  bool get hasDoc => doc != null;
  int get sectionCount => max(toc.length, doc?.sectionCount ?? 0);

  /// Block containing the cursor (for scrolling/highlighting).
  int? get cursorBlock {
    final i = index;
    if (i == null || i.isEmpty) return null;
    return i.sentences[cursor.clamp(0, i.length - 1)].block;
  }

  String get sectionTitle {
    if (section >= 0 && section < toc.length && toc[section].isNotEmpty) return toc[section];
    return content?.title ?? '';
  }

  ReadingState copyWith({
    Doc? doc,
    List<String>? toc,
    int? section,
    ReaderSection? content,
    SectionIndex? index,
    int? cursor,
    NarratorStatus? status,
    bool? loading,
    Object? error = _keep,
    Object? notice = _keep,
    bool? translated,
    bool? translating,
    Object? translateProgress = _keep,
    bool? chooseLanguage,
    bool? preparingAudio,
    Object? sleepEnd = _keep,
    bool? sleepAtChapterEnd,
    Object? prepareProgress = _keep,
  }) =>
      ReadingState(
        doc: doc ?? this.doc,
        toc: toc ?? this.toc,
        section: section ?? this.section,
        content: content ?? this.content,
        index: index ?? this.index,
        cursor: cursor ?? this.cursor,
        status: status ?? this.status,
        loading: loading ?? this.loading,
        error: identical(error, _keep) ? this.error : error as String?,
        notice: identical(notice, _keep) ? this.notice : notice as String?,
        translated: translated ?? this.translated,
        translating: translating ?? this.translating,
        translateProgress:
            identical(translateProgress, _keep) ? this.translateProgress : translateProgress as double?,
        chooseLanguage: chooseLanguage ?? this.chooseLanguage,
        preparingAudio: preparingAudio ?? this.preparingAudio,
        sleepEnd: identical(sleepEnd, _keep) ? this.sleepEnd : sleepEnd as DateTime?,
        sleepAtChapterEnd: sleepAtChapterEnd ?? this.sleepAtChapterEnd,
        prepareProgress: identical(prepareProgress, _keep) ? this.prepareProgress : prepareProgress as double?,
      );
}

final readingProvider = NotifierProvider<ReadingController, ReadingState>(ReadingController.new);

/// Index of the word the device voice is on, within the sentence at
/// [ReadingState.cursor]; null whenever no word is known (every neural
/// engine, or between sentences).
///
/// Kept apart from [ReadingState] on purpose: it changes several times a
/// second, and only the widgets that draw the word should rebuild for it.
final wordCursorProvider = NotifierProvider<WordCursor, int?>(WordCursor.new);

class WordCursor extends Notifier<int?> {
  @override
  int? build() => null;

  void set(int? word) => state = word;
}

/// Owns the open document and its [Narrator].
///
/// It is app-scoped on purpose: playback continues when the reader screen is
/// closed, and the library shows a mini-player bound to the same state.
class ReadingController extends Notifier<ReadingState> {
  late final Narrator _narrator;
  late final BackendFactory _factory;
  late final AloudAudioHandler _handler;
  StreamSubscription<NarratorEvent>? _sub;
  Timer? _sleepTimer;
  final _saver = Debouncer(const Duration(milliseconds: 900));

  RuleEngine _engine = RuleEngine.empty();
  String? _language;
  SectionIndex? _originalIndex;
  int _openToken = 0;

  /// Every section load gets a number; only the newest may change the state.
  int _loadToken = 0;
  int _targetSection = 0;
  CancelToken? _translating;

  /// Bumped by play and pause, so a slow start cannot override a later pause.
  int _playIntent = 0;

  /// Only the latest chosen sentence is spoken.
  int _seek = 0;

  /// Sound has been heard since playback started.
  bool _heard = false;
  Timer? _preparingTimer;

  /// Whether the section on screen holds translated text.
  bool _contentTranslated = false;
  String? _openingId;
  bool _wantAutoplay = false;

  AppServices get _s => ref.read(servicesProvider);
  Map<String, Object?> get _prefs => ref.read(settingsProvider);

  @override
  ReadingState build() {
    _factory = ref.read(backendFactoryProvider);
    _handler = _s.audioHandler;
    _narrator = Narrator(
      backend: () => _factory.current,
      rules: () => _engine,
      voice: () => VoiceResolver.resolve(_prefs, language: _language),
      settings: () => NarratorSettings(
        speed: Prefs.speed.read(_prefs),
        paragraphPauseMs: Prefs.paragraphPauseMs.read(_prefs),
        sentencePauseMs: Prefs.sentencePauseMs.read(_prefs),
        prefetch: Prefs.prefetch.read(_prefs),
      ),
    );
    _sub = _narrator.events.listen(_onEvent);

    _handler
      ..onPlay = play
      ..onPause = pause
      ..onNext = nextParagraph
      ..onPrevious = previousParagraph
      ..onStop = close;

    ref.listen(rulesListProvider, (_, _) => _rebuildEngine());
    ref.listen(settingsProvider, (prev, next) => _onSettingsChanged(prev ?? next, next));
    ref.listen(fallbackNoticeProvider, (_, reason) {
      if (reason == null) return;
      state = state.copyWith(notice: 'Using the device voice for now ($reason)');
      ref.read(fallbackNoticeProvider.notifier).clear();
    });
    ref.onDispose(() {
      _supersede();
      _preparingTimer?.cancel();
      _sleepTimer?.cancel();
      _saver.dispose();
      _sub?.cancel();
      _handler
        ..onPlay = null
        ..onPause = null
        ..onNext = null
        ..onPrevious = null
        ..onStop = null;
      _handler.publish(title: '', subtitle: '', playing: false, active: false);
      unawaited(_narrator.dispose());
    });
    return const ReadingState();
  }

  // ── Settings reactions ─────────────────────────────────────────────────

  void _onSettingsChanged(Map<String, Object?> prev, Map<String, Object?> next) {
    if (Prefs.speed.read(prev) != Prefs.speed.read(next)) unawaited(_narrator.speedChanged());

    final normalizerChanged = [Prefs.normalizeText, Prefs.expandAbbreviations, Prefs.spellAcronyms]
        .any((p) => p.read(prev) != p.read(next));
    if (normalizerChanged) _rebuildEngine();

    String sig(Map<String, Object?> m) => [
          Prefs.engine, Prefs.edgeVoice, Prefs.systemVoice, Prefs.sherpaVoice, Prefs.pcVoice,
          Prefs.pcUrl, Prefs.fallbackToSystem, Prefs.sherpaThreads,
        ].map((p) => '${p.read(m)}').join('|');
    if (sig(prev) != sig(next) && state.hasDoc) unawaited(_restartCurrentSentence());

    final translationChanged = [Prefs.translateProvider, Prefs.translateTarget].any((p) => p.read(prev) != p.read(next));
    // The settings map has not been replaced yet, so reload after this call.
    if (translationChanged && state.translated && state.hasDoc) {
      unawaited(Future<void>.microtask(() => _loadSection(_currentTarget, keepPlace: true)));
    }
  }

  Future<void> _restartCurrentSentence() async {
    final wasPlaying = state.isPlaying;
    await _factory.prepare();
    if (wasPlaying) await _narrator.jumpTo(state.cursor);
  }

  void _rebuildEngine() {
    final rules = ref.read(rulesListProvider).value ?? const <SpeechRule>[];
    _engine = RuleEngine(
      rules,
      normalizer: NormalizerOptions(
        language: _language ?? 'en',
        expandAbbreviations: Prefs.expandAbbreviations.read(_prefs),
        spellAcronyms: Prefs.spellAcronyms.read(_prefs),
      ),
      normalize: Prefs.normalizeText.read(_prefs),
    );
  }

  // ── Opening ────────────────────────────────────────────────────────────

  /// Opens [docId], resuming where the reader left off.
  Future<void> open(String docId, {bool autoplay = false}) async {
    // The library and the reader screen both call this; the second call must
    // not cancel the first (and must not lose its "start playing" intent).
    if (_openingId == docId) {
      if (autoplay) {
        if (state.content != null && !state.loading) {
          if (!state.isPlaying) await play();
        } else {
          _wantAutoplay = true;
        }
      }
      return;
    }
    _openingId = docId;
    _wantAutoplay = autoplay;
    final token = ++_openToken;
    _supersede();
    await _closeCurrent();
    if (token != _openToken) return;
    state = const ReadingState(loading: true);

    final doc = await _s.library.getDoc(docId);
    // A newer call owns the state now; leave it alone.
    if (token != _openToken) return;
    if (doc == null) {
      _openingId = null;
      state = const ReadingState();
      return;
    }
    if (!doc.kind.isSpeakable) {
      state = ReadingState(doc: doc);
      await _s.library.touch(docId);
      return;
    }
    await ref.read(rulesListProvider.future);
    final toc = await _s.content.readToc(docId);
    if (token != _openToken) return;
    await _s.library.touch(docId);

    _language = doc.sourceLanguage ?? doc.language;
    _rebuildEngine();
    state = ReadingState(doc: doc, toc: toc, loading: true);
    final pos = doc.completed ? ReadingPosition.start : doc.position;
    await _loadSection(min(pos.section, max(0, (toc.isEmpty ? doc.sectionCount : toc.length) - 1)),
        sentence: pos.sentence);
  }

  /// Reloads the open book from storage, at the position stored with it.
  ///
  /// Used after the book's text was rebuilt: the stored position was already
  /// carried over to the new text, and saving the old in-memory one on the way
  /// out would undo that.
  Future<void> reloadFromStorage() async {
    final id = state.doc?.id;
    if (id == null) return;
    _openToken++;
    _openingId = null;
    _supersede();
    _saver.flush(() {});
    _playIntent++;
    _heard = false;
    _preparingTimer?.cancel();
    _sleepTimer?.cancel();
    await _narrator.stop();
    _originalIndex = null;
    _contentTranslated = false;
    ref.read(wordCursorProvider.notifier).set(null);
    state = const ReadingState(loading: true);
    await open(id);
  }

  Future<void> _closeCurrent() async {
    _saver.flush(() {});
    if (state.hasDoc && state.index != null) await _savePosition();
    _sleepTimer?.cancel();
    await _narrator.stop();
    _originalIndex = null;
    _contentTranslated = false;
  }

  Future<void> close() async {
    final token = ++_openToken;
    _openingId = null;
    _wantAutoplay = false;
    _supersede();
    _playIntent++;
    _heard = false;
    _preparingTimer?.cancel();
    await _closeCurrent();
    if (token != _openToken) return;
    state = const ReadingState();
    _handler.publish(title: '', subtitle: '', playing: false, active: false);
  }

  // ── Sections ───────────────────────────────────────────────────────────

  Future<void> goToSection(int i, {bool play = false}) async {
    if (i < 0 || i >= state.sectionCount || !state.hasDoc) return;
    final wasPlaying = state.isPlaying;
    await _loadSection(i, play: play || wasPlaying);
  }

  /// Makes every load in progress stale and stops its translation.
  int _supersede() {
    _translating?.cancel();
    _translating = null;
    return ++_loadToken;
  }

  /// The section being shown, or about to be.
  int get _currentTarget => state.loading ? _targetSection : state.section;

  /// Loads section [i]. With [keepPlace], a reload of the section on screen
  /// continues from wherever the reader is once the new text is ready.
  Future<void> _loadSection(
    int i, {
    int sentence = 0,
    bool play = false,
    bool keepPlace = false,
  }) async {
    final doc = state.doc;
    if (doc == null) return;
    final load = _supersede();
    bool stale() => !ref.mounted || load != _loadToken;
    _targetSection = i;
    if (play) _wantAutoplay = true;
    state = state.copyWith(loading: true, translating: false, translateProgress: null, chooseLanguage: false);

    try {
      final original = await _s.content.readSection(doc.id, i);
      if (stale()) return;
      final translator = ref.read(translationServiceProvider);
      var shown = original;
      var translated = state.translated;
      String? language;

      if (translated) {
        final cancel = _translating = CancelToken();
        state = state.copyWith(translating: true);
        try {
          final outcome = await translator.translate(
            doc,
            i,
            original,
            cancel: cancel,
            onProgress: (f) {
              if (!stale()) state = state.copyWith(translateProgress: f);
            },
          );
          if (stale()) return;
          shown = outcome.section;
          language = outcome.language;
          if (outcome.alreadyInTarget) {
            state = state.copyWith(notice: 'This chapter is already in ${Languages.nameOf(outcome.language)}.');
          } else if (outcome.isPartial) {
            state = state.copyWith(
              notice: 'Translated ${outcome.translated} of ${outcome.total} paragraphs. ${outcome.error?.message ?? ''} '
                  'Turn translation off and on to retry the rest.',
            );
          }
        } on TranslationException catch (e) {
          if (stale()) return;
          translated = false;
          state = state.copyWith(notice: e.message, chooseLanguage: e.kind == TranslationFailure.unknownSource);
        }
        state = state.copyWith(translating: false, translateProgress: null);
      }

      language ??= await translator.languageOf(doc, original);
      if (stale()) return;

      // Nothing to replace (cancelled or failed translation): don't interrupt
      // the sentence being spoken.
      if (keepPlace &&
          i == state.section &&
          state.content != null &&
          !_contentTranslated &&
          identical(shown, original) &&
          language == _language) {
        state = state.copyWith(loading: false, translated: translated);
        if (_wantAutoplay && !state.isPlaying) await this.play();
        _wantAutoplay = false;
        return;
      }

      final index = SectionIndex.build(shown);
      final originalIndex = identical(shown, original) ? index : SectionIndex.build(original);

      // Read the place now, not when the request was made: playback has
      // moved on while we were translating.
      final block = keepPlace && i == state.section ? state.cursorBlock : null;
      var start = sentence;
      if (block != null) {
        start = index.firstSentenceAtOrAfterBlock(block) ?? 0;
      } else if (translated && originalIndex.length > sentence) {
        // Positions saved against the untranslated text map through its blocks.
        start = index.firstSentenceAtOrAfterBlock(originalIndex.sentences[sentence].block) ?? 0;
      }
      start = index.isEmpty ? 0 : start.clamp(0, index.length - 1);

      final resume = state.isPlaying;
      _language = language;
      _rebuildEngine();
      _originalIndex = originalIndex;
      _contentTranslated = !identical(shown, original);
      state = state.copyWith(section: i, content: shown, index: index, cursor: start, translated: translated);
      // `loading` stays true until the narrator has the new section, so the
      // media notification is never dropped between chapters.
      await _narrator.load(shown, index, startAt: start);
      if (stale()) return;
      state = state.copyWith(loading: false);
      _publishMedia();
      final autoplay = _wantAutoplay || resume;
      _wantAutoplay = false;
      if (autoplay) await this.play();
    } on Object catch (e) {
      if (stale()) return;
      _wantAutoplay = false;
      state = state.copyWith(
        loading: false,
        translating: false,
        translateProgress: null,
        translated: _contentTranslated,
        notice: 'Could not open this chapter: $e',
      );
    }
  }

  // ── Transport ──────────────────────────────────────────────────────────

  Future<void> play() async {
    // Pressed while a chapter is loading: start it when it is ready.
    if (state.loading) _wantAutoplay = true;
    if (state.index == null) return;
    final intent = ++_playIntent;
    state = state.copyWith(error: null);
    // Say what is happening at once: nothing is audible yet.
    if (!state.isPlaying) _setPreparing(true);
    try {
      await _factory.prepare();
      if (intent != _playIntent) return; // Paused meanwhile.
      await _narrator.play();
    } finally {
      if (intent == _playIntent && _narrator.status != NarratorStatus.playing) _setPreparing(false);
    }
  }

  Future<void> pause() async {
    _playIntent++;
    _wantAutoplay = false;
    _heard = false;
    _setPreparing(false);
    await _narrator.pause();
    await _savePosition();
  }

  Future<void> toggle() => state.isPlaying || state.preparingAudio ? pause() : play();

  Future<void> seekToSentence(int i, {bool play = false}) async {
    final index = state.index;
    if (index == null || index.isEmpty) return;
    if (state.loading && _targetSection != state.section) {
      // The reader chose a place here while another chapter was loading.
      _supersede();
      _wantAutoplay = false;
      state = state.copyWith(loading: false, translating: false, translateProgress: null);
    }
    final seek = ++_seek;
    final load = _loadToken;
    // Mark the sentence at once; building an engine can take a moment.
    ref.read(wordCursorProvider.notifier).set(null);
    state = state.copyWith(cursor: i.clamp(0, index.length - 1));
    await _factory.prepare();
    if (seek != _seek || load != _loadToken) return;
    await _narrator.jumpTo(i);
    if (play && seek == _seek && !state.isPlaying) await this.play();
  }

  /// Tap-to-read: start speaking from the sentence containing [offset] in [block].
  Future<void> playFromBlock(int block, {int offset = 0}) async {
    final i = state.index?.sentenceAt(block, offset);
    if (i == null) return;
    await seekToSentence(i, play: true);
  }

  /// Opens [section] and reads from [sentence] — used when a tap on a PDF
  /// page lands in a different chapter than the one loaded.
  Future<void> readFrom(int section, int sentence) async {
    if (!state.hasDoc || section < 0 || section >= state.sectionCount) return;
    if (section == state.section) return seekToSentence(sentence, play: true);
    await _loadSection(section, sentence: sentence, play: true);
  }

  Future<void> nextSentence() => _narrator.nextSentence();
  Future<void> previousSentence() => _narrator.previousSentence();
  Future<void> nextParagraph() => _narrator.nextParagraph();
  Future<void> previousParagraph() => _narrator.previousParagraph();

  Future<void> setSpeed(double speed) => ref.read(settingsProvider.notifier).set(Prefs.speed, speed.clamp(0.5, 3.0));

  // ── Offline preparation ───────────────────────────────────────────────

  bool _cancelPrepare = false;

  /// Synthesises every sentence of the current chapter into the audio cache
  /// so it can be heard later without a network (or without waiting for the
  /// neural voice). Safe to run while listening.
  Future<void> prepareChapterOffline() async {
    if (state.index == null || state.prepareProgress != null) return;
    final engine = VoiceResolver.engineOf(_prefs);
    if (engine == EngineKind.system) {
      state = state.copyWith(notice: 'The device voice speaks instantly; there is nothing to prepare.');
      return;
    }
    await _factory.prepare();
    final items = _narrator.itemsFrom(0, count: 1 << 20);
    if (items.isEmpty) return;
    _cancelPrepare = false;
    // Moving to another chapter keeps preparing; closing the book stops it.
    final book = _openToken;
    bool abandoned() => _cancelPrepare || book != _openToken;
    state = state.copyWith(prepareProgress: 0);
    try {
      await _factory.current.renderAhead(
        items,
        isCancelled: abandoned,
        onProgress: (done) {
          if (book == _openToken) state = state.copyWith(prepareProgress: done / items.length);
        },
      );
      if (!abandoned()) state = state.copyWith(notice: 'Chapter ready for offline listening.');
    } on SpeechException catch (e) {
      if (book == _openToken) state = state.copyWith(notice: 'Preparation stopped: ${e.message}');
    } finally {
      if (book == _openToken) state = state.copyWith(prepareProgress: null);
    }
  }

  void cancelPrepare() => _cancelPrepare = true;

  // ── Sleep timer ────────────────────────────────────────────────────────

  void setSleepTimer(Duration? d) {
    _sleepTimer?.cancel();
    if (d == null) {
      state = state.copyWith(sleepEnd: null, sleepAtChapterEnd: false);
      return;
    }
    state = state.copyWith(sleepEnd: DateTime.now().add(d), sleepAtChapterEnd: false);
    _sleepTimer = Timer(d, () async {
      state = state.copyWith(sleepEnd: null, notice: 'Sleep timer finished — paused.');
      await pause();
    });
  }

  void setSleepAtChapterEnd(bool on) {
    _sleepTimer?.cancel();
    state = state.copyWith(sleepAtChapterEnd: on, sleepEnd: null);
  }

  // ── Translation ────────────────────────────────────────────────────────

  Future<void> setTranslated(bool on) async {
    if (on == state.translated || !state.hasDoc) return;
    final section = _currentTarget;
    state = state.copyWith(translated: on);
    await _loadSection(section, keepPlace: true);
  }

  Future<void> cancelTranslation() => setTranslated(false);

  /// Records what language the open document is written in (null: automatic)
  /// and applies it.
  Future<void> setSourceLanguage(String? code) async {
    final doc = state.doc;
    if (doc == null) return;
    // Choosing a language after "which language is this?" means: translate it.
    final wanted = state.translated || (state.chooseLanguage && code != null);
    final updated = await _s.library.updateDoc(doc.id, (d) => d.copyWith(sourceLanguage: code));
    if (updated == null || state.doc?.id != doc.id) return;
    state = state.copyWith(doc: updated, translated: wanted);
    await _loadSection(_currentTarget, keepPlace: true);
  }

  // ── Events ─────────────────────────────────────────────────────────────

  void _onEvent(NarratorEvent e) {
    switch (e) {
      case CursorEvent(:final index):
        ref.read(wordCursorProvider.notifier).set(null);
        state = state.copyWith(cursor: index);
        _saver.run(() => unawaited(_savePosition()));
      case AudioEvent(:final phase):
        _onAudio(phase);
      case WordEvent(:final sentence, :final word):
        if (sentence == state.cursor) ref.read(wordCursorProvider.notifier).set(word);
      case StatusEvent(:final status):
        state = state.copyWith(status: status);
        _publishMedia();
        if (status != NarratorStatus.playing) _saver.flush(() => unawaited(_savePosition()));
      case SectionEndEvent(:final flow):
        unawaited(_onSectionEnd(flow));
      case ErrorEvent(:final message):
        state = state.copyWith(error: message);
    }
  }

  void _onAudio(AudioPhase phase) {
    switch (phase) {
      case AudioPhase.audible:
        _heard = true;
        _setPreparing(false);
      case AudioPhase.silent:
        _heard = false;
        _setPreparing(false);
      case AudioPhase.preparing:
        _preparingTimer?.cancel();
        // Between sentences, a gap too short to notice is not worth showing.
        if (_heard) {
          _preparingTimer = Timer(const Duration(milliseconds: 250), () => _setPreparing(true));
        } else {
          _setPreparing(true);
        }
    }
  }

  void _setPreparing(bool value) {
    _preparingTimer?.cancel();
    if (!ref.mounted || state.preparingAudio == value) return;
    state = state.copyWith(preparingAudio: value);
    _publishMedia();
  }

  Future<void> _onSectionEnd(FlowDirective flow) async {
    final doc = state.doc;
    if (doc == null) return;
    if (state.sleepAtChapterEnd) {
      state = state.copyWith(sleepAtChapterEnd: false, notice: 'Sleep timer: chapter finished.');
      final hasNext = state.section + 1 < state.sectionCount;
      if (hasNext) await _loadSection(state.section + 1);
      return;
    }
    final advance = flow == FlowDirective.nextDocument || Prefs.autoNextSection.read(_prefs);
    if (!advance) return;
    await _advance();
  }

  Future<void> _advance() async {
    final doc = state.doc;
    if (doc == null) return;
    final count = state.sectionCount;
    if (state.section + 1 < count) {
      await _loadSection(state.section + 1, play: true);
      return;
    }

    // Last chapter. Web novels may have more online.
    if (doc.kind == DocKind.web && doc.nextUrl != null) {
      try {
        final updated = await ref.read(webImportServiceProvider).appendNext(doc);
        if (updated != null && updated.sectionCount > count) {
          final toc = await _s.content.readToc(doc.id);
          state = state.copyWith(doc: updated, toc: toc);
          await _loadSection(count, play: true);
          return;
        }
      } on Object catch (e) {
        state = state.copyWith(notice: 'Could not fetch the next chapter: $e');
      }
    }

    // Finished the document.
    await _s.library.savePosition(
      doc.id,
      position: ReadingPosition(section: max(0, count - 1), sentence: max(0, (state.index?.length ?? 1) - 1)),
      progress: 1,
      completed: true,
    );
    if (Prefs.autoNextDocument.read(_prefs)) {
      final next = await _s.library.nextAfter(doc);
      if (next != null) {
        await open(next.id, autoplay: true);
        return;
      }
    }
    state = state.copyWith(notice: 'Finished “${doc.title}”.');
  }

  // ── Persistence & media session ────────────────────────────────────────

  int _originalCursor() {
    final idx = state.index;
    if (idx == null || idx.isEmpty) return 0;
    if (!state.translated) return state.cursor;
    final block = idx.sentences[state.cursor.clamp(0, idx.length - 1)].block;
    return _originalIndex?.firstSentenceAtOrAfterBlock(block) ?? 0;
  }

  Future<void> _savePosition() async {
    final doc = state.doc;
    final idx = state.index;
    if (doc == null || idx == null || !doc.kind.isSpeakable) return;
    final fraction = ReadingProgress.fraction(
      section: state.section,
      sectionCount: state.sectionCount,
      sentence: _originalCursor(),
      sentenceCount: _originalIndex?.length ?? idx.length,
    );
    await _s.library.savePosition(
      doc.id,
      position: ReadingPosition(section: state.section, sentence: _originalCursor()),
      progress: fraction,
    );
  }

  void _publishMedia() {
    final doc = state.doc;
    _handler.publish(
      title: doc?.title ?? '',
      subtitle: state.sectionTitle,
      playing: state.isPlaying,
      buffering: state.preparingAudio,
      active: doc != null && (state.status != NarratorStatus.idle || state.loading || state.preparingAudio),
    );
  }

  /// Re-reads the document record and chapter list (after chapters were added).
  Future<void> reloadDocMeta() async {
    final id = state.doc?.id;
    if (id == null) return;
    final doc = await _s.library.getDoc(id);
    final toc = await _s.content.readToc(id);
    if (doc != null) state = state.copyWith(doc: doc, toc: toc);
  }

  void clearNotice() => state = state.copyWith(notice: null);
  void clearError() => state = state.copyWith(error: null);
}
