import '../util/cancel_token.dart';
import 'batching.dart';
import 'translation_exception.dart';

/// Outcome of translating a chapter's paragraphs.
final class SectionTranslationResult {
  const SectionTranslationResult(this.texts, [this.error]);

  /// Aligned with the source; null where no translation was obtained.
  final List<String?> texts;

  /// Why it stopped early, if it did.
  final TranslationException? error;

  int get done => texts.where((t) => t != null).length;
  bool get isComplete => done == texts.length;
}

/// Runs the provider batches for whatever is not translated yet.
abstract final class SectionTranslator {
  static Future<SectionTranslationResult> run({
    required List<String> source,
    required int maxTexts,
    required int maxChars,
    required Future<List<String>> Function(List<String> texts) translate,
    List<String?>? known,
    CancelToken? cancel,
    void Function(double fraction)? onProgress,

    /// Called after each batch with everything translated so far.
    Future<void> Function(List<String?> texts)? onBatch,
  }) async {
    final out = List<String?>.of(known ?? List<String?>.filled(source.length, null));
    final pending = <int>[];
    for (var i = 0; i < source.length; i++) {
      if (out[i] != null) continue;
      if (source[i].trim().isEmpty) {
        out[i] = source[i];
      } else {
        pending.add(i);
      }
    }

    final plan = BatchPlan.build([for (final i in pending) source[i]], maxTexts: maxTexts, maxChars: maxChars);
    final parts = <String, String>{};
    var batchesDone = 0;

    void collect() {
      final assembled = plan.assemble(parts);
      for (var k = 0; k < pending.length; k++) {
        out[pending[k]] = assembled[k];
      }
    }

    for (final batch in plan.batches) {
      if (cancel?.isCancelled ?? false) {
        return SectionTranslationResult(
          out,
          const TranslationException('Translation cancelled.', kind: TranslationFailure.cancelled),
        );
      }
      try {
        final result = await translate([for (final item in batch) item.text]);
        if (result.length != batch.length || result.any((t) => t.trim().isEmpty)) {
          throw const TranslationException(
            'The translator returned an incomplete answer.',
            kind: TranslationFailure.badResponse,
          );
        }
        for (var i = 0; i < batch.length; i++) {
          parts[BatchPlan.key(batch[i])] = result[i];
        }
      } on TranslationException catch (e) {
        // Stop at the first failure: a bad key or a dead connection would
        // fail every later batch too, at the user's expense.
        return SectionTranslationResult(out, e);
      }
      collect();
      await onBatch?.call(out);
      onProgress?.call(++batchesDone / plan.batches.length);
    }
    return SectionTranslationResult(out);
  }
}
