import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aloud/core/prefs.dart';
import 'package:aloud/data/models/models.dart';
import 'package:aloud/data/storage/app_paths.dart';
import 'package:aloud/features/translate/translation_providers.dart';
import 'package:aloud/features/translate/translation_service.dart';
import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeProvider extends TranslationProvider {
  FakeProvider(this.backends);
  final FakeBackends backends;

  @override
  String get id => 'fake';
  @override
  String get label => 'Fake';
  @override
  bool get detectsSource => backends.detects;
  @override
  int get maxTexts => 1;
  @override
  int get maxChars => 4000;

  @override
  Future<List<String>> translate(List<String> texts, {required String? from, required String to, CancelToken? cancel}) async {
    backends.calls.add((from, to, texts.single));
    await backends.gate?.future;
    if (texts.single == backends.failOn) {
      throw const TranslationException('offline', kind: TranslationFailure.network);
    }
    return ['$to:${texts.single}'];
  }
}

class FakeBackends implements TranslationBackends, LanguageIdentification {
  final calls = <(String?, String, String)>[];
  bool detects = false;
  String? failOn;
  Completer<void>? gate;
  List<(String, double)> guess = [('fr', 0.95)];
  int identifications = 0;

  @override
  Future<String> identityOf(String providerId) async => providerId;
  @override
  Future<TranslationProvider> create(String providerId) async => FakeProvider(this);
  @override
  Future<List<(String, double)>> candidates(String text) async {
    identifications++;
    return guess;
  }
}

const one = 'Bonjour tout le monde, ceci est le premier paragraphe.';
const two = 'Voici le deuxième paragraphe de ce chapitre.';

ReaderSection chapter([List<String> texts = const [one, two]]) =>
    ReaderSection(title: 't', blocks: [for (final t in texts) ReaderBlock.paragraph(t)]);

Doc doc({DocKind kind = DocKind.pdf, String? language, String? sourceLanguage}) => Doc(
      id: 'd',
      title: 'Book',
      kind: kind,
      addedAt: 0,
      language: language,
      sourceLanguage: sourceLanguage,
    );

void main() {
  late Directory dir;
  late AppPaths paths;
  late FakeBackends fake;
  late TranslationService service;
  var settings = <String, Object?>{};

  TranslationService fresh() =>
      TranslationService(paths: paths, prefs: () => settings, backends: fake, identification: fake);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('aloud_tr');
    paths = AppPaths(supportDir: dir, vaultId: 'main');
    fake = FakeBackends();
    settings = {Prefs.translateProvider.key: 'fake', Prefs.translateTarget.key: 'en'};
    service = fresh();
  });
  tearDown(() async => dir.delete(recursive: true));

  List<String> texts(TranslationOutcome o) => [for (final b in o.section.blocks) b.text];
  File cache() => File('${paths.translationsDir('d').path}/en_fake_0.json');
  Matcher failsWith(TranslationFailure kind) =>
      throwsA(isA<TranslationException>().having((e) => e.kind, 'kind', kind));

  test('translates once, then serves the cache across restarts', () async {
    final first = await service.translate(doc(), 0, chapter());
    expect(texts(first), ['en:$one', 'en:$two']);
    expect(first.isPartial, isFalse);
    expect(fake.calls.length, 2);
    final again = await fresh().translate(doc(), 0, chapter());
    expect(texts(again), texts(first));
    expect(fake.calls.length, 2);
    expect(Directory(paths.translationsDir('d').path).listSync().map((f) => f.path.split('.').last), ['json']);
  });

  test('changed text with the same paragraph count is translated again', () async {
    await service.translate(doc(), 0, chapter());
    final edited = await service.translate(doc(), 0, chapter([one, 'Un tout autre paragraphe, nouvellement extrait.']));
    expect(texts(edited).last, 'en:Un tout autre paragraphe, nouvellement extrait.');
    expect(fake.calls.length, 4);
  });

  test('correcting the source language invalidates the cached translation', () async {
    await service.translate(doc(), 0, chapter());
    await service.translate(doc(sourceLanguage: 'es'), 0, chapter());
    expect(fake.calls.map((c) => c.$1), ['fr', 'fr', 'es', 'es']);
  });

  test('a partial result is reported, kept, and only the rest is requested again', () async {
    fake.failOn = two;
    final partial = await service.translate(doc(), 0, chapter());
    expect(texts(partial), ['en:$one', two], reason: 'source text is preserved');
    expect((partial.translated, partial.total, partial.error!.kind), (1, 2, TranslationFailure.network));
    expect((jsonDecode(cache().readAsStringSync()) as Map)['complete'], isFalse);

    fake
      ..failOn = null
      ..calls.clear();
    final full = await fresh().translate(doc(), 0, chapter());
    expect(texts(full), ['en:$one', 'en:$two']);
    expect(fake.calls.map((c) => c.$3), [two]);
  });

  test('a total failure throws and caches nothing', () async {
    fake.failOn = one;
    await expectLater(service.translate(doc(), 0, chapter()), failsWith(TranslationFailure.network));
    expect(cache().existsSync(), isFalse);
  });

  test('identical concurrent requests share the provider calls', () async {
    fake.gate = Completer<void>();
    final a = service.translate(doc(), 0, chapter());
    final b = service.translate(doc(), 0, chapter());
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.gate!.complete();
    final results = await Future.wait([a, b]);
    expect(texts(results[0]), texts(results[1]));
    expect(fake.calls.length, 2);
  });

  test('cancelling stops further requests and keeps what was paid for', () async {
    fake.gate = Completer<void>();
    final token = CancelToken();
    final request = service.translate(doc(), 0, chapter(), cancel: token);
    final outcome = expectLater(request, completion(isA<TranslationOutcome>()));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    token.cancel();
    fake.gate!.complete();
    await outcome;
    expect(fake.calls.length, 1);
  });

  test('the request after a cancelled one does not inherit the cancellation', () async {
    fake.gate = Completer<void>();
    final token = CancelToken();
    final abandoned = service.translate(doc(), 0, chapter(), cancel: token);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    token.cancel();
    final wanted = service.translate(doc(), 0, chapter());
    fake.gate!.complete();
    await abandoned;
    final result = await wanted;
    expect(result.isPartial, isFalse);
    expect(fake.calls.map((c) => c.$3), [one, two], reason: 'no paragraph is sent twice');
  });

  group('source language', () {
    test('is never assumed when identification is unsure', () async {
      fake.guess = [('es', 0.4), ('pt', 0.38)];
      await expectLater(service.translate(doc(), 0, chapter()), failsWith(TranslationFailure.unknownSource));
      expect(fake.calls, isEmpty);
      fake.detects = true;
      await service.translate(doc(), 0, chapter());
      expect(fake.calls.first.$1, isNull, reason: 'a provider that detects is left to do so');
    });

    test('a PDF\'s script guess does not override identification', () async {
      fake.guess = [('uk', 0.99)];
      await service.translate(doc(language: 'ru'), 0, chapter());
      expect(fake.calls.first.$1, 'uk');
    });

    test('EPUB metadata is trusted and identification is not run', () async {
      await service.translate(doc(kind: DocKind.epub, language: 'it-IT'), 0, chapter());
      expect(fake.calls.first.$1, 'it');
      expect(fake.identifications, 0);
    });

    test('nothing is requested when the text is already in the target language', () async {
      fake.guess = [('en', 0.99)];
      final o = await service.translate(doc(), 0, chapter());
      expect(o.alreadyInTarget, isTrue);
      expect(fake.calls, isEmpty);
    });

    test('identification runs once per chapter, and a short chapter borrows the book\'s', () async {
      await service.translate(doc(), 0, chapter());
      await service.translate(doc(), 0, chapter());
      await service.languageOf(doc(), chapter());
      expect(fake.identifications, 1);
      await service.translate(doc(), 1, chapter(['Fin.']));
      expect(fake.calls.last, ('fr', 'en', 'Fin.'));
    });
  });

  group('cache written by 0.3.0', () {
    void seed(List<String> list) => cache()
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(list));

    test('is reused for a book whose text cannot have changed', () async {
      seed(['old one', 'old two']);
      final o = await service.translate(doc(kind: DocKind.epub, language: 'fr'), 0, chapter());
      expect(texts(o), ['old one', 'old two']);
      expect(fake.calls, isEmpty);
      expect((jsonDecode(cache().readAsStringSync()) as Map)['v'], 2);
    });

    test('is not trusted for PDFs, or when it holds untranslated paragraphs', () async {
      seed(['old one', 'old two']);
      await service.translate(doc(), 0, chapter());
      expect(fake.calls.length, 2);
      seed(['old one', two]);
      fake.calls.clear();
      await service.translate(doc(kind: DocKind.epub, language: 'fr'), 0, chapter());
      expect(fake.calls.length, 2);
    });
  });
}
