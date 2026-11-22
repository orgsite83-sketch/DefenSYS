import 'dart:convert';
import 'package:defensys/services/app/data_refresh_provider.dart';
import 'package:defensys/screens/app/panelist/assignments_tab.dart';
import 'package:defensys/screens/app/panelist/grade_sheet_tab.dart';
import 'package:defensys/screens/app/panelist/panelist_models.dart';
import 'package:defensys/services/authenticated_client.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/defense/re_demo_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:defensys/widgets/defense/re_demo_follow_up.dart';
import 'package:defensys/widgets/minutes/documenter_assignments_view.dart';
import 'package:defensys/services/documenter_provider.dart';
import '../helpers/capture_preview.dart';
import '../helpers/pump_app.dart';
import '../helpers/auth_test_overrides.dart';

class _Client extends Mock implements AuthenticatedHttpClient {}

class _ReDemoAssignments extends DocumenterNotifier {
  @override
  DocumenterState build() => DocumenterState(
    assignments: [
      {
        ...appointment(chair: false),
        'activity_type': 're_demo',
        'can_record': true,
        'documenter_id': 9,
        'documenter_name': 'Prof. Rivera',
        'defense_stage_label': 'Re-demo · Concept Proposal',
      },
    ],
  );
  @override
  Future<void> fetchAssignments() async {}
}

Map<String, dynamic> appointment({bool chair = true, bool done = false}) => {
  'id': 7,
  'source_schedule_id': 10,
  'team_name': 'Team EcoSort',
  'stage_label': 'Concept Proposal',
  'scheduled_date': '2026-11-20',
  'start_time': '10:00',
  'room': '301',
  'chair_id': 3,
  'chair_name': 'Panel Chair',
  'status': done ? 'done' : 'scheduled',
  'operation_state': 'normal',
  'verification_result': done ? 'verified' : 'pending',
  'can_verify': chair && !done,
  'review_token': 'review',
  'outcome': {'verdict': 'approved_with_revisions'},
  'requirements': [
    {
      'id': 'ocr',
      'text': 'Demonstrate the corrected OCR and waste classification.',
    },
  ],
  'results': done
      ? [
          {'requirement_id': 'ocr', 'status': 'satisfied'},
        ]
      : [],
};

TeamData assignedDemo({bool done = false}) => TeamData(
  activityType: 're_demo',
  reDemoId: 7,
  sourceScheduleId: 10,
  reDemo: appointment(done: done),
  scheduleId: 'redemo:7',
  name: 'Team EcoSort',
  project: 'Waste classification system',
  defenseDate: 'Concept Proposal',
  stageName: 'Concept Proposal',
  teamId: '20',
  scope: 'capstone',
  isCapstone: true,
  members: const ['Student'],
  memberDetails: const [TeamMember(id: '1', name: 'Student')],
  criteria: [],
  isPosted: false,
  isCompleted: done,
  scheduledDate: TeamData.manilaToday,
  startTime: '10:00',
  room: '301',
  isChair: true,
);

void _mockDetail(_Client client, {bool chair = true, bool done = false}) {
  when(() => client.get(any())).thenAnswer(
    (_) async => http.Response(
      jsonEncode({'appointment': appointment(chair: chair, done: done)}),
      200,
    ),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(() async {
    registerFallbackValue(Uri());
    await loadPreviewFonts(force: true);
  });

  testWidgets(
    'scheduled re-demo uses assigned-team card without grading action',
    (tester) async {
      var opened = -1;
      await pumpDefensysWidget(
        tester,
        AssignmentsTab(
          teams: [assignedDemo()],
          onOpenGradeSheet: (index) => opened = index,
        ),
      );
      expect(find.text('Team EcoSort'), findsOneWidget);
      expect(find.text('Review demonstrations'), findsOneWidget);
      expect(find.text('Grade Team'), findsNothing);
      expect(find.text('View Grades'), findsNothing);
      await tester.tap(find.text('Review demonstrations'));
      expect(opened, 0);
      expect(assignedDemo().gradingAvailable, false);
      expect(assignedDemo().panelWorkFinished, false);
      expect(assignedDemo(done: true).panelWorkFinished, true);
    },
  );

  testWidgets(
    'shared session view opens checklist directly without a rubric or another appointments page',
    (tester) async {
      final client = _Client();
      _mockDetail(client);
      await pumpDefensysWidget(
        tester,
        GradeSheetTab(
          teams: [assignedDemo()],
          selectedTeamIndex: 0,
          onTeamChanged: (_) {},
        ),
        overrides: [
          ...authTestOverrides(),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      expect(find.text('Required demonstrations'), findsOneWidget);
      expect(
        find.text('Demonstrate the corrected OCR and waste classification.'),
        findsOneWidget,
      );
      expect(find.text('Submit grades'), findsNothing);
      expect(find.text('Open verification'), findsNothing);
      final calls = verify(() => client.get(captureAny())).captured.cast<Uri>();
      expect(calls.every((uri) => uri.path.endsWith('/7/')), true);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('chair must check every item and explain remaining work', (
    tester,
  ) async {
    final client = _Client();
    _mockDetail(client);
    Map? sent;
    when(
      () => client.post(
        any(),
        headers: any(named: 'headers'),
        body: any(named: 'body'),
      ),
    ).thenAnswer((call) async {
      sent = jsonDecode(call.namedArguments[#body] as String) as Map;
      return http.Response(
        jsonEncode({'appointment': appointment(done: true)}),
        200,
      );
    });
    await pumpDefensysWidget(
      tester,
      const ReDemoSession(appointmentId: 7),
      overrides: [
        ...authTestOverrides(),
        authenticatedHttpClientProvider.overrideWithValue(client),
      ],
    );
    ShadButton confirm() => tester.widget<ShadButton>(
      find.widgetWithText(ShadButton, 'Confirm verification'),
    );
    await tester.ensureVisible(find.text('Confirm verification'));
    expect(confirm().enabled, false);
    await tester.tap(find.text('Not checked'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Needs work').last);
    await tester.pumpAndSettle();
    expect(confirm().enabled, false);
    await tester.enterText(
      find.byType(ShadInput),
      'OCR still misreads the material label.',
    );
    await tester.pumpAndSettle();
    expect(confirm().enabled, true);
    await tester.tap(find.text('Confirm verification'));
    await tester.pumpAndSettle();
    expect(sent?['results'], [
      {'requirement_id': 'ocr', 'status': 'needs_work'},
    ]);
    expect(sent?['remarks'], 'OCR still misreads the material label.');
    expect(sent?.keys, isNot(contains('scores')));
    expect(sent?.keys, isNot(contains('verdict')));
    expect(find.text('Demonstrations verified'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReDemoSession)),
    );
    expect(container.read(dataRefreshProvider)[DataArea.dashboard], 1);
    expect(container.read(dataRefreshProvider)[DataArea.scheduler], 1);
  });

  testWidgets(
    'documenter records announced results and retains a partial follow-up',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = _Client();
      final item = appointment(chair: false)
        ..addAll({
          'documenter_id': 9,
          'documenter_name': 'Prof. Rivera',
          'can_record': true,
        });
      when(() => client.get(any())).thenAnswer(
        (_) async => http.Response(jsonEncode({'appointment': item}), 200),
      );
      Map? sent;
      when(
        () => client.post(
          any(),
          headers: any(named: 'headers'),
          body: any(named: 'body'),
        ),
      ).thenAnswer((call) async {
        sent = jsonDecode(call.namedArguments[#body] as String) as Map;
        return http.Response(
          jsonEncode({
            'appointment': {
              ...item,
              'status': 'done',
              'can_record': false,
              'verification_result': 'needs_work',
              'results': sent!['results'],
              'remarks': sent!['remarks'],
              'recorded_by_name': 'Prof. Rivera',
              'recorded_at': '2026-11-22T10:00:00Z',
              'progress': {'state': 'required', 'outstanding_count': 1},
            },
          }),
          200,
        );
      });
      await pumpDefensysWidget(
        tester,
        const ReDemoSession(appointmentId: 7),
        theme: AppTheme.mistDarkTheme,
        overrides: [
          ...authTestOverrides(),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      expect(find.text('Documenter: Prof. Rivera'), findsOneWidget);
      expect(find.text('Confirm verification'), findsNothing);
      await tester.tap(find.text('Not checked'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Needs work').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(ShadInput),
        'The panel requested another OCR demonstration.',
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Record panel results'));
      await tester.tap(find.text('Record panel results'));
      await tester.pumpAndSettle();
      expect(sent!['results'], [
        {'requirement_id': 'ocr', 'status': 'needs_work'},
      ]);
      expect(sent!.keys, isNot(contains('verdict')));
      expect(
        find.text('Another re-demo required · 1 outstanding'),
        findsOneWidget,
      );
      expect(find.textContaining('Recorded by Prof. Rivera'), findsOneWidget);
      expect(find.byType(ShadSelect<String>), findsNothing);
      await tester.ensureVisible(find.text('Team EcoSort'));
      await tester.pumpAndSettle();
      await capturePreview(
        tester,
        find.byType(ReDemoSession),
        'redemo-recorded-partial',
        viewport: true,
      );
    },
  );

  testWidgets(
    'documenter desk opens typed re-demo results instead of original minutes',
    (tester) async {
      final client = _Client();
      when(() => client.get(any())).thenAnswer(
        (_) async => http.Response(
          jsonEncode({
            'appointment': {
              ...appointment(chair: false),
              'can_record': true,
              'documenter_id': 9,
              'documenter_name': 'Prof. Rivera',
            },
          }),
          200,
        ),
      );
      var minutesOpened = false;
      await pumpDefensysWidget(
        tester,
        SingleChildScrollView(
          child: DocumenterAssignmentsView(
            onOpenMinutes: (_) => minutesOpened = true,
          ),
        ),
        overrides: [
          ...authTestOverrides(),
          documenterProvider.overrideWith(_ReDemoAssignments.new),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      expect(find.text('Re-demo · Concept Proposal'), findsOneWidget);
      await tester.ensureVisible(find.text('Record panel results'));
      await tester.tap(find.text('Record panel results'));
      await tester.pumpAndSettle();
      expect(find.byType(ReDemoSession), findsOneWidget);
      expect(find.text('Documenter: Prof. Rivera'), findsOneWidget);
      expect(minutesOpened, isFalse);
      final calls = verify(() => client.get(captureAny())).captured.cast<Uri>();
      expect(calls.every((uri) => uri.path.endsWith('/re-demos/7/')), isTrue);
    },
  );

  testWidgets(
    'Outcome follow-up preserves each re-demo beside current outstanding progress',
    (tester) async {
      final client = _Client();
      when(() => client.get(any())).thenAnswer(
        (_) async => http.Response(
          jsonEncode({
            'total': 2,
            'progress': {'state': 'scheduled', 'outstanding_count': 1},
            'appointments': [
              {
                ...appointment(done: true),
                'verification_result': 'needs_work',
                'remarks': 'Correct the OCR.',
              },
              {
                ...appointment(chair: false),
                'id': 8,
                'scheduled_date': '2026-11-23',
              },
            ],
          }),
          200,
        ),
      );
      await pumpDefensysWidget(
        tester,
        const ReDemoFollowUp(scheduleId: 10),
        overrides: [
          ...authTestOverrides(),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      expect(find.text('Re-demo scheduled · 1 outstanding'), findsOneWidget);
      expect(find.textContaining('Re-demo 1 ·'), findsOneWidget);
      expect(find.textContaining('Re-demo 2 ·'), findsOneWidget);
      expect(find.text('Another re-demo required'), findsOneWidget);
      expect(find.text('Correct the OCR.'), findsOneWidget);
      expect(find.text('View re-demo'), findsNWidgets(2));
      expect(find.byType(ShadSelect<String>), findsNothing);
      await capturePreview(
        tester,
        find.byType(ReDemoFollowUp),
        'redemo-outcome-history',
        viewport: true,
      );
    },
  );

  testWidgets(
    'ordinary members see the shared checklist with no result controls',
    (tester) async {
      final client = _Client();
      _mockDetail(client, chair: false);
      await pumpDefensysWidget(
        tester,
        const ReDemoSession(appointmentId: 7),
        overrides: [
          ...authTestOverrides(),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      expect(
        find.text('Demonstrate the corrected OCR and waste classification.'),
        findsOneWidget,
      );
      expect(find.text('Confirm verification'), findsNothing);
      expect(find.byType(ShadSelect<String>), findsNothing);
      expect(find.byType(ShadInput), findsNothing);
    },
  );

  testWidgets(
    'failed verification retains selections, remarks and retry identity',
    (tester) async {
      final client = _Client();
      _mockDetail(client);
      final sent = <Map>[];
      when(
        () => client.post(
          any(),
          headers: any(named: 'headers'),
          body: any(named: 'body'),
        ),
      ).thenAnswer((call) async {
        sent.add(jsonDecode(call.namedArguments[#body] as String) as Map);
        return http.Response(
          jsonEncode({
            'detail': 'The appointment changed. Refresh before confirming.',
          }),
          400,
        );
      });
      final draft = <String, dynamic>{};
      await pumpDefensysWidget(
        tester,
        ReDemoSession(appointmentId: 7, draft: draft),
        overrides: [
          ...authTestOverrides(),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      await tester.tap(find.text('Not checked'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Satisfied').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(ShadInput), 'OCR verified.');
      await tester.tap(find.text('Confirm verification'));
      await tester.pumpAndSettle();
      expect(find.textContaining('The appointment changed.'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ReDemoSession)),
      );
      expect(container.read(dataRefreshProvider)[DataArea.dashboard], isNull);
      expect(find.text('OCR verified.'), findsOneWidget);
      await tester.ensureVisible(find.text('Confirm verification'));
      await tester.tap(find.text('Confirm verification'));
      await tester.pumpAndSettle();
      expect(sent[0]['request_id'], sent[1]['request_id']);
      expect(draft['results'], {'ocr': 'satisfied'});
    },
  );

  testWidgets(
    'documenter result drafts survive reopening and reject a changed review token',
    (tester) async {
      final client = _Client();
      final item = {
        ...appointment(chair: false),
        'can_record': true,
        'documenter_id': 9,
        'documenter_name': 'Prof. Rivera',
      };
      when(() => client.get(any())).thenAnswer(
        (_) async => http.Response(jsonEncode({'appointment': item}), 200),
      );
      Future<void> mount() => pumpDefensysWidget(
        tester,
        const ReDemoSession(appointmentId: 7),
        overrides: [
          ...authTestOverrides(),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      await mount();
      await tester.tap(find.text('Not checked'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Needs work').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(ShadInput),
        'Repeat the panel’s requested OCR check.',
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await mount();
      expect(
        tester
            .widget<ShadSelect<String>>(find.byType(ShadSelect<String>))
            .initialValue,
        'needs_work',
      );
      expect(
        find.text('Repeat the panel’s requested OCR check.'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      item['review_token'] = 'replacement-documenter-revision';
      await mount();
      expect(
        tester
            .widget<ShadSelect<String>>(find.byType(ShadSelect<String>))
            .initialValue,
        isNull,
      );
      expect(
        find.text('Repeat the panel’s requested OCR check.'),
        findsNothing,
      );
    },
  );

  for (final width in [320.0, 390.0, 1200.0]) {
    for (final dark in [false, true]) {
      testWidgets('assigned re-demo checklist fits $width dark=$dark', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(Size(width, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPreviewFonts();
        final client = _Client();
        _mockDetail(client);
        await pumpDefensysWidget(
          tester,
          const ReDemoSession(appointmentId: 7),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
          overrides: [
            ...authTestOverrides(),
            authenticatedHttpClientProvider.overrideWithValue(client),
          ],
        );
        await capturePreview(
          tester,
          find.byType(ReDemoSession),
          'shared-redemo-${width.toInt()}-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
        expect(tester.takeException(), isNull);
      });
      testWidgets('re-demo assignment card fits $width dark=$dark', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(Size(width, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPreviewFonts();
        await pumpDefensysWidget(
          tester,
          AssignmentsTab(teams: [assignedDemo()], onOpenGradeSheet: (_) {}),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
        );
        await capturePreview(
          tester,
          find.byType(AssignmentsTab),
          'shared-redemo-assignment-${width.toInt()}-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
        expect(find.text('Review demonstrations'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
