import 'dart:convert';
import 'dart:io';

import 'package:aloud_core/aloud_core.dart';
import 'package:path/path.dart' as p;

import '../../core/prefs.dart';
import '../../data/models/models.dart';
import '../../data/storage/app_paths.dart';
import 'translation_providers.dart';

/// Where providers come from.
abstract interface class TranslationBackends {
  /// The provider id plus any setting that changes its output; never secret.
  Future<String> identityOf(String providerId);

  /// Throws [TranslationException] if the provider is not set up.
  Future<TranslationProvider> create(String providerId);
}

/// A translated chapter and how complete it is.
final class TranslationOutcome {
  const TranslationOutcome({
    required this.section,
    required this.language,
    this.translated = 0,
    this.total = 0,
    this.error,
    this.alreadyInTarget = false,
  });

  /// Paragraphs without a translation keep their original text.
  final ReaderSection section;

  /// The language translated into.
  final String language;
  final int translated;
  final int total;

  /// Why some paragraphs are missing.
  final TranslationException? error;
  final bool alreadyInTarget;

  bool get isPartial => translated < total;
}

final class _Job {
  _Job(this.signature);
  final String signature;
  final waiters = <CancelToken>[];
  late final Future<SectionTranslationResult> result;

  /// Stops only once everyone waiting for it has given up.
  late final token = CancelToken(() => waiters.every((w) => w.isCancelled));
}

/// Translates a whole section, remembering results on disk so a chapter is
/// translated (and paid for) only once.
final class TranslationService {
  TranslationService({
    required this._paths,
    required this._prefs,
    required this._backends,
    required this._identification,
  });

  final AppPaths _paths;
  final Map<String, Object?> Function() _prefs;
  final TranslationBackends _backends;
  final LanguageIdentification _identification;

  /// One job per cache file, so identical requests share a single call.
  final _jobs = <String, _Job>{};
  final _identified = <String, String?>{};
  final _lastIdentified = <String, String>{};
  int _writes = 0;

  String get providerId => Prefs.translateProvider.read(_prefs());
  String get targetLanguage => Prefs.translateTarget.read(_prefs());

  // ── Source language ────────────────────────────────────────────────────

  /// Only EPUB and web pages declare a language; for the rest the stored value
  /// is a guess from the writing system.
  static String? _metadata(Doc doc) =>
      doc.kind == DocKind.epub || doc.kind == DocKind.web ? doc.language : null;

  /// The language [section] is written in, for choosing a voice.
  Future<String?> languageOf(Doc doc, ReaderSection section) async {
    final known = Languages.normalize(doc.sourceLanguage) ?? Languages.normalize(_metadata(doc));
    if (known != null) return known;
    // Already identified once in this book: don't delay a jump to ask again.
    final inBook = _lastIdentified[doc.id];
    if (inBook != null) return inBook;
    try {
      return await _identify(doc, section) ?? Languages.normalize(doc.language);
    } on Object {
      // Identification only refines the voice; it must never stop a chapter
      // from opening.
      return Languages.normalize(doc.language);
    }
  }

  /// Identifies once per chapter. A chapter too short or too unclear to judge
  /// takes the language last identified in the same book.
  Future<String?> _identify(Doc doc, ReaderSection section) async {
    final sample = StringBuffer();
    for (final block in section.blocks) {
      if (!block.isSpeakable || block.kind == BlockKind.sceneBreak) continue;
      sample.writeln(block.text);
      if (sample.length >= 1500) break;
    }
    final text = sample.toString();
    final key = '${doc.id}/${Hashing.hex64(text)}';
    if (!_identified.containsKey(key)) {
      _identified[key] = LanguageResolution.isLongEnough(text)
          ? LanguageResolution.confident(await _identification.candidates(text))
          : null;
    }
    final found = _identified[key];
    if (found != null) _lastIdentified[doc.id] = found;
    return found ?? _lastIdentified[doc.id];
  }

  // ── Translation ────────────────────────────────────────────────────────

  File _cacheFile(String docId, int section, String provider, String to) =>
      File(p.join(_paths.translationsDir(docId).path, '${to}_${provider}_$section.json'));

  /// Returns [section] translated. Images and scene breaks are left alone.
  ///
  /// If only part could be translated, the rest keeps its original text, the
  /// outcome says why, and the next call asks only for what is missing. Throws
  /// [TranslationException] when nothing could be translated.
  Future<TranslationOutcome> translate(
    Doc doc,
    int sectionIndex,
    ReaderSection section, {
    void Function(double fraction)? onProgress,
    CancelToken? cancel,
  }) async {
    final to = Languages.normalize(targetLanguage);
    if (to == null) {
      throw const TranslationException('Choose a language to translate into.', kind: TranslationFailure.unsupportedLanguage);
    }
    final provider = providerId;
    final speakable = [
      for (var i = 0; i < section.blocks.length; i++)
        if (section.blocks[i].isSpeakable && section.blocks[i].kind != BlockKind.sceneBreak) i,
    ];
    final texts = [for (final i in speakable) section.blocks[i].text];
    if (texts.isEmpty) return TranslationOutcome(section: section, language: to);

    final choice = Languages.normalize(doc.sourceLanguage);
    final metadata = Languages.normalize(_metadata(doc));
    String? identified;
    TranslationException? identificationFailure;
    if (choice == null && metadata == null) {
      try {
        identified = await _identify(doc, section);
      } on TranslationException catch (e) {
        identificationFailure = e; // A cloud provider may manage without.
      }
    }
    final from = LanguageResolution.forTranslation(
      userChoice: choice,
      metadata: metadata,
      identified: identified,
      scriptGuess: doc.language,
    );
    if (from == to) {
      return TranslationOutcome(section: section, language: to, alreadyInTarget: true);
    }

    final identity = await _backends.identityOf(provider);
    final file = _cacheFile(doc.id, sectionIndex, provider, to);
    final signature = '${TranslationCacheEntry.fingerprintOf(texts)}|$from|$identity';
    final waiter = cancel ?? CancelToken();

    var job = _jobs[file.path];
    while (job != null && (job.signature != signature || job.token.isCancelled)) {
      // Let the older request finish its current batch and store it first.
      await job.result.then<void>((_) {}, onError: (Object _) {});
      job = _jobs[file.path];
    }
    if (job == null) {
      final started = job = _Job(signature)..waiters.add(waiter);
      _jobs[file.path] = started;
      started.result = _run(
        file: file,
        doc: doc,
        texts: texts,
        from: from,
        to: to,
        provider: provider,
        identity: identity,
        cancel: started.token,
        identificationFailure: identificationFailure,
        onProgress: onProgress,
      ).whenComplete(() {
        _jobs.remove(file.path);
      });
    } else {
      job.waiters.add(waiter);
    }

    final result = await job.result;
    final error = result.error;
    if (result.done == 0 && error != null) throw error;

    final blocks = [...section.blocks];
    for (var k = 0; k < speakable.length; k++) {
      final translated = result.texts[k];
      if (translated != null) blocks[speakable[k]] = blocks[speakable[k]].withText(translated);
    }
    return TranslationOutcome(
      section: ReaderSection(title: section.title, blocks: blocks),
      language: to,
      translated: result.done,
      total: texts.length,
      error: error,
    );
  }

  Future<SectionTranslationResult> _run({
    required File file,
    required Doc doc,
    required List<String> texts,
    required String? from,
    required String to,
    required String provider,
    required String identity,
    required CancelToken cancel,
    required TranslationException? identificationFailure,
    required void Function(double)? onProgress,
  }) async {
    final fromKey = from ?? 'auto';
    TranslationCacheEntry entry(List<String?> results) => TranslationCacheEntry(
          fingerprint: TranslationCacheEntry.fingerprintOf(texts),
          from: fromKey,
          to: to,
          provider: identity,
          texts: results,
        );

    final known = await _read(file, doc, texts, fromKey, to, identity, entry);
    if (known != null && known.every((t) => t != null)) return SectionTranslationResult(known);
    final nothing = known ?? List<String?>.filled(texts.length, null);

    final TranslationProvider impl;
    try {
      impl = await _backends.create(provider);
    } on TranslationException catch (e) {
      return SectionTranslationResult(nothing, e);
    }
    final source = from != null && impl.supports(from) ? from : null;
    if (!impl.supports(to) || (source == null && !impl.detectsSource)) {
      return SectionTranslationResult(
        nothing,
        from == null
            ? identificationFailure ??
                const TranslationException(
                  'Could not tell which language this is. Choose it under ⋮ → Source language.',
                  kind: TranslationFailure.unknownSource,
                )
            : TranslationException(
                '${impl.label} cannot translate ${Languages.nameOf(from)} into ${Languages.nameOf(to)}.',
                kind: TranslationFailure.unsupportedLanguage,
              ),
      );
    }

    return SectionTranslator.run(
      source: texts,
      known: known,
      maxTexts: impl.maxTexts,
      maxChars: impl.maxChars,
      cancel: cancel,
      onProgress: onProgress,
      onBatch: (results) => _write(file, entry(results)),
      translate: (batch) async {
        try {
          return await impl.translate(batch, from: source, to: to, cancel: cancel);
        } on TranslationException {
          rethrow;
        } on Object {
          // e.g. a response shaped differently from what the adapter expects.
          throw TranslationException(
            '${impl.label} sent an unexpected answer.',
            kind: TranslationFailure.badResponse,
          );
        }
      },
    );
  }

  /// Cached paragraphs that still apply, or null.
  Future<List<String?>?> _read(
    File file,
    Doc doc,
    List<String> texts,
    String from,
    String to,
    String identity,
    TranslationCacheEntry Function(List<String?>) entry,
  ) async {
    final String raw;
    try {
      if (!await file.exists()) return null;
      raw = await file.readAsString();
    } on IOException {
      return null;
    } on FormatException {
      return null;
    }
    final stored = TranslationCacheEntry.decode(raw);
    if (stored != null) {
      return stored.matches(source: texts, from: from, to: to, provider: identity) ? stored.texts : null;
    }
    final legacy = _legacy(raw, doc, texts);
    if (legacy != null) await _write(file, entry(legacy));
    return legacy;
  }

  /// Versions up to 0.3.0 stored a bare list. It is reused, so nobody pays
  /// twice, only where it can be trusted: the text of a non-PDF book never
  /// changes, and no paragraph may still be in the original language (those
  /// were cached failures).
  List<String?>? _legacy(String raw, Doc doc, List<String> texts) {
    if (doc.kind == DocKind.pdf || doc.sourceLanguage != null) return null;
    try {
      final list = (jsonDecode(raw) as List<Object?>).cast<String>().toList();
      if (list.length != texts.length) return null;
      for (var i = 0; i < list.length; i++) {
        if (texts[i].length > 20 && list[i] == texts[i]) return null;
      }
      return list;
    } on Object {
      return null;
    }
  }

  /// Atomic: a crash leaves the old file or the new one, never half of one.
  /// A failed write only costs the cache, not the translation in hand.
  Future<void> _write(File file, TranslationCacheEntry entry) async {
    final tmp = File('${file.path}.${_writes++}.tmp');
    try {
      await file.parent.create(recursive: true);
      await tmp.writeAsString(entry.encode(), flush: true);
      await tmp.rename(file.path);
    } on IOException {
      try {
        await tmp.delete();
      } on IOException {
        // Never created.
      }
    }
  }
}
