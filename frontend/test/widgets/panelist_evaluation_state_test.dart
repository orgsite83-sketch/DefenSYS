import 'dart:async';
import 'dart:convert';
import 'package:defensys/screens/app/panelist/assignments_tab.dart';
import 'package:defensys/screens/app/panelist/grade_sheet_tab.dart';
import 'package:defensys/screens/app/panelist/panelist_models.dart';
import 'package:defensys/screens/app/panelist/widgets/evaluation_score_input.dart';
import 'package:defensys/screens/app/panelist/widgets/team_grade_chooser.dart';
import 'package:defensys/services/auth_provider.dart';
import 'package:defensys/services/authenticated_client.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/theme/defensys_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

class _HttpClient extends Mock implements AuthenticatedHttpClient {}

class _Auth extends AuthNotifier {
  @override
  AuthState build() =>
      const AuthState(user: {'id': 42, 'role': 'faculty'}, isRestoring: false);
}

http.Response _saved() => http.Response(
  json.encode({
    'draft': {'saved_at': '2026-10-20T08:00:00+08:00', 'version': 'v1'},
  }),
  200,
);

Map<String, dynamic> _evaluationState(
  TeamData team,
  List<Map<String, dynamic>> rows, {
  bool complete = true,
}) => {
  'schedule_id': int.parse(team.scheduleId),
  'team_id': int.parse(team.teamId),
  'evaluation_context': team.evaluationContext,
  'is_submitted': complete,
  'submissions': rows,
  'draft': null,
};

http.Response _submitted(TeamData team, List<Map<String, dynamic>> rows) =>
    http.Response(
      jsonEncode({'success': true, 'evaluation': _evaluationState(team, rows)}),
      201,
    );

TeamData _team({
  DateTime? date,
  String target = 'team',
  String id = '20',
  bool isCapstone = true,
  bool longNames = false,
  bool canIssue = false,
  List<TeamMember>? roster,
  List<Map<String, dynamic>> drafts = const [],
  List<Map<String, dynamic>> submitted = const [],
  List<Map<String, dynamic>> materials = const [],
  List<Map<String, dynamic>> concepts = const [],
  String? evaluationContext,
  String draftContext = '',
}) => TeamData(
  name: longNames
      ? 'Team Smart Agriculture and Crop Monitoring'
      : id == '20'
      ? 'Team SkyLedger'
      : 'Team BioPulse',
  project: id == '20' ? 'Alumni Career Tracker' : 'Plant Health Monitoring',
  defenseDate: 'Concept Proposal',
  teamId: id,
  scheduleId: id,
  scope: isCapstone ? 'capstone' : 'pit',
  isCapstone: isCapstone,
  stageName: 'Concept Proposal',
  scheduledDate: date ?? TeamData.manilaToday,
  startTime: '23:30',
  room: 'Room 301',
  members:
      roster?.map((member) => member.name).toList() ??
      (longNames
          ? const ['Adrian Christopher Valdez', 'Stephanie Alexandra Yap']
          : const ['Alice', 'Bob']),
  memberDetails:
      roster ??
      (longNames
          ? const [
              TeamMember(
                id: '1',
                name: 'Adrian Christopher Valdez',
                isLeader: true,
              ),
              TeamMember(id: '2', name: 'Stephanie Alexandra Yap'),
            ]
          : const [
              TeamMember(id: '1', name: 'Alice', isLeader: true),
              TeamMember(id: '2', name: 'Bob'),
            ]),
  criteria: [],
  isPosted: false,
  isChair: true,
  serverCanIssueVerdict: canIssue,
  evaluationContext: evaluationContext ?? 'context-$id-$target',
  draftContext: draftContext,
  draftSubmissions: drafts,
  submittedSubmissions: submitted,
  defenseMaterials: materials,
  assessmentConcepts: concepts,
  draftSavedAt: drafts.isNotEmpty ? '2026-10-20T08:00:00+08:00' : null,
  panelRubric: {
    'id': 1,
    'name': 'Proposal rubric',
    'target_type': target,
    'criteria': [
      {'id': 1, 'name': 'Clarity', 'max_score': 10, 'target_type': 'team'},
      if (target == 'both')
        {
          'id': 2,
          'name': 'Contribution',
          'max_score': 10,
          'target_type': 'individual',
        },
    ],
  },
);
Finder _picker(String criterion) => find.byWidgetPredicate(
  (w) => w is EvaluationScoreInput && w.label == criterion,
);
Finder _targetTab(String label) => find.descendant(
  of: find.byKey(const ValueKey('evaluation-target-tabs')),
  matching: find.text(label),
);
double? _value(WidgetTester tester, String criterion) =>
    tester.widget<EvaluationScoreInput>(_picker(criterion)).value;
Future<void> _tapScore(
  WidgetTester tester,
  String criterion,
  String value,
) async {
  final field = find.descendant(
    of: _picker(criterion),
    matching: find.byType(EditableText),
  );
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _chooseMember(WidgetTester tester, String id) async {
  await _tapVisible(
    tester,
    find.byKey(const ValueKey('choose-evaluation-member')),
  );
  await _tapVisible(tester, find.byKey(ValueKey('student-selector-$id')));
}

Future<_HttpClient> _showSheet(
  WidgetTester tester,
  List<TeamData> teams, {
  _HttpClient? client,
  GlobalKey<GradeSheetTabState>? sheetKey,
  bool start = true,
  double width = 390,
  bool dark = false,
}) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  client ??= _HttpClient();
  when(
    () => client!.post(any(), body: any(named: 'body')),
  ).thenAnswer((_) async => _saved());
  var selected = 0;
  await pumpDefensysWidget(
    tester,
    RepaintBoundary(
      key: const ValueKey('grading-preview'),
      child: ColoredBox(
        color: dark
            ? AppTheme.mistDarkTheme.scaffoldBackgroundColor
            : AppTheme.lightTheme.scaffoldBackgroundColor,
        child: StatefulBuilder(
          builder: (context, update) => GradeSheetTab(
            key: sheetKey,
            teams: teams,
            selectedTeamIndex: selected,
            onTeamChanged: (index) => update(() => selected = index),
          ),
        ),
      ),
    ),
    overrides: [
      authProvider.overrideWith(_Auth.new),
      authenticatedHttpClientProvider.overrideWithValue(client),
    ],
    theme: dark ? AppTheme.mistDarkTheme : null,
  );
  if (start && teams.first.gradingAvailable) {
    await _tapVisible(
      tester,
      find.byKey(const ValueKey('start-team-evaluation')),
    );
  }
  return client;
}

void main() {
  test('submitted flag requires persisted scores for every member', () {
    final rows = <Map<String, dynamic>>[
      {
        'student_id': null,
        'criteria_scores': [
          {'criterion_id': 1, 'score': 8},
        ],
      },
      {
        'student_id': 1,
        'criteria_scores': [
          {'criterion_id': 2, 'score': 0},
        ],
      },
    ];
    final team = _team(
      target: 'both',
      submitted: rows,
      drafts: [
        {
          'student_id': 2,
          'criteria_scores': [
            {'criterion_id': 2, 'score': 9},
          ],
        },
      ],
    )..isPosted = true;
    team.reconcileServerSubmission();
    expect(team.isPosted, isFalse);
    expect(team.panelWorkFinished, isFalse);
    expect(team.evaluationStatus, 'Incomplete');
    expect(team.submissionIsComplete(rows), isFalse);
    expect(
      team.submissionIsComplete([...rows, ...team.draftSubmissions]),
      isTrue,
    );
  });

  testWidgets(
    'rapid Next clicks wait for one save and advance exactly one member',
    (tester) async {
      final team = _team(
        target: 'individual',
        roster: const [
          TeamMember(id: '1', name: 'Alice'),
          TeamMember(id: '2', name: 'Bob'),
          TeamMember(id: '3', name: 'Carol'),
          TeamMember(id: '4', name: 'Dan'),
        ],
      );
      final client = await _showSheet(tester, [team]);
      final pending = Completer<http.Response>();
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) => pending.future);
      await _tapScore(tester, 'Clarity', '0');
      final button = tester.widget<ShadButton>(
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      for (var i = 0; i < 8; i++) {
        button.onPressed!();
      }
      await tester.pumpAndSettle();
      expect(find.text('Scoring Alice'), findsOneWidget);
      expect(
        tester
            .widget<ShadButton>(
              find.byKey(const ValueKey('next-evaluation-member')),
            )
            .enabled,
        isFalse,
      );
      verify(() => client.post(any(), body: any(named: 'body'))).called(1);
      pending.complete(_saved());
      await tester.pumpAndSettle();
      expect(find.text('Scoring Bob'), findsOneWidget);
      expect(_value(tester, 'Clarity'), isNull);
      expect(team.evaluationProgress.entered, 1);
      expect(team.evaluationProgress.required, 4);
      expect(team.isPosted, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'timed out draft keeps the member and ignores its late acknowledgement',
    (tester) async {
      final team = _team(target: 'individual');
      final client = await _showSheet(tester, [team]);
      final pending = Completer<http.Response>();
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) => pending.future);
      await _tapScore(tester, 'Clarity', '0');
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      await tester.pump(GradeSheetTabState.draftRequestTimeout);
      await tester.pumpAndSettle();
      expect(find.text('Scoring Alice'), findsOneWidget);
      expect(find.textContaining('Saving timed out'), findsOneWidget);
      expect(team.hasUnsavedChanges, isTrue);
      pending.complete(_saved());
      await tester.pumpAndSettle();
      expect(team.draftSavedAt, isNull);
      expect(team.hasUnsavedChanges, isTrue);
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) async => _saved());
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      expect(find.text('Scoring Bob'), findsOneWidget);
      expect(team.hasUnsavedChanges, isFalse);
      expect(team.isPosted, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'lost draft ACK rebases only our own saved request before saving new edits',
    (tester) async {
      final team = _team();
      final client = await _showSheet(tester, [team]);
      final pending = Completer<http.Response>();
      List<Map<String, dynamic>>? first;
      when(() => client.post(any(), body: any(named: 'body'))).thenAnswer((
        call,
      ) {
        first =
            (jsonDecode(call.namedArguments[#body] as String)['submissions']
                    as List)
                .cast<Map<String, dynamic>>();
        return pending.future;
      });
      await _tapScore(tester, 'Clarity', '0');
      await tester.pump(const Duration(milliseconds: 850));
      await tester.pump(GradeSheetTabState.draftRequestTimeout);
      await tester.pumpAndSettle();
      var retries = 0;
      when(() => client.post(any(), body: any(named: 'body'))).thenAnswer((
        call,
      ) async {
        final body = jsonDecode(call.namedArguments[#body] as String) as Map;
        retries++;
        if (retries == 1) {
          expect(body['draft_version'], '');
          return http.Response(
            jsonEncode({
              'detail': 'Draft changed',
              'draft': {
                'version': 'v1',
                'saved_at': 'first',
                'submissions': first,
              },
            }),
            409,
          );
        }
        expect(body['draft_version'], 'v1');
        return http.Response(
          jsonEncode({
            'draft': {
              'version': 'v2',
              'saved_at': 'second',
              'submissions': body['submissions'],
            },
          }),
          200,
        );
      });
      await _tapScore(tester, 'Clarity', '9');
      await tester.pump(const Duration(milliseconds: 850));
      await tester.pumpAndSettle();
      expect(retries, 2);
      expect(team.draftVersion, 'v2');
      expect(team.hasUnsavedChanges, isFalse);
      pending.complete(_saved());
      await tester.pumpAndSettle();
      expect(team.draftVersion, 'v2');
      expect(_value(tester, 'Clarity'), 9);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'another tab draft conflict retains scores without automatically overwriting it',
    (tester) async {
      final team = _team();
      final client = await _showSheet(tester, [team]);
      when(() => client.post(any(), body: any(named: 'body'))).thenAnswer(
        (_) async => http.Response(
          jsonEncode({
            'detail': 'Draft changed in another tab',
            'draft': {
              'version': 'other',
              'saved_at': 'other',
              'submissions': [
                {
                  'student_id': null,
                  'criteria_scores': [
                    {'criterion_id': 1, 'score': 3},
                  ],
                },
              ],
            },
          }),
          409,
        ),
      );
      await _tapScore(tester, 'Clarity', '9');
      await tester.pump(const Duration(milliseconds: 850));
      await tester.pumpAndSettle();
      expect(team.hasUnsavedChanges, isTrue);
      expect(team.draftVersion, isNull);
      expect(_value(tester, 'Clarity'), 9);
      verify(() => client.post(any(), body: any(named: 'body'))).called(1);
      expect(tester.takeException(), isNull);
    },
  );

  for (final recovered in [false, true]) {
    testWidgets(
      'final submit timeout checks persisted completion: $recovered',
      (tester) async {
        final rows = <Map<String, dynamic>>[
          {
            'student_id': null,
            'criteria_scores': [
              {'criterion_id': 1, 'score': 8},
            ],
          },
          {
            'student_id': 1,
            'criteria_scores': [
              {'criterion_id': 2, 'score': 0},
            ],
          },
          {
            'student_id': 2,
            'criteria_scores': [
              {'criterion_id': 2, 'score': 9},
            ],
          },
        ];
        final team = _team(target: 'both', drafts: rows);
        final client = await _showSheet(tester, [team]);
        final pending = Completer<http.Response>();
        when(() => client.post(any(), body: any(named: 'body'))).thenAnswer(
          (call) =>
              (call.positionalArguments.first as Uri).path.contains(
                'submit-grades',
              )
              ? pending.future
              : Future.value(_saved()),
        );
        when(() => client.get(any())).thenAnswer(
          (_) async => http.Response(
            jsonEncode(
              _evaluationState(
                team,
                recovered ? rows : rows.take(2).toList(),
                complete: recovered,
              ),
            ),
            200,
          ),
        );
        await _tapVisible(
          tester,
          find.byKey(const ValueKey('review-evaluation')),
        );
        await _tapVisible(
          tester,
          find.byKey(const ValueKey('submit-reviewed-grades')),
        );
        await tester.pump(GradeSheetTabState.submissionRequestTimeout);
        await tester.pumpAndSettle();
        expect(team.isPosted, recovered);
        if (!recovered) expect(team.draftSubmissions, rows);
        verify(() => client.post(any(), body: any(named: 'body'))).called(1);
        verify(() => client.get(any())).called(1);
        pending.complete(_submitted(team, rows));
        await tester.pumpAndSettle();
        expect(team.isPosted, recovered);
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 7));
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    '201 with incomplete persisted member rows cannot mark the team submitted',
    (tester) async {
      final rows = <Map<String, dynamic>>[
        {
          'student_id': null,
          'criteria_scores': [
            {'criterion_id': 1, 'score': 8},
          ],
        },
        {
          'student_id': 1,
          'criteria_scores': [
            {'criterion_id': 2, 'score': 0},
          ],
        },
        {
          'student_id': 2,
          'criteria_scores': [
            {'criterion_id': 2, 'score': 9},
          ],
        },
      ];
      final team = _team(target: 'both', drafts: rows);
      final client = await _showSheet(tester, [team]);
      final partial = rows.take(2).toList();
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) async => _submitted(team, partial));
      when(() => client.get(any())).thenAnswer(
        (_) async =>
            http.Response(jsonEncode(_evaluationState(team, partial)), 200),
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('submit-reviewed-grades')),
      );
      expect(team.isPosted, isFalse);
      expect(team.draftSubmissions, rows);
      expect(
        find.textContaining('Submission could not be confirmed'),
        findsWidgets,
      );
      when(() => client.get(any())).thenAnswer(
        (_) async =>
            http.Response(jsonEncode(_evaluationState(team, rows)), 200),
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('check-evaluation-submission')),
      );
      expect(team.isPosted, isTrue);
      verify(() => client.post(any(), body: any(named: 'body'))).called(1);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
    },
  );

  TeamData weightedTeam() {
    final team = _team();
    team.panelRubric!.addAll({
      'scale': 'Points-Based (Sections)',
      'criteria': [
        for (var i = 0; i < 3; i++)
          {
            'id': i + 1,
            'name': 'Oral guide ${i + 1}',
            'section': 'Oral Examination',
            'max_score': i == 2 ? 20 : 40,
            'weight': i == 2 ? 20 : 40,
            'target_type': 'team',
          },
      ],
      'scoring_sections': [
        {
          'section_key': 'oral',
          'name': 'Oral Examination',
          'criterion_ids': [1, 2, 3],
          'max_score': 100,
          'weight': 100,
          'target_type': 'team',
        },
      ],
    });
    return team;
  }

  for (final width in [320.0, 736.0]) {
    for (final dark in [false, true]) {
      testWidgets(
        'overall confirmation preserves or replaces the source at $width dark=$dark',
        (tester) async {
          final team = weightedTeam();
          await _showSheet(tester, [team], width: width, dark: dark);
          await _tapScore(tester, 'Oral guide 1', '0');
          await _tapScore(tester, 'Oral guide 2', '35');
          await _tapScore(tester, 'Overall section score', '90');
          expect(find.text('Use overall section score?'), findsOneWidget);
          await capturePreview(
            tester,
            find.byType(ShadDialog),
            'section-confirm-${width.toInt()}-$dark',
            viewport: true,
          );
          await _tapVisible(tester, find.text('Keep criterion scores'));
          expect(_value(tester, 'Oral guide 1'), 0);
          expect(_value(tester, 'Oral guide 2'), 35);
          expect(_value(tester, 'Overall section score'), isNull);
          await _tapScore(tester, 'Overall section score', '90');
          await _tapVisible(tester, find.text('Use overall score'));
          expect(_picker('Oral guide 1'), findsNothing);
          expect(find.text('Oral guide 1'), findsOneWidget);
          expect(find.text('Overall score used'), findsOneWidget);
          expect(team.draftSubmissions.single['criteria_scores'], isEmpty);
          expect(team.draftSubmissions.single['section_scores'], [
            {'section_key': 'oral', 'score': 90.0},
          ]);
          expect(team.evaluationProgress.complete, isTrue);
          await _tapVisible(tester, find.text('Score by criteria'));
          expect(find.text('Score by criteria?'), findsOneWidget);
          await _tapVisible(tester, find.text('Keep overall score'));
          expect(_value(tester, 'Overall section score'), 90);
          await _tapVisible(tester, find.text('Score by criteria'));
          await _tapVisible(
            tester,
            find.widgetWithText(ShadButton, 'Score by criteria').last,
          );
          expect(_value(tester, 'Oral guide 1'), isNull);
          expect(_value(tester, 'Oral guide 2'), isNull);
          expect(team.draftSubmissions.single['section_scores'], isEmpty);
          expect(team.evaluationProgress.complete, isFalse);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final width in [320.0, 390.0, 1280.0]) {
    for (final dark in [false, true]) {
      testWidgets(
        'blank section accepts zero overall and reviews its source at $width dark=$dark',
        (tester) async {
          final team = weightedTeam();
          await _showSheet(tester, [team], width: width, dark: dark);
          await _tapScore(tester, 'Overall section score', '0');
          expect(find.text('Use overall section score?'), findsNothing);
          expect(team.evaluationProgress.complete, isTrue);
          await capturePreview(
            tester,
            find.byKey(const ValueKey('grading-preview')),
            'overall-section-${width.toInt()}-$dark',
          );
          await _tapVisible(
            tester,
            find.byKey(const ValueKey('review-evaluation')),
          );
          expect(find.text('Overall section score: 0 / 100'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('submit-reviewed-grades')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('overall entry confirms replacing invalid criterion text', (
    tester,
  ) async {
    final team = weightedTeam();
    await _showSheet(tester, [team], width: 390);
    await _tapScore(tester, 'Oral guide 1', '55');
    await _tapScore(tester, 'Overall section score', '95');
    expect(find.text('Use overall section score?'), findsOneWidget);
    await _tapVisible(tester, find.text('Use overall score'));
    expect(_picker('Oral guide 1'), findsNothing);
    expect(team.draftSubmissions.single['criteria_scores'], isEmpty);
    expect(team.draftSubmissions.single['section_scores'], [
      {'section_key': 'oral', 'score': 95.0},
    ]);
    expect(team.evaluationProgress.complete, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'corrected module retains submitted targets and allows missing members',
    (tester) async {
      final team = _team(
        target: 'both',
        concepts: [
          {'key': 'c2', 'title': 'Corrected module'},
        ],
        submitted: [
          {
            'concept_key': 'c2',
            'student_id': null,
            'criteria_scores': [
              {'criterion_id': 1, 'score': 9},
            ],
            'remarks': '',
          },
        ],
        drafts: [
          {
            'concept_key': 'c2',
            'student_id': '1',
            'criteria_scores': [
              {'criterion_id': 2, 'score': 7},
            ],
          },
        ],
      );
      await _showSheet(tester, [team]);
      expect(_value(tester, 'Clarity'), 9);
      expect(
        tester.widget<EvaluationScoreInput>(_picker('Clarity')).enabled,
        isFalse,
      );
      expect(team.evaluationProgress.entered, 2);
      expect(team.evaluationProgress.required, 3);
      await _tapVisible(tester, _targetTab('Individuals'));
      expect(_value(tester, 'Contribution'), 7);
      expect(
        tester.widget<EvaluationScoreInput>(_picker('Contribution')).enabled,
        isTrue,
      );
      await _chooseMember(tester, '2');
      await _tapScore(tester, 'Contribution', '8');
      expect(team.evaluationProgress.complete, isTrue);
      await _tapVisible(tester, _targetTab('Team'));
      expect(_value(tester, 'Clarity'), 9);
      expect(
        tester.widget<EvaluationScoreInput>(_picker('Clarity')).enabled,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
  );
  test(
    'scope refresh retains entered alternatives and zero scores; rubric changes do not reuse drafts',
    () {
      final previous = _team(
        evaluationContext: 'three-required',
        draftContext: 'same-rubric',
        drafts: [
          {
            'concept_key': 'c1',
            'criteria_scores': [
              {'criterion_id': 1, 'score': 0},
            ],
          },
        ],
      );
      previous.hasUnsavedChanges = true;
      final selected = _team(
        evaluationContext: 'selected-required',
        draftContext: 'same-rubric',
      );
      selected.retainDraftFrom(previous);
      expect(
        selected.draftSubmissions.single['criteria_scores'].single['score'],
        0,
      );
      expect(selected.hasUnsavedChanges, isTrue);
      final changedRubric = _team(
        evaluationContext: 'selected-required',
        draftContext: 'changed-rubric',
      );
      changedRubric.retainDraftFrom(previous);
      expect(changedRubric.draftSubmissions, isEmpty);
    },
  );
  testWidgets('configured re-defense confirmation requires fresh endorsement', (
    tester,
  ) async {
    final team = _team(canIssue: true)..isPosted = true;
    team.workflowGrade = {
      'workflow': {
        'concept_workflow': {'enabled': true},
        'assessment_policy': {'version': 1},
        'outcome_rule': {
          'outcome': 'for_redefense',
          'qualifying_score': 75,
          'allowed_verdicts': ['for_redefense'],
        },
      },
    };
    await _showSheet(tester, [team], start: false);
    await _tapVisible(
      tester,
      find.byKey(const ValueKey('grading-outcome-tab')),
    );
    final instructions = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          (widget.decoration?.hintText ?? '').startsWith(
            'Enter reasons for re-defense',
          ),
    );
    await tester.ensureVisible(instructions);
    await tester.enterText(
      instructions,
      'Revise the panel materials and present again.',
    );
    await _tapVisible(tester, find.text('Submit Verdict'));
    expect(find.textContaining('a fresh endorsement'), findsOneWidget);
    expect(find.textContaining('No new adviser endorsement'), findsNothing);
    expect(
      find.text('Require adviser verification of corrections'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Concept assessments keep independent drafts, progress, and review',
    (tester) async {
      final team = _team(
        concepts: [
          {'key': 'c1', 'title': 'First concept'},
          {'key': 'c2', 'title': 'Second concept'},
          {'key': 'c3', 'title': 'Third concept'},
        ],
      );
      await _showSheet(tester, [team]);
      await _tapScore(tester, 'Clarity', '0');
      expect(team.evaluationProgress.entered, 1);
      expect(team.evaluationProgress.required, 3);
      expect(team.evaluationProgress.complete, isFalse);
      Future<void> select(String key, String title) async {
        final row = find.byKey(ValueKey('assessment-candidate-$key'));
        if (row.evaluate().isEmpty) {
          await _tapVisible(
            tester,
            find.byKey(const ValueKey('assessment-selector')),
          );
        }
        await _tapVisible(tester, row);
      }

      await select('c2', 'Second concept');
      expect(_value(tester, 'Clarity'), isNull);
      await _tapScore(tester, 'Clarity', '10');
      await select('c1', 'First concept');
      expect(_value(tester, 'Clarity'), 0);
      await select('c3', 'Third concept');
      await _tapScore(tester, 'Clarity', '7');
      expect(team.evaluationProgress.complete, isTrue);
      expect(team.draftSubmissions.map((s) => s['concept_key']).toSet(), {
        'c1',
        'c2',
        'c3',
      });
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      expect(find.text('First concept'), findsOneWidget);
      expect(find.text('Second concept'), findsOneWidget);
      expect(find.text('Third concept'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  setUpAll(() async {
    registerFallbackValue(Uri.parse('https://example.test'));
    await loadPreviewFonts();
  });
  testWidgets(
    'selected module review submits only required work while keeping alternative drafts',
    (tester) async {
      final team = _team(
        concepts: [
          {'key': 'c2', 'title': 'Selected module'},
        ],
        drafts: [
          for (final key in ['c1', 'c2', 'c3'])
            {
              'concept_key': key,
              'student_id': null,
              'criteria_scores': [
                {'criterion_id': 1, 'score': key == 'c2' ? 8 : 6},
              ],
              'remarks': '',
            },
        ],
      );
      final client = await _showSheet(tester, [team]);
      Map<String, dynamic>? submitted;
      when(() => client.post(any(), body: any(named: 'body'))).thenAnswer((
        invocation,
      ) async {
        final uri = invocation.positionalArguments.first as Uri;
        if (uri.path.endsWith('submit-grades/')) {
          submitted =
              jsonDecode(invocation.namedArguments[#body] as String)
                  as Map<String, dynamic>;
          return _submitted(
            team,
            (submitted!['submissions'] as List).cast<Map<String, dynamic>>(),
          );
        }
        return _saved();
      });
      expect(team.evaluationProgress.required, 1);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      expect(find.text('Selected module'), findsOneWidget);
      expect(submitted, isNull);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('submit-reviewed-grades')),
      );
      expect(
        (submitted!['submissions'] as List).map((row) => row['concept_key']),
        ['c2'],
      );
      expect(team.draftSubmissions.map((row) => row['concept_key']).toSet(), {
        'c1',
        'c3',
      });
      expect(team.isPosted, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    },
  );
  test(
    'Unscored and intentional zero remain distinct; availability uses the day',
    () {
      final criterion = Criterion('Clarity', 10);
      expect(criterion.isScored, isFalse);
      criterion.score = 0;
      expect(criterion.isScored, isTrue);
      expect(_team().gradingAvailable, isTrue);
      expect(
        _team(
          date: TeamData.manilaToday.subtract(const Duration(days: 1)),
        ).gradingAvailable,
        isTrue,
      );
      expect(
        _team(
          date: TeamData.manilaToday.add(const Duration(days: 1)),
        ).gradingAvailable,
        isFalse,
      );
    },
  );
  testWidgets(
    'Opening a grade sheet requires identity verification before scoring',
    (tester) async {
      await _showSheet(tester, [_team()], start: false);
      expect(find.byType(EvaluationScoreInput), findsNothing);
      expect(find.text('Presenting members'), findsOneWidget);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('start-team-evaluation')),
      );
      expect(_picker('Clarity'), findsOneWidget);
      expect(find.text('Currently grading'), findsOneWidget);
    },
  );
  testWidgets(
    'Upcoming defense is a preparation view with no scores or verdict controls',
    (tester) async {
      await _showSheet(tester, [
        _team(date: TeamData.manilaToday.add(const Duration(days: 1))),
      ]);
      expect(find.text('Upcoming defense'), findsOneWidget);
      expect(find.byType(EvaluationScoreInput), findsNothing);
      expect(find.text('Submit Verdict'), findsNothing);
      await _tapVisible(tester, find.text('Rubric preview'));
      expect(find.text('Clarity'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Incomplete review cannot submit; intentional zero completes the team',
    (tester) async {
      final team = _team();
      final client = await _showSheet(tester, [team]);
      expect(find.text('0 of 1 scores entered'), findsOneWidget);
      expect(_targetTab('Individuals'), findsNothing);
      expect(find.text('PANEL RAW SCORE'), findsNothing);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      expect(
        tester
            .widget<ShadButton>(
              find.byKey(const ValueKey('submit-reviewed-grades')),
            )
            .enabled,
        isFalse,
      );
      verifyNever(() => client.post(any(), body: any(named: 'body')));
      await tester.pageBack();
      await tester.pumpAndSettle();
      await _tapScore(tester, 'Clarity', '0');
      expect(find.text('Your panel score 0.0%'), findsOneWidget);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: _picker('Clarity'),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text,
        '0',
      );
      expect(team.draftSubmissions.single['criteria_scores'], [
        {'criterion_id': 1, 'score': 0.0},
      ]);
      expect(team.evaluationProgress.complete, isTrue);
      expect(find.text('PANEL RAW SCORE'), findsNothing);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      expect(
        tester
            .widget<ShadButton>(
              find.byKey(const ValueKey('submit-reviewed-grades')),
            )
            .enabled,
        isTrue,
      );
      expect(find.text('0 / 10'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  for (final target in ['individual', 'both']) {
    testWidgets(
      '$target rubric keeps separate student answers and counts all required scores',
      (tester) async {
        final team = _team(target: target);
        await _showSheet(tester, [team]);
        final criterion = target == 'both' ? 'Contribution' : 'Clarity';
        if (target == 'both') {
          await _tapScore(tester, 'Clarity', '0');
          await _tapVisible(tester, _targetTab('Individuals'));
        } else {
          expect(_targetTab('Team'), findsNothing);
          expect(find.text('Team criteria'), findsNothing);
        }
        await _tapScore(tester, criterion, '7');
        expect(team.progressFor('1').complete, isTrue);
        expect(team.progressFor('2').entered, 0);
        await _chooseMember(tester, '2');
        expect(_value(tester, criterion), isNull);
        expect(find.text('Member 2 of 2'), findsOneWidget);
        expect(
          find.text(
            target == 'both' ? '1 of 2 members' : '1 of 2 members complete',
          ),
          findsOneWidget,
        );
        await _tapScore(tester, criterion, '9');
        expect(
          find.textContaining(
            '${target == 'both' ? 3 : 2}/${target == 'both' ? 3 : 2} scored',
          ),
          findsOneWidget,
        );
        expect(team.evaluationProgress.complete, isTrue);
        await _chooseMember(tester, '1');
        expect(_value(tester, criterion), 7);
        if (target == 'both') {
          await _tapVisible(tester, _targetTab('Team'));
          expect(_value(tester, 'Clarity'), 0);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'guided grading keeps four member drafts and reaches review without submitting',
    (tester) async {
      final team = _team(
        target: 'both',
        isCapstone: false,
        roster: const [
          TeamMember(id: '1', name: 'Alden VELASQUEZ', isLeader: true),
          TeamMember(id: '2', name: 'Karen EVANGELISTA'),
          TeamMember(id: '3', name: 'Ron VELASCO'),
          TeamMember(id: '4', name: 'Rona MORATALLA'),
        ],
      );
      team.panelRubric!['criteria'] = <Map<String, dynamic>>[
        ...(team.panelRubric!['criteria'] as List).cast<Map<String, dynamic>>(),
        {
          'id': 3,
          'name': 'System functionality',
          'max_score': 10,
          'target_type': 'team',
        },
        {
          'id': 4,
          'name': 'Technical understanding',
          'max_score': 10,
          'target_type': 'individual',
        },
      ];
      final client = await _showSheet(tester, [team]);
      await _tapScore(tester, 'Clarity', '0');
      await _tapScore(tester, 'System functionality', '9');
      expect(find.text('Member 1 of 4'), findsNothing);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      expect(find.text('Member 1 of 4'), findsOneWidget);
      expect(find.byKey(const ValueKey('student-selector-2')), findsNothing);
      await tester.ensureVisible(find.text('Proposal rubric'));
      await tester.pumpAndSettle();
      await capturePreview(
        tester,
        find.byKey(const ValueKey('grading-preview')),
        'guided-grading-members-light',
      );
      await _tapScore(tester, 'Contribution', '0');
      await _tapScore(tester, 'Technical understanding', '7');
      expect(find.text('Scoring Alden VELASQUEZ'), findsOneWidget);
      await _tapVisible(tester, find.text('Optional feedback'));
      final feedback = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'Feedback for Alden VELASQUEZ',
      );
      await tester.ensureVisible(feedback);
      await tester.enterText(feedback, 'Explain the implementation decisions.');
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      expect(find.text('Scoring Karen EVANGELISTA'), findsOneWidget);
      expect(_value(tester, 'Contribution'), isNull);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('previous-evaluation-member')),
      );
      expect(_value(tester, 'Contribution'), 0);
      expect(_value(tester, 'Technical understanding'), 7);
      await _tapVisible(tester, find.text('Optional feedback'));
      expect(
        tester.widget<TextField>(feedback).controller!.text,
        'Explain the implementation decisions.',
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      for (var member = 2; member <= 4; member++) {
        await _tapScore(tester, 'Contribution', '8');
        await _tapScore(tester, 'Technical understanding', '9');
        if (member < 4) {
          await _tapVisible(
            tester,
            find.byKey(const ValueKey('next-evaluation-member')),
          );
        }
      }
      expect(team.evaluationProgress.required, 10);
      expect(team.evaluationProgress.complete, isTrue);
      expect(
        find.byKey(const ValueKey('next-evaluation-member')),
        findsNothing,
      );
      expect(
        team.draftSubmissions.firstWhere(
          (row) => row['student_id'] == 1,
        )['remarks'],
        'Explain the implementation decisions.',
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      expect(
        tester
            .widget<ShadButton>(
              find.byKey(const ValueKey('submit-reviewed-grades')),
            )
            .enabled,
        isTrue,
      );
      expect(team.isPosted, isFalse);
      final requests = verify(
        () => client.post(captureAny(), body: any(named: 'body')),
      ).captured.cast<Uri>();
      expect(
        requests.every((uri) => uri.path.endsWith('/grade-draft/')),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'failed and pending draft saves keep the current target and member',
    (tester) async {
      final team = _team(target: 'both');
      final client = await _showSheet(tester, [team]);
      final pending = Completer<http.Response>();
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) => pending.future);
      await _tapScore(tester, 'Clarity', '0');
      await _tapVisible(tester, _targetTab('Individuals'));
      expect(_picker('Clarity'), findsOneWidget);
      expect(
        tester
            .widget<ShadButton>(
              find.byKey(const ValueKey('next-evaluation-member')),
            )
            .enabled,
        isFalse,
      );
      final tabs = tester.widget<ShadTabs<bool>>(
        find.descendant(
          of: find.byKey(const ValueKey('evaluation-target-tabs')),
          matching: find.byType(ShadTabs<bool>),
        ),
      );
      expect(tabs.value, isFalse);
      pending.complete(http.Response('{"detail":"Offline"}', 503));
      await tester.pumpAndSettle();
      expect(_value(tester, 'Clarity'), 0);
      expect(find.textContaining('Couldn’t save draft'), findsOneWidget);
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) async => _saved());
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      expect(find.text('Scoring Alice'), findsOneWidget);
      await _tapScore(tester, 'Contribution', '7');
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) async => http.Response('{"detail":"Offline"}', 503));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      expect(find.text('Scoring Alice'), findsOneWidget);
      expect(_value(tester, 'Contribution'), 7);
      expect(team.hasUnsavedChanges, isTrue);
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) async => _saved());
      await _chooseMember(tester, '2');
      expect(find.text('Scoring Bob'), findsOneWidget);
      expect(_value(tester, 'Contribution'), isNull);
      expect(team.isPosted, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'next unscored preserves the previous concept and opens the next incomplete assessment',
    (tester) async {
      final team = _team(
        target: 'both',
        concepts: [
          {'key': 'c1', 'title': 'First concept'},
          {'key': 'c2', 'title': 'Second concept'},
        ],
      );
      await _showSheet(tester, [team]);
      await _tapScore(tester, 'Clarity', '0');
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      await _tapScore(tester, 'Contribution', '7');
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('next-evaluation-member')),
      );
      await _tapScore(tester, 'Contribution', '9');
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('more-grading-actions')),
      );
      await _tapVisible(tester, find.text('Next unscored'));
      expect(find.text('Concept 2 of 2'), findsOneWidget);
      expect(_value(tester, 'Clarity'), isNull);
      expect(
        team.draftSubmissions
            .where((row) => row['concept_key'] == 'c1')
            .expand((row) => row['criteria_scores'] as List)
            .map((row) => row['score']),
        [0, 7, 9],
      );
      expect(team.evaluationProgress.entered, 3);
      expect(team.evaluationProgress.required, 6);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Only the named review confirmation submits and locks the exact scores',
    (tester) async {
      final team = _team();
      final client = await _showSheet(tester, [team]);
      when(() => client.post(any(), body: any(named: 'body'))).thenAnswer(
        (call) async =>
            (call.positionalArguments.first as Uri).path.contains(
              'submit-grades',
            )
            ? _submitted(
                team,
                (jsonDecode(call.namedArguments[#body] as String)['submissions']
                        as List)
                    .cast<Map<String, dynamic>>(),
              )
            : _saved(),
      );
      await _tapScore(tester, 'Clarity', '9');
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      expect(team.isPosted, isFalse);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('submit-reviewed-grades')),
      );
      final calls = verify(
        () => client.post(captureAny(), body: captureAny(named: 'body')),
      ).captured;
      final submitBody =
          json.decode(
                calls[calls.indexWhere(
                          (item) =>
                              item is Uri &&
                              item.path.contains('submit-grades'),
                        ) +
                        1]
                    as String,
              )
              as Map;
      expect(submitBody['schedule_id'], 20);
      expect(submitBody['evaluation_context'], 'context-20-team');
      expect(submitBody['submissions'][0]['criteria_scores'][0]['score'], 9);
      expect(team.isPosted, isTrue);
      expect(team.evaluationProgress.complete, isTrue);
      expect(find.byType(EvaluationScoreInput), findsNothing);
      expect(find.textContaining('Submitted · Locked'), findsNothing);
      expect(find.textContaining('Submitted'), findsWidgets);
      await tester.pump(const Duration(seconds: 4));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('documenter-led submission stays in evaluation without Outcome', (
    tester,
  ) async {
    final team = _team(
      concepts: [
        {'key': 'c1', 'title': 'Alumni Career Tracker'},
      ],
    );
    team.workflowGrade = {
      'workflow': {
        'deliberation': {'revision_mode': 'documenter'},
      },
    };
    final client = await _showSheet(tester, [team]);
    when(() => client.post(any(), body: any(named: 'body'))).thenAnswer(
      (call) async =>
          (call.positionalArguments.first as Uri).path.contains('submit-grades')
          ? _submitted(
              team,
              (jsonDecode(call.namedArguments[#body] as String)['submissions']
                      as List)
                  .cast<Map<String, dynamic>>(),
            )
          : _saved(),
    );
    await _tapScore(tester, 'Clarity', '9');
    await _tapVisible(tester, find.byKey(const ValueKey('review-evaluation')));
    await _tapVisible(
      tester,
      find.byKey(const ValueKey('submit-reviewed-grades')),
    );
    expect(team.isPosted, isTrue);
    expect(team.submittedSubmissions.single['concept_key'], 'c1');
    expect(find.text('Evaluation submitted · Outcome pending'), findsOneWidget);
    expect(find.byKey(const ValueKey('grading-outcome-tab')), findsNothing);
    expect(find.byKey(const ValueKey('outcome-footer')), findsNothing);
    expect(find.byKey(const ValueKey('evaluation-scroll')), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Submitted team has a compact green chooser indicator', (
    tester,
  ) async {
    final team = _team()..isPosted = true;
    await pumpDefensysWidget(
      tester,
      TeamGradeChooser(
        teams: [team],
        current: team,
        onConfirm: (_) async => null,
      ),
    );
    final submittedBadge = find.byKey(const ValueKey('submitted-status-20-20'));
    expect(submittedBadge, findsOneWidget);
    expect(find.text('Submitted'), findsOneWidget);
    expect(find.textContaining('Submitted · Locked'), findsNothing);
    expect(
      (tester.widget<Container>(submittedBadge).decoration as BoxDecoration)
          .color,
      DefensysTokens.successBg,
    );
  });
  testWidgets('Submitted scores keep their status without an extra notice', (
    tester,
  ) async {
    for (final isCapstone in [true, false]) {
      final team = _team(isCapstone: isCapstone)..isPosted = true;
      await _showSheet(tester, [team], start: false);
      expect(find.text('Your grades are submitted'), findsNothing);
      expect(find.textContaining('official stage verdict'), findsNothing);
      expect(find.text('Panel Chair Official Verdict'), findsNothing);
      expect(find.text('View scores'), findsOneWidget);
      expect(find.textContaining('Submitted'), findsWidgets);
    }
  });
  testWidgets(
    'Draft hydration restores zero without filling unanswered scores',
    (tester) async {
      final team = _team(
        target: 'both',
        drafts: [
          {
            'student_id': null,
            'criteria_scores': [
              {'criterion_id': 1, 'score': 0},
            ],
            'remarks': 'Review prototype',
          },
        ],
      );
      await _showSheet(tester, [team]);
      expect(_value(tester, 'Clarity'), 0);
      expect(find.text('1 of 3 scores entered'), findsOneWidget);
      await _tapVisible(tester, _targetTab('Individuals'));
      expect(_value(tester, 'Contribution'), isNull);
      expect(find.text('Draft saved'), findsOneWidget);
    },
  );
  testWidgets(
    'Autosave uses the owning schedule and shows saved only after acknowledgement',
    (tester) async {
      final client = _HttpClient();
      final team = _team();
      await _showSheet(tester, [team], client: client);
      final response = Completer<http.Response>();
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) => response.future);
      await _tapScore(tester, 'Clarity', '0');
      expect(find.textContaining('Changes pending'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 850));
      expect(find.textContaining('Saving draft…'), findsOneWidget);
      expect(find.textContaining('Draft saved'), findsNothing);
      expect(team.hasUnsavedChanges, isTrue);
      response.complete(_saved());
      await tester.pumpAndSettle();
      final payload =
          json.decode(
                verify(
                      () => client.post(any(), body: captureAny(named: 'body')),
                    ).captured.single
                    as String,
              )
              as Map;
      expect(payload['evaluation_context'], 'context-20-team');
      expect(payload['schedule_id'], '20');
      expect(payload['submissions'][0]['criteria_scores'][0]['score'], 0);
      expect(team.hasUnsavedChanges, isFalse);
      expect(team.isPosted, isFalse);
      expect(find.textContaining('Draft saved'), findsOneWidget);
      expect(find.text('Draft saved. You can continue later.'), findsNothing);
    },
  );
  testWidgets(
    'Preview and cancel never change a team; failed save blocks a confirmed switch',
    (tester) async {
      final first = _team();
      final second = _team(id: '21', target: 'individual');
      final client = await _showSheet(tester, [first, second]);
      await _tapScore(tester, 'Clarity', '8');
      await tester.ensureVisible(find.text('Proposal rubric'));
      await tester.pumpAndSettle();
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) async => http.Response('{"detail":"Offline"}', 503));
      await _tapVisible(tester, find.text('Change team'));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('preview-team-21-21')),
      );
      expect(find.text('Team preview'), findsOneWidget);
      await capturePreview(
        tester,
        find
            .ancestor(
              of: find.text('Team preview'),
              matching: find.byType(RepaintBoundary),
            )
            .first,
        'panel-team-preview',
      );
      expect(first.hasUnsavedChanges, isTrue);
      await tester.tap(find.byTooltip('Keep current team'));
      await tester.pumpAndSettle();
      expect(_value(tester, 'Clarity'), 8);
      await _tapVisible(tester, find.text('Change team'));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('preview-team-21-21')),
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('confirm-team-selection')),
      );
      // The preview list builds this notice after the expanded team details.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('team-switch-error')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const ValueKey('team-switch-error')), findsOneWidget);
      expect(second.hasDraft, isFalse);
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) async => _saved());
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('confirm-team-selection')),
      );
      expect(find.text('Individual evaluation'), findsOneWidget);
      expect(_value(tester, 'Clarity'), isNull);
      expect(first.hasUnsavedChanges, isFalse);
      await _tapVisible(tester, find.text('Change team'));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('preview-team-20-20')),
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('confirm-team-selection')),
      );
      expect(_value(tester, 'Clarity'), 8);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Edits during an in-flight save require a second acknowledgement before leaving',
    (tester) async {
      final key = GlobalKey<GradeSheetTabState>();
      final team = _team();
      final client = await _showSheet(tester, [team], sheetKey: key);
      final first = Completer<http.Response>();
      final second = Completer<http.Response>();
      var calls = 0;
      when(
        () => client.post(any(), body: any(named: 'body')),
      ).thenAnswer((_) => ++calls == 1 ? first.future : second.future);
      await _tapScore(tester, 'Clarity', '7');
      await tester.pump(const Duration(milliseconds: 850));
      await _tapScore(tester, 'Clarity', '9');
      bool? mayLeave;
      unawaited(
        key.currentState!.savePendingChanges().then(
          (value) => mayLeave = value,
        ),
      );
      first.complete(_saved());
      await tester.pumpAndSettle();
      expect(mayLeave, isNull);
      expect(team.hasUnsavedChanges, isTrue);
      second.complete(_saved());
      await tester.pumpAndSettle();
      expect(mayLeave, isTrue);
      expect(team.hasUnsavedChanges, isFalse);
      final bodies =
          verify(() => client.post(any(), body: captureAny(named: 'body')))
              .captured
              .cast<String>()
              .map((body) => json.decode(body) as Map)
              .toList();
      expect(
        bodies.map(
          (body) => body['submissions'][0]['criteria_scores'][0]['score'],
        ),
        [7, 9],
      );
    },
  );
  testWidgets(
    'typed decimals autosave and review retains the score; invalid text blocks review and saving',
    (tester) async {
      final team = _team();
      (team.panelRubric!['criteria'] as List).single['max_score'] = 100;
      final sheetKey = GlobalKey<GradeSheetTabState>();
      final client = await _showSheet(tester, [team], sheetKey: sheetKey);
      await _tapScore(tester, 'Clarity', '87.5');
      await tester.pump(const Duration(milliseconds: 850));
      await tester.pumpAndSettle();
      final body =
          json.decode(
                verify(
                      () => client.post(any(), body: captureAny(named: 'body')),
                    ).captured.single
                    as String,
              )
              as Map;
      expect(body['submissions'][0]['criteria_scores'][0]['score'], 87.5);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      expect(find.text('87.5 / 100'), findsOneWidget);
      await _tapVisible(tester, find.byKey(const ValueKey('review-edit-team')));
      expect(_value(tester, 'Clarity'), 87.5);
      final field = find.descendant(
        of: _picker('Clarity'),
        matching: find.byType(EditableText),
      );
      await _tapScore(tester, 'Clarity', '101');
      await tester.pump(const Duration(milliseconds: 850));
      await tester.pumpAndSettle();
      expect(_value(tester, 'Clarity'), isNull);
      expect(tester.widget<EditableText>(field).controller.text, '101');
      expect(find.text('Fix invalid scores'), findsOneWidget);
      expect(await sheetKey.currentState!.savePendingChanges(), isFalse);
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('review-evaluation')),
      );
      expect(
        find.byKey(const ValueKey('submit-reviewed-grades')),
        findsNothing,
      );
      await _tapVisible(tester, find.text('Change team'));
      expect(
        find.byKey(const ValueKey('confirm-team-selection')),
        findsNothing,
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('more-grading-actions')),
      );
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('save-evaluation-draft')),
      );
      expect(tester.widget<EditableText>(field).controller.text, '101');
      verifyNever(() => client.post(any(), body: any(named: 'body')));
      await _tapScore(tester, 'Clarity', '0');
      expect(await sheetKey.currentState!.savePendingChanges(), isTrue);
      await tester.pumpAndSettle();
      expect(team.evaluationProgress.complete, isTrue);
      expect(_value(tester, 'Clarity'), 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('invalid scores stay visible when changing evaluation target', (
    tester,
  ) async {
    final team = _team(target: 'both');
    await _showSheet(tester, [team]);
    await _tapScore(tester, 'Clarity', '11');
    await _tapVisible(tester, _targetTab('Individuals'));
    expect(_picker('Clarity'), findsOneWidget);
    expect(_picker('Contribution'), findsNothing);
    expect(find.text('Enter a score from 0 to 10.'), findsOneWidget);
    await _tapScore(tester, 'Clarity', '8.25');
    await _tapVisible(tester, _targetTab('Individuals'));
    expect(_picker('Contribution'), findsOneWidget);
    await _tapVisible(tester, _targetTab('Team'));
    expect(_value(tester, 'Clarity'), 8.25);
    expect(tester.takeException(), isNull);
  });

  testWidgets('focused score and footer remain above the phone keyboard', (
    tester,
  ) async {
    await _showSheet(tester, [_team()], width: 390);
    addTearDown(tester.view.resetViewInsets);
    final field = find.descendant(
      of: _picker('Clarity'),
      matching: find.byType(EditableText),
    );
    await tester.ensureVisible(field);
    await tester.tap(field);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(tester.getRect(field).bottom, lessThanOrEqualTo(544));
    expect(
      tester.getRect(find.byKey(const ValueKey('evaluation-footer'))).bottom,
      lessThanOrEqualTo(544),
    );
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 390.0, 800.0]) {
    testWidgets('Grading and team preview fit at $width', (tester) async {
      final team = _team(target: 'both');
      await _showSheet(tester, [team, _team(id: '21')], width: width);
      await _tapScore(tester, 'Clarity', '8');
      await capturePreview(
        tester,
        find.byKey(const ValueKey('grading-preview')),
        'grading-team-${width.toInt()}',
      );
      await _tapVisible(tester, _targetTab('Individuals'));
      await _tapScore(tester, 'Contribution', '7');
      await tester.ensureVisible(find.text('Proposal rubric'));
      await tester.pumpAndSettle();
      await capturePreview(
        tester,
        find.byKey(const ValueKey('grading-preview')),
        'grading-student-${width.toInt()}',
      );
      await _tapVisible(tester, find.text('Change team'));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('preview-team-21-21')),
      );
      expect(
        find.byKey(const ValueKey('confirm-team-selection')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'Dark grading, student selectors and preview wrap long names on a small phone',
    (tester) async {
      final team = _team(target: 'both', longNames: true);
      await _showSheet(tester, [team, _team(id: '21')], width: 320, dark: true);
      await _tapScore(tester, 'Clarity', '8');
      await _tapVisible(tester, _targetTab('Individuals'));
      await _tapScore(tester, 'Contribution', '7');
      await tester.ensureVisible(find.text('Proposal rubric'));
      await tester.pumpAndSettle();
      await capturePreview(
        tester,
        find.byKey(const ValueKey('grading-preview')),
        'grading-dark-320',
      );
      await _tapVisible(tester, find.text('Change team'));
      await _tapVisible(
        tester,
        find.byKey(const ValueKey('preview-team-20-20')),
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Upcoming assignments remain accessible and filter separately from grading',
    (tester) async {
      int? opened;
      final upcoming = _team(
        date: TeamData.manilaToday.add(const Duration(days: 1)),
      );
      await pumpDefensysWidget(
        tester,
        AssignmentsTab(teams: [upcoming], onOpenGradeSheet: (i) => opened = i),
      );
      expect(find.text('View Defense'), findsOneWidget);
      expect(find.text('Grade Team'), findsNothing);
      await tester.tap(find.text('View Defense'));
      expect(opened, 0);
      await tester.tap(find.text('Needs Grading').first);
      await tester.pumpAndSettle();
      expect(find.text('Team SkyLedger'), findsNothing);
      await tester.tap(find.text('Upcoming').first);
      await tester.pumpAndSettle();
      expect(find.text('Team SkyLedger'), findsOneWidget);
    },
  );
  testWidgets(
    'Defense materials keep deliverable name and file details with view action',
    (tester) async {
      await _showSheet(tester, [
        _team(
          materials: [
            {
              'id': 'concept_paper',
              'label': 'Concept Paper',
              'file_name': 'SkyLedger_Concept_Paper.pdf',
              'file_url': '/media/deliverables/2026/10/concept_paper.pdf',
            },
          ],
        ),
      ]);
      expect(find.text('Defense materials'), findsOneWidget);
      expect(find.text('Concept Paper'), findsOneWidget);
      expect(find.text('SkyLedger_Concept_Paper.pdf'), findsOneWidget);
      expect(find.text('View'), findsOneWidget);
    },
  );
}
