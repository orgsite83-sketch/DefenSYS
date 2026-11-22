import 'package:defensys/screens/web/faculty/pit_lead/pit_lead_dashboard_content.dart';
import 'package:defensys/services/network/authenticated_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../helpers/fake_planner_client.dart';
import '../helpers/pump_app.dart';

void main() {
  testWidgets(
    'Lead reuses admin overview and routes actions within its year workspace',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final opened = <String>[];
      await pumpDefensysWidget(
        tester,
        PitLeadDashboardContent(
          facultyName: 'Ricardo Fontanilla',
          data: {
            'pit_lead_year': '1st Year',
            'active_semester': '1st Semester, A.Y. 2026-2027',
            'pit_lead_overview': {
              'workflow': [
                {
                  'title': 'Users',
                  'section': 'userManagement',
                  'value': 64,
                  'label': 'Enrolled students',
                },
                {
                  'title': 'Event setup',
                  'section': 'defenseStages',
                  'value': 2,
                  'label': 'Configured PIT events',
                },
                {
                  'title': 'Teams',
                  'section': 'studentTeams',
                  'value': 12,
                  'label': 'Active PIT teams',
                },
                {
                  'title': 'Scheduling',
                  'section': 'defenseBoardSchedules',
                  'value': 3,
                  'label': 'Teams scheduled',
                },
                {
                  'title': 'Results',
                  'section': 'gradeCenter',
                  'value': 4,
                  'label': 'Grades to review',
                },
              ],
              'totals': {
                'pit': {'teams': 12, 'ready': 2, 'scheduled_teams': 3},
              },
              'missing_instructors': 1,
              'action_items': [
                {
                  'id': 'missing_pit_events',
                  'title': 'Configure a PIT event',
                  'target_section': 'pit_events',
                  'button_label': 'Configure event',
                },
                {
                  'id': 'unassigned_instructors',
                  'title': 'Assign section instructor',
                  'target_section': 'pit_instructors',
                  'button_label': 'Assign',
                },
                {
                  'id': 'unassigned_students',
                  'title': '64 students without teams',
                  'target_section': 'cohort',
                  'target_route': '/admin/student-teams',
                  'button_label': 'Form teams',
                },
              ],
              'recent_activity': [],
            },
          },
          onOpenCohort: () => opened.add('cohort'),
          onOpenPitEvents: () => opened.add('events'),
          onOpenStudentTeams: () => opened.add('teams'),
          onFormTeams: () => opened.add('formation'),
          onAssignInstructors: () => opened.add('instructors'),
          onCreatePitEvent: () => opened.add('event-editor'),
          onOpenDefenseBoard: () => opened.add('schedule'),
          onOpenScheduler: () => opened.add('readiness'),
          onOpenGradeCenter: () => opened.add('grades'),
          onOpenRubrics: () => opened.add('rubrics'),
          onOpenAuditCompliance: () => opened.add('audit'),
        ),
        overrides: [
          authenticatedHttpClientProvider.overrideWithValue(
            FakePlannerClient(),
          ),
        ],
      );
      expect(find.text('Overview'), findsOneWidget);
      expect(find.text('PIT Lead workspace · 1st Year'), findsOneWidget);
      expect(find.text('Semester workflow'), findsOneWidget);
      expect(find.text('1st Year PIT teams'), findsOneWidget);
      expect(find.text('Need instructor'), findsOneWidget);
      expect(find.text('Need adviser'), findsNothing);
      expect(find.widgetWithText(ShadButton, 'Capstone'), findsNothing);
      expect(find.text('PIT Event Checklist'), findsNothing);
      for (final section in [
        'userManagement',
        'defenseStages',
        'studentTeams',
        'defenseBoardSchedules',
        'gradeCenter',
      ]) {
        await tester.tap(find.byKey(ValueKey('overview-workflow-$section')));
      }
      await tester.tap(find.text('View readiness'));
      await tester.tap(find.text('Assign section instructor'));
      await tester.ensureVisible(find.text('Form teams'));
      await tester.tap(find.text('Form teams'));
      await tester.ensureVisible(find.text('Configure event'));
      await tester.tap(find.text('Configure event'));
      expect(opened, [
        'cohort',
        'events',
        'teams',
        'schedule',
        'grades',
        'readiness',
        'instructors',
        'formation',
        'event-editor',
      ]);
      await tester.ensureVisible(find.text('Recent activity'));
      await tester.tap(find.text('Recent activity'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('View audit trail'));
      await tester.tap(find.text('View audit trail'));
      expect(opened.last, 'audit');
      expect(tester.takeException(), isNull);
    },
  );
}
