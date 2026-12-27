import 'dart:convert';

import '../text/hashing.dart';

/// A stored chapter translation, with everything needed to tell whether it
/// still applies.
final class TranslationCacheEntry {
  const TranslationCacheEntry({
    required this.fingerprint,
    required this.from,
    required this.to,
    required this.provider,
    required this.texts,
  });

  static const version = 2;

  /// Fingerprint of the source paragraphs.
  final String fingerprint;

  /// Source language, or `auto` when the provider detects it.
  final String from;
  final String to;

  /// Provider id plus any setting that changes its output (model, server).
  /// Never contains credentials.
  final String provider;

  /// One entry per source paragraph; null where not translated yet.
  final List<String?> texts;

  bool get isComplete => texts.every((t) => t != null);

  static String fingerprintOf(List<String> source) => '${source.length}-${Hashing.hex64(source.join('\u0001'))}';

  bool matches({
    required List<String> source,
    required String from,
    required String to,
    required String provider,
  }) =>
      texts.length == source.length &&
      this.from == from &&
      this.to == to &&
      this.provider == provider &&
      fingerprint == fingerprintOf(source);

  String encode() => jsonEncode({
        'v': version,
        'fingerprint': fingerprint,
        'from': from,
        'to': to,
        'provider': provider,
        'complete': isComplete,
        'texts': texts,
      });

  /// Null for unreadable or older-format data.
  static TranslationCacheEntry? decode(String raw) {
    try {
      final j = jsonDecode(raw);
      if (j is! Map || j['v'] != version) return null;
      return TranslationCacheEntry(
        fingerprint: j['fingerprint'] as String,
        from: j['from'] as String,
        to: j['to'] as String,
        provider: j['provider'] as String,
        texts: (j['texts'] as List<Object?>).cast<String?>().toList(),
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}
