import 'package:aloud_core/aloud_core.dart';

import 'speech_backend.dart';

/// Wraps a primary engine with an automatic fallback (normally the device
/// voice) so listening never just stops because Wi-Fi dropped or a model
/// failed.
///
/// After [failureThreshold] consecutive failures the primary is considered
/// unhealthy and skipped for [cooldown], which avoids paying a slow timeout
/// on every sentence while offline.
final class FallbackSpeechBackend implements SpeechBackend, SpokenOffsetSource {
  FallbackSpeechBackend({
    required this._primary,
    required this._fallback,
    required this._fallbackVoice,
    this.onFallback,
    this.failureThreshold = 2,
    this.cooldown = const Duration(seconds: 60),
    this.disposeFallback = true,
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now;

  final SpeechBackend _primary;
  final SpeechBackend _fallback;
  final VoiceInfo Function() _fallbackVoice;
  final void Function(String reason)? onFallback;
  final int failureThreshold;
  final Duration cooldown;

  /// Set to false when the fallback is shared and owned elsewhere (the
  /// system TTS plugin allows only one live instance).
  final bool disposeFallback;
  final DateTime Function() _clock;

  late SpeechBackend _current = _primary;
  int _failures = 0;
  DateTime? _unhealthyUntil;

  /// Set by a failure that waiting cannot fix (bad or missing key). The
  /// factory builds a new backend when those settings change.
  bool _needsSettings = false;

  /// A pause during a failing attempt must hold the fallback voice too.
  final _gate = PlayGate();
  int _epoch = 0;

  @override
  EngineKind get kind => _primary.kind;

  @override
  bool get pausesInPlace => _current.pausesInPlace;

  /// Word positions exist only while the device voice is the one speaking
  /// (the usual fallback); the primary neural engine reports none.
  @override
  Stream<int> get spokenOffsets => switch (_fallback) {
        final SpokenOffsetSource source => source.spokenOffsets,
        _ => const Stream<int>.empty(),
      };

  bool get _primaryHealthy {
    if (_needsSettings) return false;
    final until = _unhealthyUntil;
    if (until == null) return true;
    if (_clock().isAfter(until)) {
      _unhealthyUntil = null;
      _failures = 0;
      return true;
    }
    return false;
  }

  @override
  Future<void> prefetch(List<SpeechItem> upcoming) async {
    if (_primaryHealthy) await _primary.prefetch(upcoming);
  }

  @override
  Future<void> renderAhead(
    List<SpeechItem> items, {
    void Function(int done)? onProgress,
    bool Function()? isCancelled,
  }) =>
      _primary.renderAhead(items, onProgress: onProgress, isCancelled: isCancelled);

  @override
  Future<SpeakOutcome> speak(SpeechItem item, {required double speed, void Function()? onStart}) async {
    final epoch = _epoch;
    if (_primaryHealthy) {
      _current = _primary;
      try {
        final outcome = await _primary.speak(item, speed: speed, onStart: onStart);
        _failures = 0;
        return outcome;
      } on SpeechException catch (e) {
        _failures++;
        _needsSettings = e.failure.needsSettings;
        if (e.retryable == false || _failures >= failureThreshold) {
          _unhealthyUntil = _clock().add(cooldown);
        }
        onFallback?.call(e.message);
      }
    }
    await _gate.wait();
    if (epoch != _epoch) return SpeakOutcome.cancelled;
    _current = _fallback;
    final voice = _fallbackVoice();
    return _fallback.speak(
      SpeechItem(text: item.text, voice: voice, key: item.key),
      speed: speed,
      onStart: onStart,
    );
  }

  @override
  Future<void> pause() {
    _gate.pause();
    return _current.pause();
  }

  @override
  Future<void> resume() {
    _gate.open();
    return _current.resume();
  }

  @override
  Future<void> stop() async {
    _epoch++;
    _gate.open();
    await _primary.stop();
    await _fallback.stop();
  }

  @override
  Future<void> setSpeed(double speed) async {
    await _primary.setSpeed(speed);
    await _fallback.setSpeed(speed);
  }

  @override
  Future<void> dispose() async {
    await _primary.dispose();
    if (disposeFallback) await _fallback.dispose();
  }
}
