import 'dart:async';

import 'package:defensys/screens/web/admin/grade_center/grade_masterlist.dart';
import 'package:defensys/screens/web/admin/grade_center/outcome_dissemination_dialog.dart';
import 'package:defensys/services/auth_provider.dart';
import 'package:defensys/services/grading/grade_masterlist_provider.dart';
import 'package:defensys/services/grading/outcome_dissemination_provider.dart';
import 'package:defensys/services/network/authenticated_client.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

class _Admin extends AuthNotifier {
  @override
  AuthState build() =>
      const AuthState(isRestoring: false, user: {'id': 1, 'role': 'admin'});
}

class _Api implements OutcomeDisseminationApi {
  final batches = <String>[], tokens = <String>[];
  int previewCalls = 0, holdCalls = 0;
  bool timeoutOnce = false, twoTeams = false;
  int manyTeams = 0;
  List<int>? selected;

  Map<String, dynamic> _entry(int id, String team, List<int> recipients) => {
    'grade_id': id,
    'fingerprint': 'fp-$id',
    'recipient_ids': recipients,
    'metadata': {'version': 'v1', 'schedule_id': id},
    'snapshot': {
      'team_id': id,
      'team_name': team,
      'attempt': 1,
      'schedule_id': id,
      'verdict': 'approved',
    },
  };

  @override
  AuthenticatedHttpClient get client =>
      throw StateError('This test uses the API boundary.');
  @override
  Future<Map<String, dynamic>> preview(
    Map<String, String> filters,
    List<int>? gradeIds,
  ) async {
    previewCalls++;
    selected = gradeIds;
    if (manyTeams > 0) {
      const names = [
        'Atlas',
        'Borealis',
        'Circuit Minds',
        'CodeCrafters',
        'Quadvision',
        'SysIgnite',
        'BulleTech',
        'P3R1',
        'Site Avengers',
      ];
      const verdicts = [
        'approved',
        'approved_with_revisions',
        'for_redefense',
        'approved',
      ];
      final entries = [
        for (var i = 0; i < manyTeams; i++)
          {
            ..._entry(60 + i, names[i % names.length], [
              i * 4,
              i * 4 + 1,
              i * 4 + 2,
              i * 4 + 3,
            ]),
            'snapshot': {
              'team_id': 60 + i,
              'team_name': names[i % names.length],
              'attempt': 1,
              'schedule_id': 60 + i,
              'verdict': verdicts[i % verdicts.length],
              'approved_title':
                  'UNITY PILLAR: A BIOMETRIC-BASED DAILY TIME RECORD (DTR) AND ATTENDANCE MONITORING SYSTEM',
              'verdict_remarks': i == 0
                  ? 'Clarify the module boundaries before the final hearing.'
                  : '',
            },
          },
      ];
      return {
        'review_token': 'many-token',
        'team_count': manyTeams,
        'student_count': manyTeams * 4,
        'excluded_count': 2,
        'selection_mode': 'matching_ready',
        'context': {'assessment_label': 'Final Defense'},
        'entries': entries,
        'excluded': [
          {
            'team_name': 'Hexa Core',
            'label': 'Awaiting evaluation',
            'reason': 'Every required panel evaluation must be submitted.',
          },
          {
            'team_name': 'Nova',
            'label': 'On hold',
            'reason': 'Awaiting administrative review',
          },
        ],
      };
    }
    if (twoTeams) {
      final entries = [
        _entry(51, 'Team Atlas', [1, 2]),
        _entry(52, 'Team Borealis', [3, 4, 5]),
      ].where((e) => gradeIds == null || gradeIds.contains(e['grade_id']));
      return {
        'review_token': gradeIds == null ? 'all-token' : 'subset-token',
        'team_count': entries.length,
        'student_count': 5,
        'excluded_count': 0,
        'selection_mode': gradeIds == null ? 'matching_ready' : 'selected',
        'context': {'assessment_label': 'Proposal defense'},
        'entries': entries.toList(),
        'excluded': [],
      };
    }
    return {
      'review_token': 'fixed-reviewed-team-attempt',
      'team_count': 1,
      'student_count': 3,
      'excluded_count': 4,
      'selection_mode': gradeIds == null ? 'matching_ready' : 'selected',
      'context': {'assessment_label': 'Proposal defense'},
      'entries': [
        {
          'grade_id': 51,
          'metadata': {'version': 'v1', 'schedule_id': 12},
          'snapshot': {
            'team_id': 10,
            'team_name': 'Team Atlas',
            'attempt': 1,
            'schedule_id': 12,
            'verdict': 'approved',
            'approved_title': 'Campus platform',
            'verdict_remarks': 'Clarify the project scope.',
          },
        },
      ],
      'excluded': [],
    };
  }

  @override
  Future<Map<String, dynamic>> confirm(String token, String batchId) async {
    batches.add(batchId);
    tokens.add(token);
    if (timeoutOnce && batches.length == 1) {
      throw TimeoutException('Connection timed out; retry confirmation.');
    }
    return {'team_count': 1};
  }

  @override
  Future<Map<String, dynamic>> hold(
    int gradeId,
    Map<String, dynamic> metadata,
    bool held,
    String reason,
  ) async {
    holdCalls++;
    return {'status': held ? 'held' : 'ready'};
  }

  @override
  Future<Map<String, dynamic>> history(Map<String, String> filters) async => {
    'batches': [],
  };
}

Map<String, dynamic> _masterlist(String query) {
  final teams = Uri.splitQueryString(query)['entity'] == 'teams';
  return {
    'context': {
      'scope': 'capstone',
      'coverage': 'assessment',
      'assessment_id': 4,
      'semester_id': 7,
      'academic_period': '2026–2027 First semester',
      'assessment_label': 'Proposal defense',
    },
    'dissemination': {'can_manage': true, 'ready': 1, 'released': 0},
    'page': 1,
    'page_size': 25,
    'total': teams ? 1 : 2,
    'options': {
      'sections': [],
      'statuses': [],
      'sessions': [],
      'dissemination_statuses': [
        {'value': 'ready', 'label': 'Ready for release'},
      ],
    },
    'rows': List.generate(
      teams ? 1 : 2,
      (index) => {
        'id': teams ? 10 : index + 1,
        'student_id': teams ? null : index + 1,
        'name': teams ? 'Team Atlas' : 'Student ${index + 1}',
        'student_number': '2026-00${index + 1}',
        'section': 'BSIT 4A',
        'team_name': 'Team Atlas',
        'assessments': [
          {
            'grade_id': 51,
            'assessment_id': 4,
            'team': {
              'id': 10,
              'name': 'Team Atlas',
              'project_title': 'Campus platform',
            },
            'components': {},
            'final_grade': null,
            'evaluators': [],
            'status': 'pending',
            'status_label': 'Pending publication',
            'outcome': 'Approved',
            'missing_components': [],
            'dissemination': {
              'status': 'ready',
              'label': 'Ready for release',
              'can_release': true,
              'schedule_id': 12,
              'version': 'v1',
            },
          },
        ],
      },
    ),
  };
}

void main() {
  const filters = {
    'scope': 'capstone',
    'defense_stage_id': '4',
    'semester_id': '7',
  };

  testWidgets(
    'review retains the batch identity after a confirmation timeout',
    (tester) async {
      final api = _Api()..timeoutOnce = true;
      await pumpDefensysWidget(
        tester,
        Builder(
          builder: (context) => ElevatedButton(
            onPressed: () =>
                showOutcomeDisseminationDialog(context, filters: filters),
            child: const Text('Open review'),
          ),
        ),
        overrides: [outcomeDisseminationApiProvider.overrideWithValue(api)],
      );
      await tester.tap(find.text('Open review'));
      await tester.pumpAndSettle();
      expect(find.text('Disseminate 1 outcome?'), findsOneWidget);
      expect(
        find.textContaining('stay private until a later release'),
        findsOneWidget,
      );
      expect(api.batches, isEmpty);
      await tester.tap(find.text('Disseminate 1 outcome'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Connection timed out'), findsOneWidget);
      await tester.tap(find.text('Disseminate 1 outcome'));
      await tester.pumpAndSettle();
      expect(api.batches.length, 2);
      expect(api.batches[0], api.batches[1]);
      expect(api.previewCalls, 1);
      expect(find.text('Disseminate 1 outcome?'), findsNothing);
    },
  );

  testWidgets('review lets the admin release only the ticked teams', (
    tester,
  ) async {
    final api = _Api()..twoTeams = true;
    await pumpDefensysWidget(
      tester,
      Builder(
        builder: (context) => ElevatedButton(
          onPressed: () =>
              showOutcomeDisseminationDialog(context, filters: filters),
          child: const Text('Open review'),
        ),
      ),
      overrides: [outcomeDisseminationApiProvider.overrideWithValue(api)],
    );
    await tester.tap(find.text('Open review'));
    await tester.pumpAndSettle();
    expect(find.text('Disseminate 2 outcomes?'), findsOneWidget);
    expect(find.text('2 of 2'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);

    await tester.tap(
      find.bySemanticsLabel('Include Team Borealis'),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    expect(find.text('Disseminate 1 outcome?'), findsOneWidget);
    expect(find.text('1 of 2'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);

    await tester.tap(find.text('Disseminate 1 outcome'));
    await tester.pumpAndSettle();
    expect(api.selected, [51]);
    expect(api.tokens, ['subset-token']);
    expect(find.text('Disseminate 1 outcome?'), findsNothing);
  });

  testWidgets('unticking every team disables release', (tester) async {
    final api = _Api()..twoTeams = true;
    await pumpDefensysWidget(
      tester,
      Builder(
        builder: (context) => ElevatedButton(
          onPressed: () =>
              showOutcomeDisseminationDialog(context, filters: filters),
          child: const Text('Open review'),
        ),
      ),
      overrides: [outcomeDisseminationApiProvider.overrideWithValue(api)],
    );
    await tester.tap(find.text('Open review'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.bySemanticsLabel('Select all ready teams'),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disseminate 0 outcomes'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(api.tokens, isEmpty);
  });

  testWidgets(
    'existing masterlist views retain grades and a team row scopes dissemination',
    (tester) async {
      final api = _Api();
      await pumpDefensysWidget(
        tester,
        const SingleChildScrollView(
          child: GradeMasterlist(
            groupKey: 'capstone|Proposal defense',
            scope: 'capstone',
            stageLabel: 'Proposal defense',
            initialSemesterId: 7,
            initialAssessmentId: 4,
          ),
        ),
        overrides: [
          authProvider.overrideWith(_Admin.new),
          outcomeDisseminationApiProvider.overrideWithValue(api),
          gradeMasterlistDataProvider.overrideWith(
            (ref, query) async => _masterlist(query),
          ),
        ],
      );
      expect(find.text('Student Grades'), findsOneWidget);
      expect(find.text('Team Grades'), findsOneWidget);
      expect(find.text('Individual final'), findsOneWidget);
      expect(find.text('Disseminate outcomes (1)'), findsOneWidget);
      await tester.tap(find.text('Team Grades'));
      await tester.pumpAndSettle();
      expect(find.text('Team final'), findsOneWidget);
      expect(find.byType(ShadCheckbox), findsNothing);
      final release = find.text('Ready for release').last;
      await tester.ensureVisible(release);
      await tester.pumpAndSettle();
      await tester.tap(release);
      await tester.pumpAndSettle();
      expect(api.selected, [51]);
      expect(find.textContaining('Selected team'), findsOneWidget);
    },
  );

  testWidgets('removing a hold never confirms a release', (tester) async {
    final api = _Api();
    await pumpDefensysWidget(
      tester,
      Builder(
        builder: (context) => ElevatedButton(
          onPressed: () => showOutcomeDisseminationDialog(
            context,
            filters: filters,
            statusCell: const {
              'grade_id': 51,
              'dissemination': {
                'status': 'held',
                'label': 'On hold',
                'version': 'v1',
                'schedule_id': 12,
                'reason': 'Awaiting administrative review',
              },
            },
          ),
          child: const Text('Review hold'),
        ),
      ),
      overrides: [outcomeDisseminationApiProvider.overrideWithValue(api)],
    );
    await tester.tap(find.text('Review hold'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove hold'));
    await tester.pumpAndSettle();
    expect(api.holdCalls, 1);
    expect(api.batches, isEmpty);
  });

  for (final width in [320.0, 390.0, 1100.0]) {
    for (final dark in [false, true]) {
      testWidgets('multi-team review fits $width pixels dark=$dark', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await loadPreviewFonts();
        await pumpDefensysWidget(
          tester,
          const OutcomeDisseminationDialog(filters: filters),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
          overrides: [
            outcomeDisseminationApiProvider.overrideWithValue(
              _Api()..manyTeams = 8,
            ),
          ],
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.bySemanticsLabel('Include Borealis'),
          warnIfMissed: false,
        );
        await tester.tap(find.byTooltip('Show details').first);
        await tester.tap(find.textContaining('not included'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('7 of 8'), findsOneWidget);
        expect(find.text('Disseminate 7 outcomes'), findsOneWidget);
        await capturePreview(
          tester,
          find.byType(OutcomeDisseminationDialog),
          'outcome-dissemination/many-${width.toInt()}-$dark',
          viewport: true,
        );
      });

      testWidgets('release review fits $width pixels dark=$dark', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await loadPreviewFonts();
        await pumpDefensysWidget(
          tester,
          const OutcomeDisseminationDialog(filters: filters),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
          overrides: [
            outcomeDisseminationApiProvider.overrideWithValue(_Api()),
          ],
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Disseminate 1 outcome'), findsOneWidget);
        await capturePreview(
          tester,
          find.byType(OutcomeDisseminationDialog),
          'outcome-dissemination/review-${width.toInt()}-$dark',
          viewport: true,
        );
      });
    }
  }
}
