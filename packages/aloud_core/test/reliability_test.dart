import 'dart:async';
import 'dart:typed_data';

import 'package:aloud_core/aloud_core.dart';
import 'package:test/test.dart';

class FakeModels implements ModelBackend {
  final installed = <String>{};
  int checks = 0;
  int downloads = 0;
  TranslationException? failWith;
  Completer<void>? gate;

  @override
  Future<bool> isDownloaded(String language) async {
    checks++;
    return installed.contains(language);
  }

  @override
  Future<void> download(String language) async {
    downloads++;
    await gate?.future;
    final f = failWith;
    if (f != null) throw f;
    installed.add(language);
  }

  @override
  Future<void> delete(String language) async => installed.remove(language);
}

class FakeTranslator implements PairTranslator {
  bool closed = false;
  @override
  Future<String> translate(String text) async => text.toUpperCase();
  @override
  Future<void> close() async => closed = true;
}

/// One 24 kHz / 48 kbit/s MPEG-2 Layer III frame, the format Azure is asked for.
Uint8List frame() => Uint8List(144)..setAll(0, [0xFF, 0xF3, 0x64, 0xC4]);
Uint8List frames(int n) => Uint8List.fromList([for (var i = 0; i < n; i++) ...frame()]);

void main() {
  group('Mp3Check', () {
    test('accepts whole frames, tags and trailing padding', () {
      expect(Mp3Check.isComplete(frames(3)), isTrue);
      expect(Mp3Check.isComplete(Uint8List.fromList([...frames(2), 0x54, 0x41, 0x47, 0, 0])), isTrue);
      expect(Mp3Check.isComplete(Uint8List.fromList([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 2, 9, 9, ...frames(1)])), isTrue);
    });
    test('rejects audio cut mid-frame or mid-header, and non-audio', () {
      expect(Mp3Check.isComplete(frames(3).sublist(0, 400)), isFalse);
      expect(Mp3Check.isComplete(frames(3).sublist(0, 290)), isFalse);
      expect(Mp3Check.isComplete(Uint8List(0)), isFalse);
      expect(Mp3Check.isComplete(Uint8List.fromList('<html>error</html>'.codeUnits)), isFalse);
    });
  });

  group('RetryPolicy', () {
    const p = RetryPolicy();
    test('backs off and gives up', () {
      expect(p.delayAfter(1, SpeechFailure.network), const Duration(milliseconds: 500));
      expect(p.delayAfter(2, SpeechFailure.network), const Duration(seconds: 1));
      expect(p.delayAfter(3, SpeechFailure.network), isNull);
    });
    test('never retries permanent failures', () {
      for (final f in [SpeechFailure.auth, SpeechFailure.notConfigured, SpeechFailure.voiceUnavailable, SpeechFailure.badRequest]) {
        expect(p.delayAfter(1, f), isNull, reason: f.name);
      }
    });
    test('respects a short Retry-After and refuses a long one', () {
      expect(p.delayAfter(1, SpeechFailure.rateLimit, retryAfter: const Duration(seconds: 3)), const Duration(seconds: 3));
      expect(p.delayAfter(1, SpeechFailure.rateLimit, retryAfter: const Duration(seconds: 60)), isNull);
    });
  });

  group('languages', () {
    test('normalises tags and rejects unusable ones', () {
      expect(Languages.normalize('pt_BR'), 'pt');
      expect(Languages.normalize('iw'), 'he');
      expect(Languages.normalize('nb-NO'), 'no');
      expect(Languages.normalize('ger'), 'de');
      expect(Languages.normalize('zh-Hant'), 'zh');
      for (final bad in ['und', 'mul', 'auto', '', 'zh-Latn', 'ru-Latn', 'english']) {
        expect(Languages.normalize(bad), isNull, reason: bad);
      }
    });
    test('choice beats metadata beats identification', () {
      expect(LanguageResolution.forTranslation(userChoice: 'uk', metadata: 'ru', identified: 'bg'), 'uk');
      expect(LanguageResolution.forTranslation(metadata: 'ru', identified: 'bg'), 'ru');
      expect(LanguageResolution.forTranslation(identified: 'bg', scriptGuess: 'ru'), 'bg');
    });
    test('shared-script guesses are never translated from, nor is English assumed', () {
      expect(LanguageResolution.forTranslation(scriptGuess: 'ru'), isNull);
      expect(LanguageResolution.forTranslation(scriptGuess: 'ar'), isNull);
      expect(LanguageResolution.forTranslation(scriptGuess: 'ja'), 'ja');
      expect(LanguageResolution.forTranslation(), isNull);
    });
    test('identification needs a clear winner and enough text', () {
      expect(LanguageResolution.confident([('fr', 0.9), ('it', 0.05)]), 'fr');
      expect(LanguageResolution.confident([('es', 0.45), ('pt', 0.4)]), isNull);
      expect(LanguageResolution.confident([('es', 0.55), ('pt', 0.45)]), isNull);
      expect(LanguageResolution.confident([('und', 1.0)]), isNull);
      expect(LanguageResolution.confident(const []), isNull);
      expect(LanguageResolution.isLongEnough('1234 5678 !!!'), isFalse);
      expect(LanguageResolution.isLongEnough('Ceci est une phrase assez longue.'), isTrue);
    });
    test('every translation target can also be chosen as a source', () {
      final sources = {for (final l in Languages.sources) l.code};
      expect(sources.containsAll([for (final l in Languages.all) l.code]), isTrue);
    });
  });

  group('ModelStore', () {
    test('concurrent requests share one download and later ones skip the check', () async {
      final backend = FakeModels()..gate = Completer<void>();
      final store = ModelStore(backend);
      final a = store.ensure('fr');
      final b = store.ensure('fr');
      await pumpEventQueue();
      expect(store.statusOf('fr').state, ModelState.downloading);
      backend.gate!.complete();
      await Future.wait([a, b]);
      expect(backend.downloads, 1);
      final checks = backend.checks;
      for (var i = 0; i < 50; i++) {
        await store.ensure('fr');
        await store.isDownloaded('fr');
      }
      expect(backend.checks, checks);
    });
    test('a failure is recorded and can be retried', () async {
      final backend = FakeModels()..failWith = const TranslationException('no space', kind: TranslationFailure.storage);
      final store = ModelStore(backend);
      await expectLater(store.ensure('de'), throwsA(isA<TranslationException>()));
      expect(store.statusOf('de').state, ModelState.failed);
      expect(store.statusOf('de').error, 'no space');
      backend.failWith = null;
      await store.ensure('de');
      expect(store.statusOf('de').state, ModelState.downloaded);
      await store.delete('de');
      expect(store.statusOf('de').state, ModelState.notDownloaded);
    });
    test('a download that never finishes times out instead of spinning', () async {
      final store = ModelStore(FakeModels()..gate = Completer<void>(), timeout: const Duration(milliseconds: 20));
      await expectLater(
        store.ensure('ja'),
        throwsA(isA<TranslationException>().having((e) => e.kind, 'kind', TranslationFailure.timeout)),
      );
      expect(store.statusOf('ja').state, ModelState.failed);
    });
  });

  group('TranslatorPool', () {
    test('reuses per pair, closes the least recently used, never one in use', () async {
      final made = <FakeTranslator>[];
      final pool = TranslatorPool((_, _) => (made..add(FakeTranslator())).last, capacity: 2);
      Future<void> touch(String from) => pool.use(from, 'en', (t) => t.translate('x'));
      await touch('fr');
      await touch('fr');
      expect(made.length, 1);
      final hold = Completer<void>();
      final busy = pool.use('fr', 'en', (_) => hold.future);
      await touch('de');
      await touch('es');
      await touch('it');
      expect(made[0].closed, isFalse, reason: 'in use');
      expect(made[1].closed, isTrue);
      hold.complete();
      await busy;
      expect(pool.size, 2);
      await pool.dispose();
      expect(made.every((t) => t.closed), isTrue);
    });
    test('evicting a busy translator closes it once the caller is done', () async {
      final t = FakeTranslator();
      final pool = TranslatorPool((_, _) => t);
      final hold = Completer<void>();
      final busy = pool.use('fr', 'en', (_) => hold.future);
      await pool.evict((from, _) => from == 'fr');
      expect(t.closed, isFalse);
      hold.complete();
      await busy;
      expect(t.closed, isTrue);
    });
  });

  group('TranslationCacheEntry', () {
    const source = ['one', 'two'];
    final entry = TranslationCacheEntry(
      fingerprint: TranslationCacheEntry.fingerprintOf(source),
      from: 'fr',
      to: 'en',
      provider: 'deepl',
      texts: const ['uno', null],
    );
    bool ok(TranslationCacheEntry e, {List<String> src = source, String from = 'fr', String to = 'en', String p = 'deepl'}) =>
        e.matches(source: src, from: from, to: to, provider: p);

    test('round-trips, including what is still missing', () {
      final back = TranslationCacheEntry.decode(entry.encode())!;
      expect(back.texts, ['uno', null]);
      expect(back.isComplete, isFalse);
      expect(ok(back), isTrue);
    });
    test('stops matching when text, languages or provider change', () {
      expect(ok(entry, src: ['one', 'TWO']), isFalse, reason: 'same block count, different text');
      expect(ok(entry, from: 'es'), isFalse);
      expect(ok(entry, to: 'de'), isFalse);
      expect(ok(entry, p: 'openai:gpt'), isFalse);
    });
    test('rejects the old list format and damaged files', () {
      expect(TranslationCacheEntry.decode('["uno","dos"]'), isNull);
      expect(TranslationCacheEntry.decode('{"v":2,"texts":'), isNull);
      expect(TranslationCacheEntry.decode('{"v":2}'), isNull);
    });
  });

  group('SectionTranslator', () {
    Future<SectionTranslationResult> run(
      List<String> source,
      Future<List<String>> Function(List<String>) translate, {
      List<String?>? known,
      CancelToken? cancel,
    }) =>
        SectionTranslator.run(source: source, known: known, cancel: cancel, maxTexts: 2, maxChars: 100, translate: translate);
    Future<List<String>> upper(List<String> t) async => [for (final s in t) s.toUpperCase()];

    test('keeps what succeeded when a later batch fails, then asks only for the rest', () async {
      final calls = <List<String>>[];
      final first = await run(['a', 'b', 'c', 'd'], (t) async {
        calls.add(t);
        if (calls.length == 2) throw const TranslationException('offline', kind: TranslationFailure.network);
        return upper(t);
      });
      expect(first.texts, ['A', 'B', null, null]);
      expect(first.error!.kind, TranslationFailure.network);
      expect(first.isComplete, isFalse);

      calls.clear();
      final second = await run(['a', 'b', 'c', 'd'], (t) {
        calls.add(t);
        return upper(t);
      }, known: first.texts);
      expect(second.texts, ['A', 'B', 'C', 'D']);
      expect(calls, [['c', 'd']]);
    });
    test('a short or blank answer is a failure, not a translation', () async {
      final short = await run(['a', 'b'], (t) async => ['A']);
      expect(short.done, 0);
      expect(short.error!.kind, TranslationFailure.badResponse);
      final blank = await run(['a'], (t) async => ['  ']);
      expect(blank.done, 0);
    });
    test('stops between batches when cancelled', () async {
      final token = CancelToken();
      var calls = 0;
      final r = await run(['a', 'b', 'c', 'd'], (t) {
        calls++;
        token.cancel();
        return upper(t);
      }, cancel: token);
      expect(calls, 1);
      expect(r.error!.kind, TranslationFailure.cancelled);
    });
  });
}

/// Lets queued microtasks and zero-delay events run.
Future<void> pumpEventQueue() => Future<void>.delayed(Duration.zero);
