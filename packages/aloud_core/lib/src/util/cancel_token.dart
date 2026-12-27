/// Cooperative cancellation for long operations (downloads, translation).
final class CancelToken {
  /// [also] lets one token follow others (e.g. "all waiters gave up").
  CancelToken([this._also]);

  final bool Function()? _also;
  bool _cancelled = false;
  bool get isCancelled => _cancelled || (_also?.call() ?? false);
  void cancel() => _cancelled = true;
}
