import 'dart:async';

import 'translation_exception.dart';

/// The platform side of on-device translation models.
abstract interface class ModelBackend {
  Future<bool> isDownloaded(String language);

  /// Completes once the model is installed; throws [TranslationException].
  Future<void> download(String language);
  Future<void> delete(String language);
}

enum ModelState { notDownloaded, downloading, downloaded, failed }

final class ModelStatus {
  const ModelStatus(this.state, [this.error]);
  final ModelState state;
  final String? error;
}

/// Tracks which language models are installed.
///
/// Concurrent requests for one model share a single download, and a model
/// known to be present is not asked about again for every batch. ML Kit
/// reports no download progress, so none is invented.
final class ModelStore {
  ModelStore(this._backend, {this.timeout = const Duration(minutes: 3)});

  final ModelBackend _backend;
  final Duration timeout;

  final _status = <String, ModelStatus>{};
  final _downloads = <String, Future<void>>{};
  final _changes = StreamController<String>.broadcast();

  /// Emits a language code whenever its status changes.
  Stream<String> get changes => _changes.stream;

  ModelStatus statusOf(String language) => _status[language] ?? const ModelStatus(ModelState.notDownloaded);

  void _set(String language, ModelState state, [String? error]) {
    _status[language] = ModelStatus(state, error);
    _changes.add(language);
  }

  /// Asks the platform unless the model is already known to be installed.
  Future<bool> isDownloaded(String language) async {
    if (_downloads.containsKey(language)) return false;
    if (statusOf(language).state == ModelState.downloaded) return true;
    final present = await _backend.isDownloaded(language);
    if (_downloads.containsKey(language)) return false;
    if (present) {
      _set(language, ModelState.downloaded);
    } else if (statusOf(language).state != ModelState.failed) {
      _set(language, ModelState.notDownloaded);
    }
    return present;
  }

  /// Installs the model if needed. Safe to call again after a failure.
  Future<void> ensure(String language) {
    // The block body matters: returning remove()'s result would make the
    // future wait for itself.
    return _downloads[language] ??= _install(language).whenComplete(() {
      _downloads.remove(language);
    });
  }

  Future<void> _install(String language) async {
    if (statusOf(language).state == ModelState.downloaded) return;
    try {
      if (await _backend.isDownloaded(language)) {
        _set(language, ModelState.downloaded);
        return;
      }
      _set(language, ModelState.downloading);
      await _backend.download(language).timeout(timeout);
      _set(language, ModelState.downloaded);
    } on TimeoutException {
      const message = 'The language download is taking too long. Check your connection and try again.';
      _set(language, ModelState.failed, message);
      throw const TranslationException(message, kind: TranslationFailure.timeout);
    } on TranslationException catch (e) {
      _set(language, ModelState.failed, e.message);
      rethrow;
    }
  }

  Future<void> delete(String language) async {
    if (_downloads.containsKey(language)) {
      throw const TranslationException('This language is still downloading.');
    }
    await _backend.delete(language);
    _set(language, ModelState.notDownloaded);
  }

  /// Drops the remembered state, so the next request asks the platform again.
  void forget(String language) => _status.remove(language);

  Future<void> dispose() => _changes.close();
}
