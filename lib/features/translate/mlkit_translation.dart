import 'package:aloud_core/aloud_core.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'translation_providers.dart';

/// Turns native failures into [TranslationException]s.
Future<T> _native<T>(Future<T> Function() call) async {
  try {
    return await call();
  } on MissingPluginException {
    // A build defect, not something the user can fix; say so plainly.
    throw const TranslationException(
      'On-device translation did not load in this build of Aloud. Please report this.',
      kind: TranslationFailure.unavailable,
    );
  } on PlatformException catch (e) {
    final text = '${e.code} ${e.message}'.toLowerCase();
    if (text.contains('space') || text.contains('storage')) {
      throw const TranslationException(
        'Not enough free space for the language model. Free some space and try again.',
        kind: TranslationFailure.storage,
      );
    }
    if (RegExp('network|internet|unavailable|connect|download').hasMatch(text)) {
      throw const TranslationException(
        'Could not download the language model. Check your connection and try again.',
        kind: TranslationFailure.network,
      );
    }
    throw TranslationException('On-device translation failed (${e.message ?? e.code}).');
  }
}

final class _Models implements ModelBackend {
  final _manager = OnDeviceTranslatorModelManager();

  @override
  Future<bool> isDownloaded(String language) => _native(() => _manager.isModelDownloaded(language));

  @override
  Future<void> download(String language) async {
    final ok = await _native(() => _manager.downloadModel(language, isWifiRequired: false));
    if (!ok) {
      throw TranslationException('Could not download the on-device model for ${Languages.nameOf(language)}.');
    }
  }

  @override
  Future<void> delete(String language) async {
    final ok = await _native(() => _manager.deleteModel(language));
    if (!ok) throw TranslationException('Could not delete the ${Languages.nameOf(language)} model.');
  }
}

final class _Translator implements PairTranslator {
  _Translator(this._inner);
  final OnDeviceTranslator _inner;

  @override
  Future<String> translate(String text) => _native(() => _inner.translateText(text));

  @override
  Future<void> close() => _native(_inner.close);
}

/// The app's one set of ML Kit objects: model states, a few live translators
/// and the language identifier.
final class OnDeviceTranslation implements LanguageIdentification {
  late final models = ModelStore(_Models());
  late final translators = TranslatorPool(
    (from, to) => _Translator(OnDeviceTranslator(
      sourceLanguage: BCP47Code.fromRawValue(from)!,
      targetLanguage: BCP47Code.fromRawValue(to)!,
    )),
  );
  LanguageIdentifier? _identifier;

  static bool supports(String language) => BCP47Code.fromRawValue(language) != null;

  @override
  Future<List<(String, double)>> candidates(String text) async {
    // A low threshold: LanguageResolution judges how clear the winner is.
    final identifier = _identifier ??= LanguageIdentifier(confidenceThreshold: 0.1);
    final found = await _native(() => identifier.identifyPossibleLanguages(text));
    return [for (final l in found) (l.languageTag, l.confidence)];
  }

  Future<void> deleteModel(String language) async {
    await translators.evict((from, to) => from == language || to == language);
    await models.delete(language);
  }

  Future<void> dispose() async {
    await translators.dispose();
    await models.dispose();
    try {
      await _identifier?.close();
    } on Exception {
      // The engine may already be gone.
    }
  }
}

/// Google ML Kit on-device translation.
final class MlKitProvider extends TranslationProvider {
  const MlKitProvider(this._engine);

  final OnDeviceTranslation _engine;

  @override
  String get id => 'mlkit';
  @override
  String get label => 'On-device';
  @override
  bool get offline => true;
  @override
  bool get detectsSource => false;
  @override
  bool supports(String language) => OnDeviceTranslation.supports(language);
  @override
  int get maxTexts => 40;
  @override
  int get maxChars => 4000;

  @override
  Future<List<String>> translate(
    List<String> texts, {
    required String? from,
    required String to,
    CancelToken? cancel,
  }) async {
    if (from == null || !supports(from) || !supports(to)) {
      throw TranslationException(
        'On-device translation does not support ${Languages.nameOf(from == null || !supports(from) ? from ?? 'this language' : to)}.',
        kind: TranslationFailure.unsupportedLanguage,
      );
    }
    await _engine.models.ensure(from);
    await _engine.models.ensure(to);
    try {
      return await _engine.translators.use(from, to, (translator) async {
        final out = <String>[];
        for (final t in texts) {
          if (cancel?.isCancelled ?? false) {
            throw const TranslationException('Translation cancelled.', kind: TranslationFailure.cancelled);
          }
          out.add(await translator.translate(t));
        }
        return out;
      });
    } on TranslationException catch (e) {
      // The model may have been removed behind our back; check again next time.
      if (e.kind != TranslationFailure.cancelled) {
        _engine.models
          ..forget(from)
          ..forget(to);
      }
      rethrow;
    }
  }
}
