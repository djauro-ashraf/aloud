/// A native translator for one language pair.
abstract interface class PairTranslator {
  Future<String> translate(String text);
  Future<void> close();
}

final class _Entry {
  _Entry(this.from, this.to, this.translator);
  final String from;
  final String to;
  final PairTranslator translator;
  int users = 0;
  bool retired = false;
}

/// Keeps a few translators alive, closing the least recently used one.
/// A translator is never closed while a caller is still using it.
final class TranslatorPool {
  TranslatorPool(this._create, {this.capacity = 2});

  final PairTranslator Function(String from, String to) _create;
  final int capacity;

  /// Insertion order is usage order, oldest first.
  final _entries = <String, _Entry>{};

  int get size => _entries.length;

  Future<T> use<T>(String from, String to, Future<T> Function(PairTranslator translator) body) async {
    final key = '$from>$to';
    final entry = _entries.remove(key) ?? _Entry(from, to, _create(from, to));
    _entries[key] = entry;
    entry.users++;
    try {
      return await body(entry.translator);
    } finally {
      entry.users--;
      if (entry.retired && entry.users == 0) await _close(entry);
      await _trim();
    }
  }

  Future<void> _trim() async {
    while (_entries.length > capacity) {
      final idle = _entries.entries.where((e) => e.value.users == 0).firstOrNull;
      if (idle == null) return;
      _entries.remove(idle.key);
      await _close(idle.value);
    }
  }

  /// Retires translators that involve a language (e.g. its model was deleted).
  Future<void> evict(bool Function(String from, String to) test) async {
    final doomed = _entries.entries.where((e) => test(e.value.from, e.value.to)).toList();
    for (final e in doomed) {
      _entries.remove(e.key);
      if (e.value.users == 0) {
        await _close(e.value);
      } else {
        e.value.retired = true;
      }
    }
  }

  Future<void> dispose() => evict((_, _) => true);

  Future<void> _close(_Entry entry) async {
    try {
      await entry.translator.close();
    } on Exception {
      // Closing is best effort; the engine may already be gone.
    }
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull {
    final it = iterator;
    return it.moveNext() ? it.current : null;
  }
}
