import 'languages.dart';

/// Identifies the language of a text on the device.
abstract interface class LanguageIdentification {
  /// Candidate language tags with confidences in 0‥1.
  Future<List<(String tag, double confidence)>> candidates(String text);
}

/// Decides which language a piece of a document is written in.
abstract final class LanguageResolution {
  static const _minLetters = 20;
  static final _letter = RegExp(r'\p{L}', unicode: true);

  /// Too little text identifies unreliably.
  static bool isLongEnough(String sample) => _letter.allMatches(sample).take(_minLetters).length == _minLetters;

  /// The identified language, or null when the evidence is not clear enough.
  static String? confident(List<(String, double)> candidates, {double minimum = 0.5, double margin = 0.2}) {
    final sorted = [...candidates]..sort((a, b) => b.$2.compareTo(a.$2));
    if (sorted.isEmpty || sorted.first.$2 < minimum) return null;
    if (sorted.length > 1 && sorted.first.$2 - sorted[1].$2 < margin) return null;
    return Languages.normalize(sorted.first.$1);
  }

  /// In order of trust: what the user chose, what the document declares, what
  /// identification found, and (only where the writing system settles it) the
  /// script guess. Null means "unknown"; English is never assumed.
  static String? forTranslation({String? userChoice, String? metadata, String? identified, String? scriptGuess}) {
    final guess = Languages.normalize(scriptGuess);
    return Languages.normalize(userChoice) ??
        Languages.normalize(metadata) ??
        identified ??
        (guess == null || Languages.sharesScript(guess) ? null : guess);
  }
}
