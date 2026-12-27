import 'dart:io';
import 'dart:typed_data';

import 'package:aloud/features/listen/engines/audio_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('aloud_cache'));
  tearDown(() async => dir.delete(recursive: true));

  Uint8List bytes(int n) => Uint8List(n)..fillRange(0, n, 1);

  Future<File> put(AudioCache cache, String key, int size, int ageMinutes) async {
    final f = await cache.store(key, 'mp3', bytes(size));
    await f.setLastModified(DateTime.now().subtract(Duration(minutes: ageMinutes)));
    return f;
  }

  test('a trim that finds nothing to delete still resets the schedule', () async {
    final cache = AudioCache(dir, trimEvery: 3);
    await cache.store('a', 'mp3', bytes(10));
    expect(cache.shouldTrim, isTrue, reason: 'first write of a run tidies up');
    await cache.trim(1 << 20);
    for (final k in ['b', 'c']) {
      await cache.store(k, 'mp3', bytes(10));
      expect(cache.shouldTrim, isFalse);
    }
    await cache.store('d', 'mp3', bytes(10));
    expect(cache.shouldTrim, isTrue);
  });

  test('evicts the least recently used but never a pinned clip', () async {
    final cache = AudioCache(dir);
    final oldest = await put(cache, 'oldest', 100, 30);
    final older = await put(cache, 'older', 100, 20);
    final newer = await put(cache, 'newer', 100, 10);
    cache.pin(oldest);
    await cache.trim(250);
    expect(oldest.existsSync(), isTrue);
    expect(older.existsSync(), isFalse);
    expect(newer.existsSync(), isTrue);
    cache.unpin(oldest);
    await cache.trim(150);
    expect(oldest.existsSync(), isFalse);
  });

  test('clear() leaves the clip being played', () async {
    final cache = AudioCache(dir);
    final playing = await put(cache, 'playing', 10, 1);
    final idle = await put(cache, 'idle', 10, 1);
    cache.pin(playing);
    await cache.clear();
    expect(playing.existsSync(), isTrue);
    expect(idle.existsSync(), isFalse);
  });

  test('removes abandoned temp files and ignores them when measuring', () async {
    final cache = AudioCache(dir);
    final leftover = File(p.join(dir.path, 'x.mp3.7.part'))..writeAsBytesSync(bytes(500));
    await cache.store('a', 'mp3', bytes(10));
    await cache.trim(1 << 20);
    expect(leftover.existsSync(), isFalse);
    expect(await cache.sizeBytes(), 10);
  });

  test('concurrent writes, trims and lookups neither fail nor leave partial files', () async {
    final cache = AudioCache(dir);
    await Future.wait([
      for (var i = 0; i < 60; i++) cache.store('k${i % 20}', 'mp3', bytes(100)),
      for (var i = 0; i < 5; i++) cache.trim(1000),
      for (var i = 0; i < 20; i++) cache.lookup('k$i', 'mp3'),
    ]);
    await cache.trim(1000);
    final left = dir.listSync().whereType<File>().toList();
    expect(left.where((f) => f.path.endsWith('.part')), isEmpty);
    expect(left.every((f) => f.lengthSync() == 100), isTrue);
    expect(await cache.sizeBytes(), lessThanOrEqualTo(1000));
  });

  test('trim and sizeBytes tolerate a missing or concurrently deleted directory', () async {
    final missing = Directory(p.join(dir.path, 'gone'));
    final cache = AudioCache(missing);
    await cache.trim(1000);
    expect(await cache.sizeBytes(), 0);
  });
}
