import 'dart:async';
import 'dart:io';

import 'package:aloud_core/aloud_core.dart';

import 'audio_cache.dart';
import 'speech_backend.dart';

/// The part of an audio player [ClipSpeechBackend] uses. It behaves as
/// `just_audio` does, including that a player stays "playing" after its clip
/// ends.
abstract interface class ClipPlayer {
  bool get playing;

  /// The current state on listen, then every change.
  Stream<({bool playing, bool ready, bool completed})> get states;

  /// Loads a file; a player that is "playing" starts it at once. Throws
  /// [ClipPlayerException] if the file cannot be played.
  Future<void> open(String path);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> setSpeed(double speed);
  Future<void> dispose();
}

final class ClipPlayerException implements Exception {
  const ClipPlayerException(this.message);
  final String message;
}

class _Slot {
  _Slot(this.player);

  final ClipPlayer player;
  String? key;
  Future<void>? loading;

  /// The clip the player currently has open; pinned in the cache.
  File? file;
}

/// Speaks by synthesising clips (cache-first) and playing them with two
/// alternating players.
///
/// While one player speaks sentence N, the other already has sentence N+1
/// loaded, so sentence boundaries have no audible gap. Synthesis runs ahead
/// of playback ([prefetch]), hiding network/CPU latency.
final class ClipSpeechBackend implements SpeechBackend {
  ClipSpeechBackend({
    required this.kind,
    required ClipSynthesizer synthesizer,
    required this._cache,
    required this.cacheLimitBytes,
    required ClipPlayer Function() newPlayer,
  })  : _synth = synthesizer,
        _slots = [_Slot(newPlayer()), _Slot(newPlayer())];

  @override
  final EngineKind kind;
  final ClipSynthesizer _synth;
  final AudioCache _cache;
  final int cacheLimitBytes;

  final List<_Slot> _slots;
  _Slot? _active;

  /// Holds a clip that becomes ready while playback is paused.
  final _gate = PlayGate();
  final _inflight = <String, Future<File>>{};
  int _prefetchGen = 0;
  int _epoch = 0;
  Completer<SpeakOutcome>? _playing;
  bool _disposed = false;

  @override
  bool get pausesInPlace => true;

  /// Cache identity: what is said, by whom, and with which synthesis settings.
  String _keyOf(SpeechItem item) {
    final variant = _synth.variant;
    return variant.isEmpty ? item.key : Hashing.hex64('${item.key}|$variant');
  }

  Future<File> _file(SpeechItem item) {
    final key = _keyOf(item);
    return _inflight[key] ??= () async {
      try {
        final cached = await _cache.lookup(key, _synth.extension);
        if (cached != null) return cached;
        final bytes = await _synth.synthesize(item.text, item.voice);
        final f = await _cache.store(key, _synth.extension, bytes);
        if (_cache.shouldTrim) unawaited(_cache.trim(cacheLimitBytes));
        return f;
      } finally {
        // A block body: returning the removed future would re-raise its error
        // where nothing is listening.
        unawaited(Future<void>.microtask(() {
          _inflight.remove(key);
        }));
      }
    }();
  }

  /// Opens [file] in [slot]'s player, protecting it from eviction meanwhile.
  Future<void> _open(_Slot slot, File file) async {
    // A player that finished still counts as playing, and would start the new
    // clip immediately, on top of the sentence being spoken.
    if (slot.player.playing) await slot.player.pause();
    _cache.pin(file);
    final previous = slot.file;
    slot.file = file;
    if (previous != null) _cache.unpin(previous);
    await slot.player.open(file.path);
  }

  _Slot get _idle => _slots.firstWhere((s) => !identical(s, _active), orElse: () => _slots.first);

  @override
  Future<void> prefetch(List<SpeechItem> upcoming) async {
    final gen = ++_prefetchGen;
    for (var i = 0; i < upcoming.length; i++) {
      if (gen != _prefetchGen || _disposed) return;
      try {
        final file = await _file(upcoming[i]);
        if (i == 0 && gen == _prefetchGen && !_disposed) await _preload(upcoming[0], file);
      } catch (_) {
        // The failure surfaces when the item is actually spoken; the rest of
        // the queue would only repeat it.
        return;
      }
    }
  }

  Future<void> _preload(SpeechItem item, File file) async {
    final slot = _idle;
    final key = _keyOf(item);
    if (slot.key == key) return;
    await slot.loading;
    if (slot.key == key || identical(slot, _active)) return;
    slot.key = null;
    final load = _open(slot, file).then<void>((_) => slot.key = key);
    slot.loading = load.catchError((Object _) => slot.key = null);
    await slot.loading;
  }

  @override
  Future<void> renderAhead(
    List<SpeechItem> items, {
    void Function(int done)? onProgress,
    bool Function()? isCancelled,
  }) async {
    for (var i = 0; i < items.length; i++) {
      if (_disposed || (isCancelled?.call() ?? false)) return;
      for (var waits = 0;; waits++) {
        try {
          await _file(items[i]); // throws SpeechException on failure
          break;
        } on SpeechException catch (e) {
          // A whole chapter runs into per-minute limits; wait rather than give up.
          if (e.failure != SpeechFailure.rateLimit || waits >= 5) rethrow;
          var seconds = (e.retryAfter?.inSeconds ?? 20).clamp(1, 60);
          while (seconds-- > 0) {
            if (_disposed || (isCancelled?.call() ?? false)) return;
            await Future<void>.delayed(const Duration(seconds: 1));
          }
        }
      }
      onProgress?.call(i + 1);
    }
  }

  @override
  Future<SpeakOutcome> speak(SpeechItem item, {required double speed, void Function()? onStart}) async {
    final epoch = _epoch;
    final key = _keyOf(item);
    // Claim a preloaded player before anything asynchronous, so preloading
    // the next sentence cannot take it.
    var slot = _slots.where((s) => s.key == key).firstOrNull;
    if (slot != null) _active = slot;
    final File file;
    try {
      file = await _file(item);
    } on SpeechException {
      rethrow;
    } catch (e) {
      throw SpeechException('Could not prepare audio: $e');
    }
    if (epoch != _epoch || _disposed) return SpeakOutcome.cancelled;

    slot = _slots.where((s) => s.key == key).firstOrNull ?? _idle;
    _active = slot;
    await slot.loading;
    if (epoch != _epoch) return SpeakOutcome.cancelled;

    try {
      if (slot.key != key) {
        slot.key = null;
        await _open(slot, file);
        slot.key = key;
      }
      await slot.player.setSpeed(speed);
    } on ClipPlayerException catch (e) {
      // A corrupt cache entry must never wedge playback: drop it and report.
      unawaited(file.delete().catchError((Object _) => file));
      throw SpeechException('Audio could not be played (${e.message}).');
    }
    // Paused while this was being prepared: wait to be resumed.
    await _gate.wait();
    if (epoch != _epoch) return SpeakOutcome.cancelled;

    final done = Completer<SpeakOutcome>();
    _playing = done;
    var started = false;
    final sub = slot.player.states.listen((s) {
      if (s.completed) {
        if (!done.isCompleted) done.complete(SpeakOutcome.completed);
      } else if (!started && s.playing && s.ready) {
        started = true;
        onStart?.call();
      }
    });
    try {
      unawaited(slot.player.play());
      return await done.future;
    } finally {
      await sub.cancel();
      slot.key = null;
      if (identical(_playing, done)) _playing = null;
    }
  }

  @override
  Future<void> pause() async {
    _gate.pause();
    await _active?.player.pause();
  }

  @override
  Future<void> resume() async {
    _gate.open();
    // Continue a clip already under way; one held at the gate starts itself.
    final p = _active?.player;
    if (_playing != null && p != null) unawaited(p.play());
  }

  @override
  Future<void> stop() async {
    _epoch++;
    _prefetchGen++;
    _gate.open();
    final playing = _playing;
    if (playing != null && !playing.isCompleted) playing.complete(SpeakOutcome.cancelled);
    for (final s in _slots) {
      if (identical(s, _active)) {
        await s.player.stop();
        s.key = null;
      }
    }
  }

  @override
  Future<void> setSpeed(double speed) async {
    for (final s in _slots) {
      await s.player.setSpeed(speed);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await stop();
    for (final s in _slots) {
      await s.player.dispose();
      final file = s.file;
      if (file != null) _cache.unpin(file);
      s.file = null;
    }
  }
}
