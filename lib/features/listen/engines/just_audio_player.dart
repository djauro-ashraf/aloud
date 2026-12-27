import 'package:just_audio/just_audio.dart';

import 'clip_backend.dart';

/// [ClipPlayer] on `just_audio`.
final class JustAudioClipPlayer implements ClipPlayer {
  final _player = AudioPlayer();

  @override
  bool get playing => _player.playing;

  @override
  Stream<({bool playing, bool ready, bool completed})> get states => _player.playerStateStream.map(
        (s) => (
          playing: s.playing,
          ready: s.processingState == ProcessingState.ready,
          completed: s.processingState == ProcessingState.completed,
        ),
      );

  @override
  Future<void> open(String path) async {
    try {
      await _player.setFilePath(path);
    } on PlayerException catch (e) {
      throw ClipPlayerException(e.message ?? 'unknown error');
    }
  }

  @override
  Future<void> play() => _player.play();
  @override
  Future<void> pause() => _player.pause();
  @override
  Future<void> stop() => _player.stop();
  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);
  @override
  Future<void> dispose() => _player.dispose();
}
