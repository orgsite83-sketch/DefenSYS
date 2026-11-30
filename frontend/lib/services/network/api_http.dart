import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import '../updates/update_activity.dart';

/// Longest an API request may wait for the server to start answering. Without a limit a stalled
/// connection leaves a screen loading forever. Uploads (multipart) are given more time.
/// [Duration.zero] disables the limit; tests that install a client start with it disabled so a
/// deliberately stalled request does not leave a pending timer behind.
const Duration _defaultApiTimeout = Duration(seconds: 120);
@visibleForTesting
Duration apiRequestTimeout = _defaultApiTimeout;
const Duration _uploadTimeout = Duration(minutes: 10);

http.Client _apiHttpClient = _ActivityClient(http.Client());

class _ActivityClient extends http.BaseClient {
  _ActivityClient(this.inner);
  final http.Client inner;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final writing = ![
      'GET',
      'HEAD',
      'OPTIONS',
    ].contains(request.method.toUpperCase());
    final limit = request is http.MultipartRequest ? _uploadTimeout : apiRequestTimeout;
    Future<http.StreamedResponse> sendWithinLimit() => limit == Duration.zero
        ? inner.send(request)
        : inner.send(request).timeout(
            limit,
            onTimeout: () => throw TimeoutException(
              'The server took too long to respond. Check your connection and try again.',
              limit,
            ),
          );
    if (!writing) return sendWithinLimit();
    apiWriteActivity.value++;
    try {
      final response = await sendWithinLimit();
      Stream<List<int>> tracked() async* {
        try {
          yield* response.stream;
        } finally {
          apiWriteActivity.value--;
        }
      }

      return http.StreamedResponse(
        tracked(),
        response.statusCode,
        contentLength: response.contentLength,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    } catch (_) {
      apiWriteActivity.value--;
      rethrow;
    }
  }

  @override
  void close() => inner.close();
}

/// Shared HTTP client for API providers (replaceable in tests).
http.Client get apiHttpClient => _apiHttpClient;

@visibleForTesting
void setApiHttpClientForTesting(http.Client client) {
  apiRequestTimeout = Duration.zero;
  _apiHttpClient = _ActivityClient(client);
}

@visibleForTesting
void resetApiHttpClientForTesting() {
  apiRequestTimeout = _defaultApiTimeout;
  _apiHttpClient = _ActivityClient(http.Client());
}
