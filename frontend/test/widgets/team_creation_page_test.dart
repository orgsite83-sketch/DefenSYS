import 'package:defensys/screens/web/admin/student_teams/student_teams_screen.dart';
import 'package:defensys/screens/web/admin/student_teams/components/student_teams_bulk_import.dart';
import 'package:defensys/theme/app_theme.dart';
import 'dart:convert';
import 'package:defensys/screens/web/admin/student_teams/team_creation_page.dart';
import 'package:defensys/services/api_http.dart';
import 'package:defensys/services/student_teams_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../helpers/auth_test_overrides.dart';
import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

class _Teams extends StudentTeamsNotifier {
  @override
  StudentTeamsState build() => const StudentTeamsState(
    level: '2nd Year PIT',
    yearLevel: '2nd Year',
    eventName: 'Previously viewed event',
    activeSemester: {'id': 1, 'display_name': '2026-2027 | 1st Semester'},
  );
  @override
  Future<void> fetchTeams({
    String? historyIntake,
    String? historyPhase,
    String? historyStage,
    String? workspace,
    String? search,
    String? level,
    String? status,
    String? scope,
    String? yearLevel,
    String? section,
    String? eventName,
    bool clearEventName = false,
    bool clearYearLevel = false,
    String? successMessage,
  }) async {
    state = state.copyWith(
      eventName: eventName,
      clearEventName: clearEventName,
    );
  }

  @override
  Future<void> refreshAfterGeneration(int count) async {}
}

void main() {
  setUpAll(() => loadPreviewFonts(force: true));
  late List<http.Request> requests;
  late bool noEvents, emptyRoster, canGenerate;
  const roster = [
    {
      'id': 1,
      'name': 'Ana Cruz',
      'username': '2026-001',
      'section': 'BSIT-2A',
      'eligible': true,
      'assigned': false,
    },
    {
      'id': 2,
      'name': 'Ben Santos',
      'username': '2026-002',
      'section': 'BSIT-2A',
      'eligible': true,
      'assigned': false,
    },
  ];
  const event = {
    'id': 8,
    'event_name': 'PIT Design',
    'year_level': '2nd Year',
    'is_officially_complete': false,
  };
  setUp(() {
    noEvents = false;
    canGenerate = true;
    emptyRoster = false;
    requests = [];
    SharedPreferences.setMockInitialValues({});
    setApiHttpClientForTesting(
      MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/context/')) {
          return http.Response(
            jsonEncode({
              'levels': ['2nd Year PIT'],
              'semester': {'id': 1, 'display_name': '2026-2027 | 1st Semester'},
              'events': noEvents ? [] : [event],
              'assignments': [
                {'year_level': '2nd Year', 'section': 'BSIT-2A'},
              ],
              'can_manage_policy': false,
              'can_generate': canGenerate,
            }),
            200,
          );
        }
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'students': emptyRoster ? [] : roster,
              'sections': [
                {
                  'name': 'BSIT-2A',
                  'eligible_count': emptyRoster ? 0 : 2,
                  'total_count': emptyRoster ? 0 : 2,
                },
              ],
              'source_teams': [],
              'team_membership_policy': 'single',
              'can_manage_policy': false,
            }),
            200,
          );
        }
        final body = jsonDecode(request.body) as Map;
        if (request.url.path.endsWith('/import/')) {
          return http.Response(
            jsonEncode({
              'ready': true,
              'preview_token': 'signed-import',
              'rows': [
                for (final row in body['teams'])
                  {
                    'ready': true,
                    'team_name': row['team_name'],
                    'section': row['section'],
                    'member_count': 2,
                    'action': 'create',
                    'issues': [],
                    'warnings': [],
                  },
              ],
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/create/')) {
          return http.Response(
            '{"created_count":1,"updated_count":0,"team_ids":[9]}',
            201,
          );
        }
        return http.Response(
          jsonEncode({
            'preview_token': 'signed-preview',
            'students': roster,
            'teams': [
              {
                'name': 'Draft Team',
                'section': 'BSIT-2A',
                'member_ids': [1, 2],
                'leader_id': body['leader_method'] == 'manual' ? null : 1,
              },
            ],
          }),
          200,
        );
      }),
    );
  });
  tearDown(resetApiHttpClientForTesting);

  Future<void> pump(
    WidgetTester tester, {
    String tab = 'generate',
    String? initialEvent,
    ThemeData? theme,
    Size size = const Size(1000, 760),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpDefensysWidget(
      tester,
      RepaintBoundary(
        key: const ValueKey('creation-capture'),
        child: Material(
          color: theme?.scaffoldBackgroundColor ?? const Color(0xFFF7FAFC),
          child: TeamCreationPage(
            initialTab: tab,
            importMode: TeamListMode.pitLead,
            initialLevel: '2nd Year PIT',
            initialSection: 'BSIT-2A',
            initialEvent: initialEvent,
          ),
        ),
      ),
      theme: theme,
      overrides: [
        ...authTestOverrides(),
        studentTeamsProvider.overrideWith(_Teams.new),
      ],
    );
  }

  Future<void> previewTeams(WidgetTester tester) async {
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Project architecture'), findsOneWidget);
    await tester.tap(find.text('Review teams'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'generation opens one flow and creates a current roster without an event choice',
    (tester) async {
      await pump(tester);
      expect(find.byKey(const ValueKey('creation-tab-0')), findsNothing);
      expect(find.text('Roster & grouping'), findsOneWidget);
      expect(find.text('Import or update class list'), findsOneWidget);
      expect(requests.where((r) => r.url.path.contains('/import/')), isEmpty);
      await previewTeams(tester);
      expect(find.text('Create 1 team'), findsOneWidget);
      final body =
          jsonDecode(requests.singleWhere((r) => r.method == 'POST').body)
              as Map;
      expect(body.containsKey('event_name'), isFalse);
      expect(requests.where((r) => r.url.path.endsWith('/create/')), isEmpty);
    },
  );

  testWidgets(
    'Back preserves reviewed team edits without regenerating unchanged grouping',
    (tester) async {
      await pump(tester);
      await previewTeams(tester);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Draft Team'),
        'Reviewed Team',
      );
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review teams'));
      await tester.pumpAndSettle();
      expect(find.text('Reviewed Team'), findsOneWidget);
      expect(requests.where((r) => r.method == 'POST').length, 1);
    },
  );

  testWidgets(
    'generation draft resumes reviewed names and remains explicitly submitted',
    (tester) async {
      await pump(tester);
      await previewTeams(tester);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Draft Team'),
        'Saved Team',
      );
      await tester.tap(find.text('Save draft'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await pump(tester);
      await tester.tap(find.text('Resume draft'));
      await tester.pumpAndSettle();
      expect(find.text('Saved Team'), findsOneWidget);
      expect(requests.where((r) => r.url.path.endsWith('/create/')), isEmpty);
    },
  );

  testWidgets('empty roster still offers class-list import without an event', (
    tester,
  ) async {
    noEvents = true;
    emptyRoster = true;
    await pump(tester);
    expect(find.text('Import or update class list'), findsOneWidget);
    final next = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Continue'),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );
    expect(next.onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'import opens as a direct single view and no generation controls',
    (tester) async {
      await pump(tester, tab: 'import');
      expect(find.byType(StudentTeamsScreen), findsOneWidget);
      expect(find.text('Bulk Import Student Teams'), findsOneWidget);
      expect(find.text('Import roster for'), findsNothing);
      expect(
        tester
            .widget<StudentTeamsBulkImportView>(
              find.byType(StudentTeamsBulkImportView),
            )
            .state
            .eventName,
        isNull,
      );
      expect(find.text('Upload Team Spreadsheets'), findsOneWidget);
      expect(find.text('Download Sample Template'), findsOneWidget);
      expect(find.text('Upload CSV / Excel'), findsNothing);
      expect(find.text('Generate teams'), findsNothing);
      expect(requests.where((r) => r.url.path.endsWith('/context/')), isEmpty);
      expect(find.text('Upload roster'), findsNothing);
      expect(find.text('Import Class List'), findsNothing);
      expect(requests.where((r) => r.method == 'POST'), isEmpty);
      await capturePreview(
        tester,
        find.byKey(const ValueKey('creation-capture')),
        'phase-two-import-light',
      );
    },
  );

  testWidgets(
    'explicit event import links retain their caller context without a roster picker',
    (tester) async {
      await pump(tester, tab: 'import', initialEvent: 'PIT Design');
      expect(find.text('Import roster for'), findsNothing);
      expect(
        tester
            .widget<StudentTeamsBulkImportView>(
              find.byType(StudentTeamsBulkImportView),
            )
            .state
            .eventName,
        'PIT Design',
      );
      expect(requests.where((r) => r.method == 'POST'), isEmpty);
    },
  );

  testWidgets(
    'older generation links without generation access use the same bulk importer',
    (tester) async {
      canGenerate = false;
      await pump(tester);
      final screen = tester.widget<StudentTeamsScreen>(
        find.byType(StudentTeamsScreen),
      );
      expect(screen.initialBulkImport, isTrue);
      expect(screen.mode, TeamListMode.pitLead);
      expect(screen.pitYearLevel, '2nd Year');
      expect(screen.pitSection, 'BSIT-2A');
      expect(find.text('Bulk Import Student Teams'), findsOneWidget);
      expect(find.text('Upload CSV / Excel'), findsNothing);
      expect(requests.where((r) => r.method == 'POST'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      'generation grouping and project setup fit a laptop in ${dark ? 'dark' : 'light'} theme',
      (tester) async {
        await pump(
          tester,
          size: const Size(1100, 800),
          theme: dark ? AppTheme.mistDarkTheme : null,
        );
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byKey(const ValueKey('creation-capture')),
          'phase-two-generate-${dark ? 'dark' : 'light'}',
        );
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byKey(const ValueKey('creation-capture')),
          'phase-two-project-${dark ? 'dark' : 'light'}',
        );
      },
    );
  }

  testWidgets('import upload and table fit a phone width', (tester) async {
    await pump(tester, tab: 'import', size: const Size(390, 844));
    expect(tester.takeException(), isNull);
    await capturePreview(
      tester,
      find.byKey(const ValueKey('creation-capture')),
      'phase-two-import-mobile',
    );
  });
}
