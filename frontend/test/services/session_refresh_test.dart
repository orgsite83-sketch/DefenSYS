import 'dart:async';
import 'dart:convert';

import 'package:defensys/services/academic/student_batch_draft_provider.dart';
import 'package:defensys/services/api_http.dart';
import 'package:defensys/services/auth_provider.dart';
import 'package:defensys/services/authenticated_client.dart';
import 'package:defensys/services/grading/rubric_engine_provider.dart';
import 'package:defensys/services/session/session_storage_stub.dart'
    show SessionStorageBase;
import 'package:defensys/services/session_expired.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _jwt(int secondsFromNow, {int userId = 1}) {
  final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + secondsFromNow;
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({'exp': exp, 'user_id': userId})))
      .replaceAll('=', '');
  return 'header.$payload.sig';
}

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

/// Signs in through the real [AuthNotifier]; [rest] answers every request except login.
Future<ProviderContainer> _signedIn({
  required int accessSecondsFromNow,
  required Future<http.Response> Function(http.Request) rest,
}) async {
  SharedPreferences.setMockInitialValues({});
  setApiHttpClientForTesting(
    MockClient((request) async {
      if (request.url.path.endsWith('/login/')) {
        return _json({
          'access': _jwt(accessSecondsFromNow),
          'refresh': 'refresh-1',
          'user': {'id': 1, 'role': 'admin', 'username': 'admin'},
        });
      }
      return rest(request);
    }),
  );
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await Future<void>.delayed(const Duration(milliseconds: 50));
  expect(
    await container.read(authProvider.notifier).login('admin', 'pass'),
    isTrue,
  );
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SessionStorageBase.newerRefreshForTesting = null;
    // A working in-memory secure store: the tokens written at login must be readable again.
    final secure = <String, String>{};
    const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final args = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'write':
          secure[args['key'] as String] = args['value'] as String;
          return null;
        case 'read':
          return secure[args['key'] as String];
        case 'delete':
          secure.remove(args['key'] as String);
          return null;
        case 'deleteAll':
          secure.clear();
          return null;
        case 'readAll':
          return Map<String, String>.from(secure);
        case 'containsKey':
          return secure.containsKey(args['key'] as String);
      }
      return null;
    });
  });
  tearDown(() {
    SessionStorageBase.newerRefreshForTesting = null;
    resetApiHttpClientForTesting();
  });

  group('a refresh that cannot be completed does not sign the user out', () {
    final failures = <String, Future<http.Response> Function()>{
      'a network error': () async => throw http.ClientException('offline'),
      'a 503 from the server': () async => http.Response('', 503),
      'a 429 rate limit': () async => http.Response('', 429),
      'a 200 that is not a token response': () async =>
          http.Response('<html>', 200),
    };
    for (final failure in failures.entries) {
      test('after ${failure.key}', () async {
        final container = await _signedIn(
          accessSecondsFromNow: 5,
          rest: (request) => request.url.path.endsWith('/token/refresh/')
              ? failure.value()
              : Future.value(_json({})),
        );
        final auth = container.read(authProvider.notifier);

        final outcome = await auth.refreshSession(silent: false);

        expect(outcome, RefreshOutcome.unavailable);
        final state = container.read(authProvider);
        expect(state.token, isNotNull);
        expect(state.user?['id'], 1);
        expect(state.sessionExpiredMessage, isNull);
        expect(auth.isLoggingOut, isFalse);
      });
    }
  });

  test('a server rejection (401) really ends the session', () async {
    final container = await _signedIn(
      accessSecondsFromNow: 5,
      rest: (request) async => http.Response('{"detail":"invalid"}', 401),
    );

    final outcome = await container
        .read(authProvider.notifier)
        .refreshSession(silent: false);

    expect(outcome, RefreshOutcome.rejected);
    expect(container.read(authProvider).token, isNull);
    expect(container.read(authProvider).sessionExpiredMessage, isNotNull);
  });

  test(
    'keepalive, realtime and the HTTP client share one refresh request',
    () async {
      var refreshes = 0;
      final release = Completer<void>();
      final container = await _signedIn(
        accessSecondsFromNow: 5,
        rest: (request) async {
          if (request.url.path.endsWith('/token/refresh/')) {
            refreshes++;
            await release.future;
            return _json({'access': _jwt(3600), 'refresh': 'refresh-2'});
          }
          return _json({'id': 1, 'role': 'admin'});
        },
      );
      final auth = container.read(authProvider.notifier);

      final results = Future.wait<Object>([
        auth.refreshTokens(silent: true), // keepalive
        auth.refreshTokens(silent: true), // realtime reconnect
        auth.refreshSession(silent: true), // HTTP client
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      release.complete();

      expect(await results, [true, true, RefreshOutcome.renewed]);
      expect(
        refreshes,
        1,
        reason: 'a second refresh with the used token would be rejected',
      );
    },
  );

  test(
    'a tab holding a token another tab already rotated uses the newer one',
    () async {
      final sentTokens = <String>[];
      SessionStorageBase.newerRefreshForTesting = (sent) async =>
          'refresh-from-other-tab';
      final container = await _signedIn(
        accessSecondsFromNow: 5,
        rest: (request) async {
          final sent = (jsonDecode(request.body) as Map)['refresh'] as String;
          sentTokens.add(sent);
          return sent == 'refresh-from-other-tab'
              ? _json({'access': _jwt(3600), 'refresh': 'refresh-3'})
              : http.Response('{"detail":"blacklisted"}', 401);
        },
      );

      final outcome = await container
          .read(authProvider.notifier)
          .refreshSession(silent: false);

      expect(outcome, RefreshOutcome.renewed);
      expect(sentTokens, ['refresh-1', 'refresh-from-other-tab']);
      expect(container.read(authProvider).user?['id'], 1);
    },
  );

  group('HTTP client', () {
    test(
      'an expired token and an unreachable server keeps the user signed in',
      () async {
        final container = await _signedIn(
          accessSecondsFromNow: -60,
          rest: (request) async => request.url.path.endsWith('/token/refresh/')
              ? http.Response('', 503)
              : _json({'ok': true}),
        );

        await expectLater(
          container
              .read(authenticatedHttpClientProvider)
              .get(Uri.parse('http://x/api/data/')),
          throwsA(isA<SessionRefreshUnavailableException>()),
        );

        expect(container.read(authProvider).user?['id'], 1);
        expect(container.read(authProvider).sessionExpiredMessage, isNull);
      },
    );

    test(
      'a token only near expiry is still used when renewal is unavailable',
      () async {
        var dataCalls = 0;
        final container = await _signedIn(
          accessSecondsFromNow: 30, // inside the 90 s renewal window, still valid
          rest: (request) async {
            if (request.url.path.endsWith('/token/refresh/')) {
              throw http.ClientException('offline');
            }
            dataCalls++;
            return _json({'ok': true});
          },
        );

        final response = await container
            .read(authenticatedHttpClientProvider)
            .get(Uri.parse('http://x/api/data/'));

        expect(response.statusCode, 200);
        expect(dataCalls, 1);
        expect(container.read(authProvider).user?['id'], 1);
      },
    );

    test(
      'a 401 followed by a failed (503) refresh does not sign the user out',
      () async {
        final container = await _signedIn(
          accessSecondsFromNow: 3600,
          rest: (request) async => request.url.path.endsWith('/token/refresh/')
              ? http.Response('', 503)
              : http.Response('{"detail":"token"}', 401),
        );

        await expectLater(
          container
              .read(authenticatedHttpClientProvider)
              .get(Uri.parse('http://x/api/data/')),
          throwsA(isA<SessionRefreshUnavailableException>()),
        );

        expect(container.read(authProvider).user?['id'], 1);
      },
    );

    test('a 401 followed by a rejected refresh signs the user out', () async {
      final container = await _signedIn(
        accessSecondsFromNow: 3600,
        rest: (request) async => http.Response('{"detail":"token"}', 401),
      );

      await expectLater(
        container
            .read(authenticatedHttpClientProvider)
            .get(Uri.parse('http://x/api/data/')),
        throwsA(isA<SessionExpiredException>()),
      );

      expect(container.read(authProvider).token, isNull);
    });
  });

  test('logout clears providers that keep user data in memory', () async {
    var rubricBuilds = 0;
    var draftBuilds = 0;
    SharedPreferences.setMockInitialValues({});
    setApiHttpClientForTesting(
      MockClient(
        (request) async => request.url.path.endsWith('/login/')
            ? _json({
                'access': _jwt(3600),
                'refresh': 'refresh-1',
                'user': {'id': 1, 'role': 'admin'},
              })
            : _json({}),
      ),
    );
    final container = ProviderContainer(
      overrides: [
        rubricEngineProvider.overrideWith(
          () => _CountingRubricEngine(() => rubricBuilds++),
        ),
        studentBatchDraftProvider.overrideWith(
          () => _CountingDraft(() => draftBuilds++),
        ),
      ],
    );
    addTearDown(container.dispose);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await container.read(authProvider.notifier).login('admin', 'pass');
    container.read(rubricEngineProvider);
    container.read(studentBatchDraftProvider);
    expect((rubricBuilds, draftBuilds), (1, 1));

    await container.read(authProvider.notifier).logout();
    container.read(rubricEngineProvider);
    container.read(studentBatchDraftProvider);

    expect(
      (rubricBuilds, draftBuilds),
      (2, 2),
      reason: 'both were rebuilt, so the data they held was dropped',
    );
  });

  test(
    'a stalled API request fails with a clear message instead of loading forever',
    () async {
      setApiHttpClientForTesting(
        MockClient((request) => Completer<http.Response>().future),
      );
      apiRequestTimeout = const Duration(milliseconds: 50); // opt in to the limit

      await expectLater(
        apiHttpClient.get(Uri.parse('http://x/api/slow/')),
        throwsA(
          isA<TimeoutException>().having(
            (e) => e.message,
            'message',
            contains('took too long'),
          ),
        ),
      );
    },
  );
}

class _CountingRubricEngine extends RubricEngineNotifier {
  _CountingRubricEngine(this.onBuild);
  final void Function() onBuild;

  @override
  RubricEngineState build() {
    onBuild();
    return super.build();
  }
}

class _CountingDraft extends StudentBatchDraftNotifier {
  _CountingDraft(this.onBuild) : super(persist: false);
  final void Function() onBuild;

  @override
  StudentBatchDraftState build() {
    onBuild();
    return super.build();
  }
}
