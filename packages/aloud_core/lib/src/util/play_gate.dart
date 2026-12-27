import 'dart:async';

/// Holds back audio that finishes preparing while playback is paused.
///
/// Pausing a player only affects what it is already playing: without this, a
/// clip still being synthesised would start speaking after the user paused.
final class PlayGate {
  Completer<void>? _closed;

  bool get isPaused => _closed != null;

  void pause() => _closed ??= Completer<void>();

  /// On resume, and on stop so that nothing is left waiting.
  void open() {
    _closed?.complete();
    _closed = null;
  }

  Future<void> wait() => _closed?.future ?? Future<void>.value();
}
