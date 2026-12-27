import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aloud_core/aloud_core.dart';
import 'package:http/http.dart' as http;

/// One way of translating text. Providers differ wildly in limits and
/// authentication; this interface hides that from the rest of the app.
///
/// The HTTP providers do not own their client: the factory creates one, shares
/// it and closes it.
abstract class TranslationProvider {
  const TranslationProvider();

  String get id;
  String get label;

  /// Works without internet once models are downloaded.
  bool get offline => false;

  /// Largest number of texts and characters accepted per call.
  int get maxTexts;
  int get maxChars;

  /// Whether the service can work out the source language itself.
  bool get detectsSource => true;

  /// Whether this provider handles [language] (a normalised code).
  bool supports(String language) => true;

  /// [from] is a normalised code, or null to let the provider detect (only
  /// when [detectsSource]). Returns exactly one result per input text.
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel});
}

// ── Helpers ───────────────────────────────────────────────────────────────

Map<String, String> _json([Map<String, String> extra = const {}]) =>
    {'Content-Type': 'application/json; charset=utf-8', ...extra};

Object? _decode(http.Response r, String who) {
  final code = r.statusCode;
  if (code == 401 || code == 403) {
    throw TranslationException('$who rejected the API key (HTTP $code).', kind: TranslationFailure.auth);
  }
  if (code == 429) {
    throw TranslationException('$who rate limit reached. Try again in a minute.', kind: TranslationFailure.rateLimit);
  }
  if (code == 456) {
    throw TranslationException('Your $who quota is used up.', kind: TranslationFailure.rateLimit);
  }
  if (code >= 400) throw TranslationException('$who error (HTTP $code).');
  try {
    return jsonDecode(utf8.decode(r.bodyBytes));
  } on FormatException {
    throw TranslationException('$who sent an unreadable answer.', kind: TranslationFailure.badResponse);
  }
}

String _unescape(String s) => s
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

Future<http.Response> _send(Future<http.Response> Function() call, String who) async {
  final unreachable = TranslationException(
    'Could not reach $who. Check your connection.',
    kind: TranslationFailure.network,
  );
  try {
    return await call().timeout(const Duration(seconds: 45));
  } on TimeoutException {
    throw TranslationException('$who did not answer in time.', kind: TranslationFailure.timeout);
  } on http.ClientException {
    throw unreachable;
  } on IOException {
    throw unreachable;
  }
}

// ── Classic APIs ──────────────────────────────────────────────────────────

final class MyMemoryProvider extends TranslationProvider {
  MyMemoryProvider(this._c);
  final http.Client _c;
  @override
  String get id => 'mymemory';
  @override
  String get label => 'MyMemory';
  @override
  int get maxTexts => 1;
  @override
  int get maxChars => 450;
  @override
  bool get detectsSource => false;

  @override
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel}) async {
    if (from == null) {
      throw const TranslationException(
        'MyMemory needs to know the source language.',
        kind: TranslationFailure.unknownSource,
      );
    }
    final out = <String>[];
    for (final t in texts) {
      if (cancel?.isCancelled ?? false) {
        throw const TranslationException('Translation cancelled.', kind: TranslationFailure.cancelled);
      }
      final uri = Uri.https('api.mymemory.translated.net', '/get', {'q': t, 'langpair': '$from|$to'});
      final j = _decode(await _send(() => _c.get(uri), 'MyMemory'), 'MyMemory') as Map;
      final text = (j['responseData'] as Map?)?['translatedText'] as String?;
      if (text == null || text.contains('MYMEMORY WARNING')) {
        throw const TranslationException(
          'MyMemory daily limit reached. Try another provider or tomorrow.',
          kind: TranslationFailure.rateLimit,
        );
      }
      out.add(_unescape(text));
    }
    return out;
  }
}

final class GoogleProvider extends TranslationProvider {
  GoogleProvider(this._c, this._key);
  final http.Client _c;
  final String _key;
  @override
  String get id => 'google';
  @override
  String get label => 'Google';
  @override
  int get maxTexts => 100;
  @override
  int get maxChars => 25000;

  @override
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel}) async {
    final res = await _send(
      () => _c.post(
        Uri.https('translation.googleapis.com', '/language/translate/v2', {'key': _key}),
        headers: _json(),
        body: jsonEncode({'q': texts, 'target': to, 'source': ?from, 'format': 'text'}),
      ),
      'Google Translate',
    );
    final j = _decode(res, 'Google Translate') as Map;
    final list = ((j['data'] as Map)['translations'] as List).cast<Map<Object?, Object?>>();
    return [for (final t in list) _unescape('${t['translatedText']}')];
  }
}

final class DeepLProvider extends TranslationProvider {
  DeepLProvider(this._c, this._key);
  final http.Client _c;
  final String _key;
  @override
  String get id => 'deepl';
  @override
  String get label => 'DeepL';
  @override
  int get maxTexts => 40;
  @override
  int get maxChars => 20000;

  static String _code(String c, {required bool target}) {
    final u = c == 'no' ? 'NB' : c.toUpperCase();
    if (!target) return u;
    return switch (u) { 'EN' => 'EN-US', 'PT' => 'PT-BR', _ => u };
  }

  @override
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel}) async {
    final host = _key.endsWith(':fx') ? 'api-free.deepl.com' : 'api.deepl.com';
    final res = await _send(
      () => _c.post(
        Uri.https(host, '/v2/translate'),
        headers: _json({'Authorization': 'DeepL-Auth-Key $_key'}),
        body: jsonEncode({
          'text': texts,
          'target_lang': _code(to, target: true),
          if (from != null) 'source_lang': _code(from, target: false),
        }),
      ),
      'DeepL',
    );
    final j = _decode(res, 'DeepL') as Map;
    return [for (final t in (j['translations'] as List).cast<Map<Object?, Object?>>()) '${t['text']}'];
  }
}

final class AzureProvider extends TranslationProvider {
  AzureProvider(this._c, this._key, this._region);
  final http.Client _c;
  final String _key;
  final String _region;
  @override
  String get id => 'azure';
  @override
  String get label => 'Microsoft';
  @override
  int get maxTexts => 100;
  @override
  int get maxChars => 40000;

  static String _code(String c) => switch (c) { 'zh' => 'zh-Hans', 'no' => 'nb', _ => c };

  @override
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel}) async {
    final res = await _send(
      () => _c.post(
        Uri.https('api.cognitive.microsofttranslator.com', '/translate', {
          'api-version': '3.0',
          'to': _code(to),
          if (from != null) 'from': _code(from),
        }),
        headers: _json({
          'Ocp-Apim-Subscription-Key': _key,
          if (_region.isNotEmpty) 'Ocp-Apim-Subscription-Region': _region,
        }),
        body: jsonEncode([for (final t in texts) {'Text': t}]),
      ),
      'Microsoft Translator',
    );
    final j = _decode(res, 'Microsoft Translator') as List;
    return [
      for (final item in j.cast<Map<Object?, Object?>>())
        '${((item['translations'] as List).first as Map)['text']}',
    ];
  }
}

final class LibreProvider extends TranslationProvider {
  LibreProvider(this._c, this._url, this._key);
  final http.Client _c;
  final String _url;
  final String? _key;
  @override
  String get id => 'libre';
  @override
  String get label => 'LibreTranslate';
  @override
  int get maxTexts => 20;
  @override
  int get maxChars => 5000;

  @override
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel}) async {
    final base = _url.replaceAll(RegExp(r'/+$'), '');
    final res = await _send(
      () => _c.post(
        Uri.parse('$base/translate'),
        headers: _json(),
        body: jsonEncode({
          'q': texts,
          'source': from ?? 'auto',
          'target': to,
          'format': 'text',
          if (_key != null && _key.isNotEmpty) 'api_key': _key,
        }),
      ),
      'LibreTranslate',
    );
    final j = _decode(res, 'LibreTranslate') as Map;
    final t = j['translatedText'];
    return t is List ? [for (final x in t) '$x'] : ['$t'];
  }
}

// ── LLM providers ─────────────────────────────────────────────────────────

String _llmPrompt(List<String> texts, String? from, String to) =>
    'Translate each string in the JSON array below from ${from ?? 'its source language'} '
    'into the language with code "$to". Keep names, tone and punctuation natural for audiobook narration. '
    'Respond with ONLY a JSON array of exactly ${texts.length} strings, in the same order, no commentary.\n\n'
    '${jsonEncode(texts)}';

List<String> _parseLlmArray(String raw, int expected) {
  var s = raw.trim();
  s = s.replaceAll(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '').replaceAll(RegExp(r'\s*```$'), '');
  final start = s.indexOf('[');
  final end = s.lastIndexOf(']');
  const unexpected = TranslationException(
    'The AI answered in an unexpected format.',
    kind: TranslationFailure.badResponse,
  );
  if (start < 0 || end <= start) throw unexpected;
  final List<Object?> list;
  try {
    list = jsonDecode(s.substring(start, end + 1)) as List<Object?>;
  } on FormatException {
    throw unexpected;
  }
  if (list.length != expected) {
    throw const TranslationException(
      'The AI returned a different number of paragraphs than requested.',
      kind: TranslationFailure.badResponse,
    );
  }
  return [for (final x in list) '$x'];
}

final class OpenAiProvider extends TranslationProvider {
  OpenAiProvider(this._c, this._key, {this.model = 'gpt-4o-mini'});
  final http.Client _c;
  final String _key;
  final String model;
  @override
  String get id => 'openai';
  @override
  String get label => 'OpenAI';
  @override
  int get maxTexts => 20;
  @override
  int get maxChars => 5000;

  @override
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel}) async {
    final res = await _send(
      () => _c.post(
        Uri.https('api.openai.com', '/v1/chat/completions'),
        headers: _json({'Authorization': 'Bearer $_key'}),
        body: jsonEncode({
          'model': model,
          'temperature': 0.2,
          'messages': [
            {'role': 'user', 'content': _llmPrompt(texts, from, to)},
          ],
        }),
      ),
      'OpenAI',
    );
    final j = _decode(res, 'OpenAI') as Map;
    final content = (((j['choices'] as List).first as Map)['message'] as Map)['content'] as String;
    return _parseLlmArray(content, texts.length);
  }
}

final class GeminiProvider extends TranslationProvider {
  GeminiProvider(this._c, this._key, {this.model = 'gemini-2.0-flash'});
  final http.Client _c;
  final String _key;
  final String model;
  @override
  String get id => 'gemini';
  @override
  String get label => 'Gemini';
  @override
  int get maxTexts => 20;
  @override
  int get maxChars => 5000;

  @override
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel}) async {
    final res = await _send(
      () => _c.post(
        Uri.https('generativelanguage.googleapis.com', '/v1beta/models/$model:generateContent', {'key': _key}),
        headers: _json(),
        body: jsonEncode({
          'contents': [
            {
              'parts': [
                {'text': _llmPrompt(texts, from, to)},
              ],
            },
          ],
          'generationConfig': {'temperature': 0.2},
        }),
      ),
      'Gemini',
    );
    final j = _decode(res, 'Gemini') as Map;
    final parts = ((((j['candidates'] as List).first as Map)['content'] as Map)['parts'] as List);
    return _parseLlmArray((parts.first as Map)['text'] as String, texts.length);
  }
}
