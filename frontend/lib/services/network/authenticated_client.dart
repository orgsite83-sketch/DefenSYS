import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../config/api_config.dart';
import 'api_http.dart';
import '../auth/auth_provider.dart';
import '../auth/jwt_utils.dart';
import '../app/data_refresh_provider.dart';
import '../session/session_expired.dart';
import 'protected_file_cache.dart';
import '../../navigation/workspace_http_context.dart';

final authenticatedHttpClientProvider = Provider<AuthenticatedHttpClient>((
  ref,
) {
  final client = AuthenticatedHttpClient(ref);
  ref.listen(authProvider, (previous, next) {
    if (previous?.user?['id'] != next.user?['id'] ||
        previous?.user?['role'] != next.user?['role'] ||
        (previous?.token == null) != (next.token == null)) {
      client.clearFileCache();
    }
  });
  ref.listen(dataRefreshProvider, (previous, next) {
    if (const [
      DataArea.repository,
      DataArea.grades,
      DataArea.deliverables,
      DataArea.weeklyReports,
      DataArea.documenter,
      DataArea.teams,
      DataArea.users,
      DataArea.academicPeriods,
    ].any((area) => previous?[area] != next[area])) {
      client.clearFileCache();
    }
  });
  ref.onDispose(client.clearFileCache);
  return client;
});

/// Central HTTP client: Bearer access, proactive + reactive refresh, session redirect.
class AuthenticatedHttpClient {
  AuthenticatedHttpClient(this._ref);

  final Ref _ref;
  final Map<String, Future<http.Response>> _pendingReads = {};
  final _fileCache = ProtectedFileCache();
  int _fileGeneration = 0;

  /// Also detach pending reads so an old download cannot satisfy a new version.
  void clearFileCache() {
    _fileGeneration++;
    _fileCache.clear();
    _pendingReads.clear();
  }

  /// Let a retry start a new read after its caller stopped waiting.
  void discardPendingReads() => _pendingReads.clear();

  Future<http.Response> _getShared(Uri uri, Map<String, String> headers) {
    // Share only concurrent reads with the same token and complete headers.
    // Completed responses are never cached, so a later visit always reads anew.
    final names = headers.keys.toList()..sort();
    final revisions = _ref.read(dataRefreshProvider);
    final key = jsonEncode([
      uri.toString(),
      for (final name in names) [name, headers[name]],
      for (final area in DataArea.values) revisions[area] ?? 0,
    ]);
    final pending = _pendingReads[key];
    if (pending != null) return pending;
    late final Future<http.Response> read;
    read = apiHttpClient.get(uri, headers: headers).whenComplete(() {
      if (identical(_pendingReads[key], read)) _pendingReads.remove(key);
    });
    _pendingReads[key] = read;
    return read;
  }

  Future<T> _write<T>(Future<T> Function() request) async {
    // A read made before or during a save cannot satisfy a post-save refresh.
    _pendingReads.clear();
    try {
      return await request();
    } finally {
      _pendingReads.clear();
    }
  }

  AuthNotifier get _auth => _ref.read(authProvider.notifier);

  bool get _isGuestPanelist => _auth.isGuestPanelist;

  Future<void> _onAuthFailure({
    SessionExpiredReason reason = SessionExpiredReason.refreshFailed,
  }) async {
    if (_auth.isLoggingOut) {
      throw SessionExpiredException(sessionExpiredMessageFor(reason), reason);
    }
    await _auth.handleSessionExpired(reason: reason);
    throw SessionExpiredException(sessionExpiredMessageFor(reason), reason);
  }

  Future<void> _ensureReady() async {
    var auth = _ref.read(authProvider);
    var attempts = 0;
    while (auth.isRestoring && attempts < 200) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      auth = _ref.read(authProvider);
      attempts++;
    }
    if (auth.isRestoring) {
      throw SessionExpiredException();
    }
  }

  Future<String?> _accessToken({bool allowRefresh = true}) async {
    await _ensureReady();
    var token = _ref.read(authProvider).token;
    if (allowRefresh && !_isGuestPanelist && shouldRefreshAccess(token)) {
      final outcome = await _renewSession();
      if (outcome == RefreshOutcome.rejected) {
        await _onAuthFailure(reason: SessionExpiredReason.refreshExpired);
      } else if (outcome == RefreshOutcome.unavailable &&
          shouldRefreshAccess(token, withinSeconds: 0)) {
        // Renewal failed for a reason that does not end the session, and the current token has
        // already expired: report it, but keep the user signed in.
        throw const SessionRefreshUnavailableException();
      }
      // Unavailable while the token is still valid: carry on with it.
      token = _ref.read(authProvider).token;
    }
    if (token == null || token.isEmpty) {
      await _onAuthFailure(reason: SessionExpiredReason.browserSessionEnded);
    }
    return token;
  }

  /// One refresh shared by every caller in the app (see [AuthNotifier.refreshSession]).
  Future<RefreshOutcome> _renewSession() async {
    if (_isGuestPanelist) return RefreshOutcome.rejected;
    return _auth.refreshSession(silent: true);
  }

  /// After a 401: true when a new token is in place. A rejection ends the session; a refresh that
  /// merely could not be completed (offline, server error) throws without signing the user out.
  Future<void> _renewAfterUnauthorized() async {
    final outcome = await _renewSession();
    if (outcome == RefreshOutcome.rejected) {
      await _onAuthFailure();
    } else if (outcome == RefreshOutcome.unavailable) {
      throw const SessionRefreshUnavailableException();
    }
  }

  Map<String, String> _authHeaders(String token, Map<String, String>? extra) {
    return {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
      ...?extra,
    };
  }

  Future<http.Response> _send(
    Future<http.Response> Function(Map<String, String> headers) request, {
    Map<String, String>? headers,
    bool retryOn401 = true,
  }) async {
    final token = await _accessToken();
    var response = await request(_authHeaders(token!, headers));

    if (response.statusCode == 401 && retryOn401) {
      await _renewAfterUnauthorized();
      final retryToken = _ref.read(authProvider).token;
      if (retryToken == null) {
        await _onAuthFailure();
      }
      response = await request(_authHeaders(retryToken!, headers));
      if (response.statusCode == 401) {
        await _onAuthFailure();
      }
    }

    return response;
  }

  Future<http.Response> get(Uri uri, {Map<String, String>? headers}) {
    final workspaceHeaders = currentWorkspaceHeaders(uri);
    uri = workspaceRequestUri(uri, workspaceHeaders);
    headers = {...?headers, ...workspaceHeaders};
    return _send((h) => _getShared(uri, h), headers: headers);
  }

  Future<http.Response> post(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) {
    final workspaceHeaders = currentWorkspaceHeaders(uri);
    uri = workspaceRequestUri(uri, workspaceHeaders);
    headers = {...?headers, ...workspaceHeaders};
    return _write(
      () => _send(
        (h) => apiHttpClient.post(uri, headers: h, body: body),
        headers: headers,
      ),
    );
  }

  Future<http.Response> put(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) {
    final workspaceHeaders = currentWorkspaceHeaders(uri);
    uri = workspaceRequestUri(uri, workspaceHeaders);
    headers = {...?headers, ...workspaceHeaders};
    return _write(
      () => _send(
        (h) => apiHttpClient.put(uri, headers: h, body: body),
        headers: headers,
      ),
    );
  }

  Future<http.Response> patch(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) {
    final workspaceHeaders = currentWorkspaceHeaders(uri);
    uri = workspaceRequestUri(uri, workspaceHeaders);
    headers = {...?headers, ...workspaceHeaders};
    return _write(
      () => _send(
        (h) => apiHttpClient.patch(uri, headers: h, body: body),
        headers: headers,
      ),
    );
  }

  Future<http.Response> delete(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
  }) {
    final workspaceHeaders = currentWorkspaceHeaders(uri);
    uri = workspaceRequestUri(uri, workspaceHeaders);
    headers = {...?headers, ...workspaceHeaders};
    return _write(
      () => _send(
        (h) => apiHttpClient.delete(uri, headers: h, body: body),
        headers: headers,
      ),
    );
  }

  /// Returns headers with a valid Bearer token for multipart / PDF viewers.
  Future<Map<String, String>> authHeaders({Map<String, String>? extra}) async {
    final token = await _accessToken();
    return _authHeaders(token!, extra);
  }

  /// Fetches file bytes from [fileRef] via the authenticated media proxy.
  Future<Uint8List> fetchAuthenticatedFile(String fileRef) async {
    // Cached documents still require a live local session. Refreshing an access
    // token does not invalidate bytes; logout/account and file changes do.
    await _accessToken();
    final url = ApiConfig.authenticatedMediaUrl(fileRef);
    // Guest invitations have short-lived, server-scoped access; keep their
    // existing authorization check on every opening.
    final cacheAllowed = !_isGuestPanelist;
    final cacheKey = '$url:${jsonEncode(currentWorkspaceHeaders(Uri.parse(url)))}';
    final cached = cacheAllowed ? _fileCache.get(cacheKey) : null;
    if (cached != null) return cached;
    final generation = _fileGeneration;
    final response = await get(
      Uri.parse(url),
    ).timeout(const Duration(minutes: 2));
    if (response.statusCode != 200) {
      throw Exception('Failed to load file (${response.statusCode})');
    }
    final bytes = response.bodyBytes;
    if (cacheAllowed && generation == _fileGeneration) _fileCache.put(cacheKey, bytes);
    return bytes;
  }

  /// Same-origin HTML media uses a short-lived HttpOnly grant, never a URL JWT.
  /// Null means the server has not enabled progressive playback yet.
  Future<int?> prepareMediaSession() async {
    final response = await post(
      Uri.parse('${ApiConfig.baseUrl}/media/session/'),
    ).timeout(const Duration(seconds: 20));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw Exception('Could not authorize playback (${response.statusCode}).');
    }
    return (jsonDecode(response.body) as Map)['expires_in'] as int;
  }

  Future<http.StreamedResponse> sendAuthenticated(
    http.BaseRequest request, {
    bool retryOn401 = true,
  }) {
    request.headers.addAll(currentWorkspaceHeaders(request.url));
    if (request.method == 'GET' || request.method == 'HEAD') {
      return _sendAuthenticated(request, retryOn401: retryOn401);
    }
    return _write(() => _sendAuthenticated(request, retryOn401: retryOn401));
  }

  Future<http.StreamedResponse> _sendAuthenticated(
    http.BaseRequest request, {
    required bool retryOn401,
  }) async {
    await _ensureReady();
    var token = await _accessToken();
    request.headers['Authorization'] = 'Bearer $token';

    var streamed = await apiHttpClient.send(request);
    if (streamed.statusCode != 401 || !retryOn401) {
      return streamed;
    }

    // This response is discarded on retry; release its stream/write guard.
    await streamed.stream.drain<void>();

    await _renewAfterUnauthorized();
    token = _ref.read(authProvider).token;
    if (token == null) {
      await _onAuthFailure();
    }
    request.headers['Authorization'] = 'Bearer $token';
    streamed = await apiHttpClient.send(request);
    if (streamed.statusCode == 401) {
      await streamed.stream.drain<void>();
      await _onAuthFailure();
    }
    return streamed;
  }
}

/// Decode helper for providers (no logging).
Map<String, dynamic>? decodeJsonMap(String body) {
  final trimmed = body.trimLeft();
  if (trimmed.isEmpty) return null;
  try {
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}
