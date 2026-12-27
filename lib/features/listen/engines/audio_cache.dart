import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Disk cache of synthesised sentences, keyed by content hash.
///
/// One cache serves every engine and every document: if two books contain the
/// same sentence read by the same voice, it is synthesised once. Playback
/// speed is *not* part of the key (speed is applied at playback), so changing
/// speed never invalidates anything.
///
/// Eviction never touches a clip that is being written or is [pin]ned by a
/// player.
final class AudioCache {
  AudioCache(this.dir, {this.trimEvery = 50});

  final Directory dir;

  /// Writes between maintenance passes.
  final int trimEvery;

  // Starts one short so the first write of a run tidies up leftovers and
  // applies a limit that was lowered since last time.
  late int _writesSinceTrim = trimEvery - 1;
  int _sequence = 0;
  final _writing = <String>{};
  final _pinned = <String, int>{};
  Future<void>? _trimming;

  File _file(String key, String ext) => File(p.join(dir.path, '$key.$ext'));

  /// Returns the cached file and marks it recently used, or `null`.
  Future<File?> lookup(String key, String ext) async {
    final f = _file(key, ext);
    try {
      if (await f.exists() && await f.length() > 0) {
        await f.setLastModified(DateTime.now());
        return f;
      }
    } on FileSystemException {
      // Treat unreadable entries as a miss.
    }
    return null;
  }

  /// Atomically stores [bytes] (write to temp, then rename) so a crash can
  /// never leave a half-written clip that would later play as garbage.
  Future<File> store(String key, String ext, Uint8List bytes) async {
    await dir.create(recursive: true);
    // Unique per write: two players may synthesise the same sentence at once.
    final tmp = File(p.join(dir.path, '$key.$ext.${_sequence++}.part'));
    final dest = _file(key, ext);
    _writing.add(tmp.path);
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(dest.path);
    } on FileSystemException {
      await _delete(tmp);
      rethrow;
    } finally {
      _writing.remove(tmp.path);
    }
    _writesSinceTrim++;
    return dest;
  }

  /// Protects [file] from eviction until [unpin] is called as many times.
  void pin(File file) => _pinned.update(file.path, (n) => n + 1, ifAbsent: () => 1);

  void unpin(File file) {
    final n = _pinned[file.path];
    if (n == null) return;
    if (n <= 1) {
      _pinned.remove(file.path);
    } else {
      _pinned[file.path] = n - 1;
    }
  }

  Future<List<(File, FileStat)>> _entries() async {
    final out = <(File, FileStat)>[];
    try {
      if (!await dir.exists()) return out;
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        final stat = await e.stat();
        // It may have been removed or renamed since it was listed.
        if (stat.type == FileSystemEntityType.file) out.add((e, stat));
      }
    } on FileSystemException {
      // Directory removed or unavailable concurrently; return what we have.
    }
    return out;
  }

  Future<void> _delete(File f) async {
    try {
      await f.delete();
    } on FileSystemException {
      // Already gone.
    }
  }

  Future<int> sizeBytes() async => (await _entries()).fold<int>(0, (sum, e) => sum + e.$2.size);

  /// Deletes least-recently-used clips until the cache is below 80% of
  /// [maxBytes]. Concurrent calls share one pass.
  Future<void> trim(int maxBytes) {
    return _trimming ??= _trim(maxBytes).whenComplete(() {
      _trimming = null;
    });
  }

  Future<void> _trim(int maxBytes) async {
    // Reset whether or not anything needs deleting, otherwise every later
    // write would scan the whole directory again.
    _writesSinceTrim = 0;
    final clips = <(File, FileStat)>[];
    var total = 0;
    for (final (file, stat) in await _entries()) {
      if (file.path.endsWith('.part')) {
        if (!_writing.contains(file.path)) await _delete(file);
        continue;
      }
      total += stat.size;
      clips.add((file, stat));
    }
    if (total <= maxBytes) return;
    clips.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    final target = (maxBytes * 0.8).floor();
    for (final (file, stat) in clips) {
      if (total <= target) break;
      if (_pinned.containsKey(file.path)) continue;
      await _delete(file);
      total -= stat.size;
    }
  }

  /// Whether enough writes happened that a trim is worthwhile.
  bool get shouldTrim => _writesSinceTrim >= trimEvery && _trimming == null;

  Future<void> clear() async {
    for (final (file, _) in await _entries()) {
      if (_pinned.containsKey(file.path) || _writing.contains(file.path)) continue;
      await _delete(file);
    }
    await dir.create(recursive: true);
  }
}
