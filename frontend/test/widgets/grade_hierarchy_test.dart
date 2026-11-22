import 'package:defensys/screens/web/admin/grade_center/grade_center_shared.dart';
import 'package:defensys/screens/web/admin/grade_center/grade_center_event_teams_screen.dart';
import 'package:defensys/screens/web/admin/grade_center/grade_masterlist.dart';
import 'package:defensys/screens/web/admin/grade_center/grade_center_team_detail_screen.dart';
import 'package:defensys/services/auth_provider.dart';
import 'package:defensys/services/grade_center_provider.dart';
import 'package:defensys/services/grading/grade_masterlist_provider.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/grading/panel_deliberation_panel.dart';
import 'package:defensys/widgets/shadcn/defensys_shadcn_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/capture_preview.dart';
import '../helpers/pump_app.dart';

const _decision = <String, dynamic>{
  'verdict': 'approved_with_revisions',
  'selected_title':
      'AI-Powered Waste Sorting & Recyclable Material Identification System',
  'revision_entries': [
    {'label': 'Manuscript', 'severity': 'minor'},
    {
      'label': 'System',
      'severity': 'major',
      'instructions':
          'Improve text recognition for the required demonstration.',
    },
  ],
  'demo_requirements': [
    {'text': 'Demonstrate OCR with recyclable materials.'},
  ],
  'recording_method': 'documenter_minutes',
  'recorded_by_name': 'Jonathan Beltran',
};

const _grade = <String, dynamic>{
  'id': 69,
  'team_id': 10,
  'scope': 'capstone',
  'team_name': 'Team EcoSort',
  'stage_label': 'Concept Proposal',
  'project_title':
      'AI-Powered Waste Sorting & Recyclable Material Identification System',
  'display_semester': '2nd Semester, A.Y. 2025–2026',
  'adviser_name': 'Renato Villanueva',
  'schedule_id': 10,
  'minutes_status': 'submitted',
  'verdict': 'approved_with_revisions',
  'weights': {'panel': 100, 'adviser': 0, 'peer': 0},
  'panel_score': 90,
  'final_grade': 90,
  'workflow': {
    'outcome_rule': {'automatic': true},
    'deliberation': {'revision_mode': 'documenter', 'decision': _decision},
  },
  'members': [
    {'student_id': 1, 'name': 'Maria Santos', 'is_leader': true},
  ],
};

class _Grades extends GradeCenterNotifier {
  @override
  GradeCenterState build() => const GradeCenterState(
    grades: [_grade],
    activeSemester: {'id': 7},
    groupSettings: {
      'capstone|Concept Proposal': {
        'defense_stage_id': 1,
        'peer_enabled': false,
        'grading_total_team_count': 1,
        'grading_ready_team_count': 1,
      },
    },
  );

  @override
  Future<bool> refreshGrade(int id) async => true;
}

class _Admin extends AuthNotifier {
  @override
  AuthState build() =>
      const AuthState(isRestoring: false, user: {'id': 1, 'role': 'admin'});
}

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      'student and team controls align with release filters dark=$dark',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await loadPreviewFonts(force: true);
        await pumpDefensysWidget(
          tester,
          GradeCenterEventTeamsScreen(
            groupKey: 'capstone|Concept Proposal',
            scope: 'capstone',
            stageLabel: 'Concept Proposal',
            title: 'Concept Proposal',
            initialSemesterId: 7,
            initialAssessmentId: 1,
            onBack: () {},
            onOpenTeamDetail: (_, _) {},
          ),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.lightTheme,
          overrides: [
            gradeCenterProvider.overrideWith(_Grades.new),
            authProvider.overrideWith(_Admin.new),
            gradeMasterlistDataProvider.overrideWith((ref, query) async {
              final teams = Uri.splitQueryString(query)['entity'] == 'teams';
              return {
                'rows': [
                  {
                    'id': 1,
                    'name': teams ? 'Team EcoSort' : 'Maria Santos',
                    'student_number': '2025-001',
                    'section': 'BSIT-3B',
                    'team_name': 'Team EcoSort',
                    'assessments': [
                      {
                        'grade_id': 69,
                        'final_grade': 90,
                        'panel_required': 1,
                        'panel_submitted': 1,
                        'status_label': 'Pending publication',
                        'outcome': 'Approved with Revisions',
                        'team': {
                          'name': 'Team EcoSort',
                          'project_title': _grade['project_title'],
                        },
                        'components': {
                          'panel': {
                            'score': 90,
                            'weight': 100,
                            'enabled': true,
                          },
                          'adviser': {'enabled': false},
                          'peer': {'enabled': false},
                        },
                        'dissemination': {
                          'label': 'Released',
                          'status': 'released',
                          'can_release': false,
                        },
                      },
                    ],
                  },
                ],
                'total': 1,
                'page': 1,
                'page_size': 25,
                'context': {
                  'semester_id': 7,
                  'assessment_id': 1,
                  'academic_period': '2nd Semester, A.Y. 2025–2026',
                },
                'options': {
                  'sections': ['BSIT-3B'],
                  'statuses': [],
                  'dissemination_statuses': [],
                  'sessions': [
                    {'value': 10, 'label': 'Morning session'},
                  ],
                },
                'dissemination': {'can_manage': true, 'ready': 0},
              };
            }),
          ],
        );
        final search = tester.getTopLeft(find.text('Search')).dy;
        expect(tester.getTopLeft(find.text('Session')).dy, closeTo(search, 1));
        expect(
          tester.getTopLeft(find.text('Dissemination').first).dy,
          closeTo(search, 1),
        );
        await capturePreview(
          tester,
          find.byType(GradeMasterlist),
          'visualizations/grade-students-hierarchy-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
        await tester.tap(find.text('Team Grades'));
        await tester.pumpAndSettle();
        expect(find.text('Team EcoSort'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byType(GradeMasterlist),
          'visualizations/grade-teams-hierarchy-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
      },
    );

    testWidgets(
      'evaluation hierarchy groups the recorded decision dark=$dark',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await loadPreviewFonts(force: true);
        await pumpDefensysWidget(
          tester,
          GradeCenterTeamDetailScreen(
            gradeId: 69,
            isLocked: false,
            returnToTeam: true,
            onBack: () {},
          ),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.lightTheme,
          overrides: [
            gradeCenterProvider.overrideWith(_Grades.new),
            authProvider.overrideWith(_Admin.new),
          ],
        );
        expect(find.text('Panel decision & requirements'), findsOneWidget);
        expect(find.text('Official Panel Decision & Directives'), findsNothing);
        expect(find.text('Minor revision'), findsOneWidget);
        expect(find.text('Major revision'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byType(GradeCenterTeamDetailScreen),
          'visualizations/grade-detail-hierarchy-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
      },
    );

    testWidgets(
      'long evaluation identity and decision fit 320 pixels dark=$dark',
      (tester) async {
        tester.view.physicalSize = const Size(320, 1500);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await loadPreviewFonts(force: true);
        await pumpDefensysWidget(
          tester,
          DefensysShadcnScope(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  gradeCenterHeroSummaryCard(grade: _grade),
                  const SizedBox(height: 16),
                  const DefenseDecisionSummary(decision: _decision),
                ],
              ),
            ),
          ),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.lightTheme,
        );
        expect(find.text('90.00'), findsOneWidget);
        expect(find.text('Major revision'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byType(DefenseDecisionSummary),
          'visualizations/grade-summary-hierarchy-320-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
      },
    );
  }
}
