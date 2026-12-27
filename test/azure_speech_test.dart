import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:aloud/features/listen/engines/azure_speech.dart';
import 'package:aloud/features/listen/engines/fallback_backend.dart';
import 'package:aloud/features/listen/engines/speech_backend.dart';
import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// These use a fake server. They show how the adapter reacts to each answer,
// not that Azure behaves this way; that needs a real key.

Uint8List mp3(int frames) => Uint8List.fromList([
      for (var i = 0; i < frames; i++) ...(Uint8List(144)..setAll(0, [0xFF, 0xF3, 0x64, 0xC4])),
    ]);

class Server {
  Server(this.answer);
  final FutureOr<http.Response> Function(http.Request request, int call) answer;
  final requests = <http.Request>[];
  final waits = <Duration>[];

  AzureSpeechClient client({String key = 'secret-key', String region = 'westeurope'}) => AzureSpeechClient(
        key: key,
        region: region,
        http: MockClient((r) async {
          requests.add(r);
          return answer(r, requests.length);
        }),
        wait: (d) async => waits.add(d),
      );

  Future<Uint8List> say(AzureSpeechClient c) => c.synthesize(text: 'Hello <world> & co', voice: 'en-US-AriaNeural');
}

Matcher fails(SpeechFailure kind) => throwsA(isA<SpeechException>().having((e) => e.failure, 'failure', kind));

void main() {
  test('sends escaped SSML with the key and returns complete audio', () async {
    final s = Server((_, _) => http.Response.bytes(mp3(3), 200));
    expect(await s.say(s.client()), mp3(3));
    final r = s.requests.single;
    expect(r.url.toString(), 'https://westeurope.tts.speech.microsoft.com/cognitiveservices/v1');
    expect(r.headers['Ocp-Apim-Subscription-Key'], 'secret-key');
    expect(r.headers['X-Microsoft-OutputFormat'], AzureSpeechClient.outputFormat);
    expect(r.body, contains('Hello &lt;world&gt; &amp; co'));
  });

  test('without a key, or with a region that is not one, nothing is sent', () async {
    final s = Server((_, _) => http.Response('', 200));
    await expectLater(s.say(s.client(key: '')), fails(SpeechFailure.notConfigured));
    await expectLater(s.say(s.client(region: 'evil.example/')), fails(SpeechFailure.notConfigured));
    expect(s.requests, isEmpty);
  });

  test('a rejected key is reported once, never retried', () async {
    for (final code in [401, 403]) {
      final s = Server((_, _) => http.Response('', code));
      await expectLater(s.say(s.client()), fails(SpeechFailure.auth));
      expect(s.requests.length, 1);
    }
  });

  test('transient failures are retried a bounded number of times', () async {
    final down = Server((_, _) => throw const SocketException('offline'));
    await expectLater(down.say(down.client()), fails(SpeechFailure.network));
    expect(down.requests.length, 3);
    expect(down.waits, [const Duration(milliseconds: 500), const Duration(seconds: 1)]);

    final flaky = Server((_, n) => n == 1 ? http.Response('', 503) : http.Response.bytes(mp3(1), 200));
    expect(await flaky.say(flaky.client()), mp3(1));
  });

  test('rate limits honour Retry-After, and a long one is handed to the caller', () async {
    final short = Server((_, n) =>
        n == 1 ? http.Response('', 429, headers: {'retry-after': '2'}) : http.Response.bytes(mp3(1), 200));
    await short.say(short.client());
    expect(short.waits, [const Duration(seconds: 2)]);

    final long = Server((_, _) => http.Response('', 429, headers: {'retry-after': '40'}));
    await expectLater(
      long.say(long.client()),
      throwsA(isA<SpeechException>().having((e) => e.retryAfter, 'retryAfter', const Duration(seconds: 40))),
    );
    expect(long.requests.length, 1);
  });

  test('cut-off, empty or non-audio answers are never returned', () async {
    for (final body in [mp3(3).sublist(0, 350), Uint8List(0), Uint8List.fromList('<html/>'.codeUnits)]) {
      final s = Server((_, _) => http.Response.bytes(body, 200));
      await expectLater(s.say(s.client()), fails(SpeechFailure.incompleteAudio));
    }
    final dropped = Server((_, _) => throw http.ClientException('Connection closed while receiving data'));
    await expectLater(dropped.say(dropped.client()), fails(SpeechFailure.network));
  });

  test('a 400 for a voice the region lacks is reported as an unavailable voice', () async {
    const list = '[{"ShortName":"en-GB-SoniaNeural","Locale":"en-GB","Gender":"Female"}]';
    final s = Server((r, _) => r.method == 'GET' ? http.Response(list, 200) : http.Response('', 400));
    await expectLater(s.say(s.client()), fails(SpeechFailure.voiceUnavailable));
  });

  test('voice discovery works on its own and reports why it fails', () async {
    const list = '[{"ShortName":"fr-FR-DeniseNeural","Locale":"fr-FR","Gender":"Female"}]';
    final ok = Server((_, _) => http.Response(list, 200));
    final voices = await ok.client().fetchVoices();
    expect((voices.single.id, voices.single.name), ('fr-FR-DeniseNeural', 'Denise'));
    final bad = Server((_, _) => http.Response('', 401));
    await expectLater(bad.client().fetchVoices(), fails(SpeechFailure.auth));
    final junk = Server((_, _) => http.Response('{"oops":1}', 200));
    await expectLater(junk.client().fetchVoices(), fails(SpeechFailure.service));
  });

  test('after a bad key the device voice takes over and the key is not retried', () async {
    final primary = _Failing(const SpeechException('bad key', failure: SpeechFailure.auth));
    final device = _Failing(null);
    final notices = <String>[];
    final backend = FallbackSpeechBackend(
      primary: primary,
      fallback: device,
      fallbackVoice: () => const VoiceInfo(engine: EngineKind.system, id: '|', name: 'Device', locale: ''),
      onFallback: notices.add,
    );
    const item = SpeechItem(
      text: 'x',
      voice: VoiceInfo(engine: EngineKind.edge, id: 'en-US-AriaNeural', name: 'Aria', locale: 'en-US'),
      key: 'k',
    );
    for (var i = 0; i < 3; i++) {
      await backend.speak(item, speed: 1);
    }
    expect(primary.calls, 1);
    expect(device.calls, 3);
    expect(notices, ['bad key']);
  });
}

class _Failing implements SpeechBackend {
  _Failing(this.error);
  final SpeechException? error;
  int calls = 0;

  @override
  Future<SpeakOutcome> speak(SpeechItem item, {required double speed, void Function()? onStart}) async {
    calls++;
    final e = error;
    if (e != null) throw e;
    return SpeakOutcome.completed;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}
