/// Why the user was signed out (for login banner copy).
enum SessionExpiredReason {
  accessExpired,
  refreshExpired,
  refreshFailed,
  browserSessionEnded,
}

/// Result of renewing the access token.
enum RefreshOutcome {
  /// A new access token is in place.
  renewed,

  /// The server rejected the refresh token: the session is really over.
  rejected,

  /// The server could not be reached or failed (offline, 5xx, rate limit). The refresh token may
  /// still be valid, so the session must NOT end.
  unavailable,
}

/// Thrown when a request could not run because the session could not be renewed right now, but
/// the session itself is still valid. Unlike [SessionExpiredException] it never signs the user out.
class SessionRefreshUnavailableException implements Exception {
  const SessionRefreshUnavailableException([
    this.message =
        'We could not reach the server to renew your session. '
        'Check your connection and try again.',
  ]);

  final String message;

  @override
  String toString() => message;
}

/// Thrown when refresh failed and the app is redirecting to login.
class SessionExpiredException implements Exception {
  SessionExpiredException([this.message, this.reason]);

  final String? message;
  final SessionExpiredReason? reason;

  @override
  String toString() => message ?? sessionExpiredMessageFor(reason);
}

String sessionExpiredMessageFor(SessionExpiredReason? reason) {
  switch (reason) {
    case SessionExpiredReason.accessExpired:
      return 'Your sign-in timed out after 8 hours of inactivity. Please sign in again.';
    case SessionExpiredReason.refreshExpired:
      return 'You were signed out after 7 days without activity (Remember me) '
          'or 12 hours (standard login). Please sign in again.';
    case SessionExpiredReason.browserSessionEnded:
      return 'This browser session ended. Sign in again '
          '(use Remember me to stay signed in across restarts for up to 7 days).';
    case SessionExpiredReason.refreshFailed:
    case null:
      return 'We could not renew your session. Please sign in again.';
  }
}
