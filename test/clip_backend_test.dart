import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:aloud/features/listen/engines/audio_cache.dart';
import 'package:aloud/features/listen/engines/clip_backend.dart';
import 'package:aloud/features/listen/engines/fallback_backend.dart';
import 'package:aloud/features/listen/engines/speech_backend.dart';
import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// Behaves like `just_audio` where it matters: "playing" survives the end of a
/// clip, and loading a file into a playing player starts it.
class FakePlayer implements ClipPlayer {
  final _changes = StreamController<void>.broadcast();
  @override
  bool playing = false;
  bool ready = false;
  bool completed = false;
  String? path;

  bool get sounding => playing && ready && !completed;

  ({bool playing, bool ready, bool completed}) get _state =>
      (playing: playing, ready: ready && !completed, completed: completed);

  @override
  Stream<({bool playing, bool ready, bool completed})> get states => Stream.multi((out) {
        out.add(_state);
        final sub = _changes.stream.listen((_) => out.add(_state));
        out.onCancel = sub.cancel;
      });

  void finish() {
    completed = true; // and `playing` stays true
    _changes.add(null);
  }

  @override
  Future<void> open(String p) async {
    path = p;
    ready = true;
    completed = false;
    _changes.add(null);
  }

  @override
  Future<void> play() async {
    playing = true;
    _changes.add(null);
  }

  @override
  Future<void> pause() async {
    playing = false;
    _changes.add(null);
  }

  @override
  Future<void> stop() async {
    playing = false;
    ready = false;
    _changes.add(null);
  }

  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> dispose() async {}
}

class Synth implements ClipSynthesizer {
  Completer<void>? gate;
  SpeechException? error;

  @override
  String get extension => 'mp3';
  @override
  String get variant => '';
  @override
  Future<Uint8List> synthesize(String text, VoiceInfo voice) async {
    await gate?.future;
    final e = error;
    if (e != null) throw e;
    return Uint8List.fromList(text.codeUnits);
  }
}

const _voice = VoiceInfo(engine: EngineKind.edge, id: 'v', name: 'V');
SpeechItem item(String k) => SpeechItem(text: k, voice: _voice, key: k);
Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 40));

void main() {
  late Directory dir;
  late List<FakePlayer> players;
  late Synth synth;
  late ClipSpeechBackend backend;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('aloud_clip');
    players = [];
    synth = Synth();
    backend = ClipSpeechBackend(
      kind: EngineKind.edge,
      synthesizer: synth,
      cache: AudioCache(dir),
      cacheLimitBytes: 1 << 20,
      newPlayer: () => (players..add(FakePlayer())).last,
    );
  });
  tearDown(() async {
    await backend.dispose();
    await dir.delete(recursive: true);
  });

  List<FakePlayer> sounding() => players.where((p) => p.sounding).toList();

  test('preloading into a finished player does not speak over the current sentence', () async {
    final first = backend.speak(item('a'), speed: 1);
    unawaited(backend.prefetch([item('b')]));
    await settle();
    expect(sounding(), hasLength(1));
    sounding().single.finish();
    await first;

    unawaited(backend.speak(item('b'), speed: 1));
    unawaited(backend.prefetch([item('c')]));
    await settle();
    expect(sounding(), hasLength(1));
    expect(sounding().single.path, endsWith('b.mp3'));
  });

  test('pausing while audio is being prepared keeps it silent until resumed', () async {
    synth.gate = Completer<void>();
    var started = false;
    unawaited(backend.speak(item('a'), speed: 1, onStart: () => started = true));
    await settle();
    await backend.pause();
    synth.gate!.complete();
    await settle();
    expect(sounding(), isEmpty);
    expect(started, isFalse);
    await backend.resume();
    await settle();
    expect(sounding(), hasLength(1));
    expect(started, isTrue);
  });

  test('stopping releases a sentence held by a pause', () async {
    await backend.pause();
    final spoken = backend.speak(item('a'), speed: 1);
    await settle();
    await backend.stop();
    expect(await spoken, SpeakOutcome.cancelled);
    expect(sounding(), isEmpty);
  });

  test('a voice that fails while paused does not start the fallback voice', () async {
    synth
      ..gate = Completer<void>()
      ..error = const SpeechException('down', failure: SpeechFailure.network);
    final device = ClipSpeechBackend(
      kind: EngineKind.system,
      synthesizer: Synth(),
      cache: AudioCache(dir),
      cacheLimitBytes: 1 << 20,
      newPlayer: () => (players..add(FakePlayer())).last,
    );
    final fallback = FallbackSpeechBackend(primary: backend, fallback: device, fallbackVoice: () => _voice);
    unawaited(fallback.speak(item('z'), speed: 1));
    await settle();
    await fallback.pause();
    synth.gate!.complete();
    await settle();
    expect(sounding(), isEmpty);
    await fallback.resume();
    await settle();
    expect(sounding(), hasLength(1));
    await fallback.stop();
  });
}
