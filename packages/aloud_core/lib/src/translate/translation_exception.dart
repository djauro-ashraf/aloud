/// Why a translation could not be produced.
enum TranslationFailure {
  network,
  timeout,
  auth,
  rateLimit,
  storage,
  unsupportedLanguage,

  /// The source language could not be determined; the user has to choose it.
  unknownSource,
  notConfigured,

  /// A native component is missing or failed to load.
  unavailable,
  badResponse,
  cancelled,
  other,
}

/// A user-presentable translation failure.
final class TranslationException implements Exception {
  const TranslationException(this.message, {this.kind = TranslationFailure.other});

  final String message;
  final TranslationFailure kind;

  @override
  String toString() => message;
}
