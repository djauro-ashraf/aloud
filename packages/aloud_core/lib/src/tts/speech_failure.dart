/// Why a neural voice could not produce audio.
enum SpeechFailure {
  /// The service rejected the credentials.
  auth,

  /// No key, region or model has been set up.
  notConfigured,
  network,
  timeout,
  rateLimit,
  voiceUnavailable,
  badRequest,

  /// The service itself failed (5xx).
  service,

  /// Audio arrived cut off or empty. It is never played or cached.
  incompleteAudio,
  other;

  /// The same request may well succeed if tried again.
  bool get isTransient => switch (this) {
        network || timeout || rateLimit || service || incompleteAudio || other => true,
        auth || notConfigured || voiceUnavailable || badRequest => false,
      };

  /// Nothing will change until the user changes a setting.
  bool get needsSettings => this == auth || this == notConfigured;
}

/// Bounded exponential backoff.
final class RetryPolicy {
  const RetryPolicy({
    this.maxAttempts = 3,
    this.baseDelay = const Duration(milliseconds: 500),
    this.maxDelay = const Duration(seconds: 8),
  });

  final int maxAttempts;
  final Duration baseDelay;
  final Duration maxDelay;

  /// How long to wait after failed attempt number [attempt] (from 1) before
  /// trying again, or null to give up. A server-requested [retryAfter] longer
  /// than [maxDelay] is not waited out here.
  Duration? delayAfter(int attempt, SpeechFailure failure, {Duration? retryAfter}) {
    if (!failure.isTransient || attempt >= maxAttempts) return null;
    if (retryAfter != null) return retryAfter > maxDelay ? null : retryAfter;
    final backoff = baseDelay * (1 << (attempt - 1));
    return backoff > maxDelay ? maxDelay : backoff;
  }
}
