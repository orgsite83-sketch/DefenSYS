import 'package:defensys/widgets/academic/section_name_field.dart';
import 'package:defensys/screens/web/faculty/pit_instructor/pit_instructor_dashboard_content.dart';
import 'package:defensys/screens/web/faculty/dashboard_widgets.dart';
import 'package:defensys/screens/web/shared/team_deliverables/components/deliverables_table.dart';
import 'package:defensys/screens/web/shared/team_deliverables/components/cohort_submissions_matrix.dart';
import 'package:defensys/screens/web/shared/team_deliverables/team_deliverables_screen.dart';
import 'package:defensys/services/adviser_grading_provider.dart';
import 'package:defensys/services/capstone_deliverables_provider.dart';
import 'package:defensys/services/defense/team_defense_provider.dart';
import 'package:defensys/services/weekly_progress_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:defensys/services/student_teams_provider.dart';
import 'package:defensys/services/academic/team_roster_service.dart';
import 'package:defensys/services/academic/team_formation_service.dart';
import 'package:defensys/screens/web/admin/student_teams/components/student_teams_bulk_import.dart';
import 'package:defensys/screens/web/admin/student_teams/dialogs/team_creation_dialog.dart';
import 'package:defensys/screens/web/faculty/team_roster_screen.dart';

import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

class _InstructorRoster extends Fake implements TeamRosterService {
  Map<String, dynamic>? requested;
  @override
  Future<Map<String, dynamic>> load(Map<String, dynamic> scope) async {
    requested = scope;
    return {'year_level': '1st Year', 'section': 'BSIT-1A'};
  }
}

class _InstructorFormation extends Fake implements TeamFormationService {
  @override
  Future<Map<String, dynamic>> rosterOptions(
    String level,
    String? event,
  ) async => {
    'students': [
      {'id': 15, 'name': 'Maria Cruz', 'section': 'BSIT-1A', 'eligible': true},
      {
        'id': 16,
        'name': 'Other section student',
        'section': 'BSIT-1B',
        'eligible': true,
      },
      {
        'id': 17,
        'name': 'Assigned student',
        'section': 'BSIT-1A',
        'eligible': false,
      },
    ],
  };
}

class _InstructorTeams extends StudentTeamsNotifier {
  @override
  StudentTeamsState build() => const StudentTeamsState(level: 'PIT');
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
  }) async {}
}

const _pitStage = {
  'stage_label': 'System Concept Pitching',
  'deliverables_configured': true,
  'required_complete': true,
  'endorsement_required': false,
  'stage_status_detail': 'scheduling_eligible',
  'endorsed': false,
  'required_total': 0,
  'required_uploaded': 0,
  'materials_readiness': {
    'status': 'pending',
    'required_total': 2,
    'submitted_total': 0,
  },
  'pre': [
    {
      'id': 'PAPER',
      'label': 'Concept Paper',
      'type': 'pre',
      'required': true,
      'requirement_timing': 'defense',
      'uploaded': false,
    },
    {
      'id': 'DECK',
      'label': 'Pitch Deck',
      'type': 'pre',
      'required': true,
      'requirement_timing': 'defense',
      'uploaded': false,
    },
  ],
  'post': <Map<String, dynamic>>[],
};

const _pitTeam = {
  'id': 7,
  'name': 'Team AlphaWave',
  'project_title': 'Library tracker',
  'year_level': '1st Year',
  'section': 'BSIT-1A',
  'members': [
    {'id': 1, 'name': 'Pat Rivera', 'role': 'leader'},
    {'id': 2, 'name': 'Nia Cruz', 'role': 'member'},
  ],
  'current_stage': 'System Concept Pitching',
  'stages': [_pitStage],
};

class _PitDeliverablesNotifier extends CapstoneDeliverablesNotifier {
  @override
  CapstoneDeliverablesState build() => const CapstoneDeliverablesState(
    scope: 'pit',
    selectedStage: 'System Concept Pitching',
    stageOptions: ['System Concept Pitching'],
    teams: [_pitTeam],
  );

  @override
  Future<void> fetchDeliverables({
    String? workspace,
    String? search,
    String? selectedStage,
    String? status,
    String? scope,
    String? yearLevel,
    String? section,
    String? successMessage,
  }) async {}
}

class _UnconfiguredPitDeliverablesNotifier extends _PitDeliverablesNotifier {
  @override
  CapstoneDeliverablesState build() => const CapstoneDeliverablesState(
    scope: 'pit',
    selectedStage: 'Prototype Showcase',
    stageOptions: ['Prototype Showcase'],
  );
}

class _PitGradesNotifier extends AdviserGradingNotifier {
  @override
  Future<void> fetchAll() async {}
}

class _PitWeeklyNotifier extends WeeklyProgressNotifier {
  @override
  Future<void> fetchReports() async {}
}

class _PitDefenseNotifier extends PitInstructorDefenseNotifier {
  @override
  TeamDefenseState build() {
    final date = DateTime.now();
    final scheduledDate =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return TeamDefenseState(
      schedules: [
        {
          'team_id': 7,
          'scope': 'pit',
          'status': 'scheduled',
          'scheduled_date': scheduledDate,
          'start_time': '09:30:00',
          'stage_label': 'System Concept Pitching',
          'room': 'Room 301',
          'materials_readiness': {'required_total': 2, 'submitted_total': 0},
        },
        {
          'team_id': 8,
          'scope': 'pit',
          'status': 'scheduled',
          'scheduled_date': scheduledDate,
          'room': 'Room 302',
        },
      ],
    );
  }

  @override
  Future<void> fetch({String? workspace}) async {}
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  testWidgets(
    'instructor adds and imports directly from Team options within the assigned section',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await loadPreviewFonts();
      final roster = _InstructorRoster();
      await pumpDefensysWidget(
        tester,
        const TeamDeliverablesScreen(
          initialScope: 'pit',
          isPitInstructor: true,
          pitYearLevel: '1st Year',
          pitSection: 'BSIT-1A',
        ),
        overrides: [
          capstoneDeliverablesProvider.overrideWith(
            _PitDeliverablesNotifier.new,
          ),
          adviserGradingProvider.overrideWith(_PitGradesNotifier.new),
          weeklyProgressProvider.overrideWith(_PitWeeklyNotifier.new),
          pitInstructorDefenseProvider.overrideWith(_PitDefenseNotifier.new),
          studentTeamsProvider.overrideWith(_InstructorTeams.new),
          teamRosterServiceProvider.overrideWithValue(roster),
          teamFormationServiceProvider.overrideWithValue(
            _InstructorFormation(),
          ),
        ],
      );
      expect(find.text('Team roster'), findsNothing);
      await tester.tap(find.text('Team options'));
      await tester.pumpAndSettle();
      expect(find.text('Assign instructors'), findsNothing);
      expect(find.text('Class list & randomize'), findsOneWidget);
      expect(find.text('Prepare event'), findsNothing);
      expect(find.text('Refresh'), findsNothing);
      expect(find.text('Refresh sections'), findsNothing);
      await capturePreview(
        tester,
        find.byType(TeamDeliverablesScreen),
        'pit-instructor-team-options',
        viewport: true,
      );
      await tester.tap(find.text('Add team'));
      await tester.pumpAndSettle();
      expect(roster.requested, {
        'workspace': 'instructor',
        'year_level': '1st Year',
        'section': 'BSIT-1A',
      });
      final form = tester.widget<TeamCreationDialog>(
        find.byType(TeamCreationDialog),
      );
      expect(form.data.students.map((student) => student['id']), [15]);
      expect(form.data.section, 'BSIT-1A');
      expect(form.data.yearLevel, '1st Year');
      expect(form.data.pitEvents, isEmpty);
      expect(
        tester.widget<SectionNameField>(find.byType(SectionNameField)).fixed,
        isTrue,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Team options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import teams'));
      await tester.pumpAndSettle();
      final importer = tester.widget<StudentTeamsBulkImportView>(
        find.byType(StudentTeamsBulkImportView),
      );
      expect(importer.isPitInstructor, isTrue);
      expect(importer.section, 'BSIT-1A');
      expect(find.byType(TeamRosterScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final instructor in [true, false]) {
    testWidgets(
      'PIT configuration warning belongs to management (instructor: $instructor)',
      (tester) async {
        tester.view.physicalSize = const Size(1500, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await pumpDefensysWidget(
          tester,
          TeamDeliverablesScreen(
            initialScope: 'pit',
            isPitInstructor: instructor,
          ),
          overrides: [
            capstoneDeliverablesProvider.overrideWith(
              _UnconfiguredPitDeliverablesNotifier.new,
            ),
            adviserGradingProvider.overrideWith(_PitGradesNotifier.new),
            weeklyProgressProvider.overrideWith(_PitWeeklyNotifier.new),
            pitInstructorDefenseProvider.overrideWith(_PitDefenseNotifier.new),
          ],
        );
        expect(
          find.text(
            'No deliverables configured for Prototype Showcase. Add them in PIT Events Setup.',
          ),
          instructor ? findsNothing : findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'instructor dashboard uses adviser layout for assigned PIT teams',
    (tester) async {
      tester.view.physicalSize = const Size(1500, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      int? openedTeam;
      int? openedGradeTeam;

      await pumpDefensysWidget(
        tester,
        SingleChildScrollView(
          child: PitInstructorDashboardContent(
            data: const {
              'active_semester': '1st Semester, A.Y. 2026-2027',
              'pit_teams': [
                {
                  'id': 7,
                  'name': 'Team AlphaWave',
                  'projectTitle': 'Library tracker',
                  'yearLevel': '1st Year',
                  'section': 'BSIT-1A',
                  'semester': '1st Semester',
                  'schoolYear': '2026-2027',
                },
                {
                  'id': 8,
                  'name': 'Other section',
                  'yearLevel': '1st Year',
                  'section': 'BSIT-1B',
                },
              ],
            },
            facultyName: 'Eduardo Padilla',
            yearLevel: '1st Year',
            section: 'BSIT-1A',
            onOpenDeliverables: (id) => openedTeam = id,
            onOpenGrading: (id) => openedGradeTeam = id,
          ),
        ),
        overrides: [
          capstoneDeliverablesProvider.overrideWith(
            _PitDeliverablesNotifier.new,
          ),
          pitInstructorDefenseProvider.overrideWith(_PitDefenseNotifier.new),
        ],
      );

      expect(find.text('My actions'), findsOneWidget);
      expect(find.text('Quick Actions'), findsNothing);
      expect(find.text('Defense Schedule'), findsOneWidget);
      expect(find.text('My teams'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('My teams')).dx,
        lessThan(tester.getTopLeft(find.text('Defense Schedule')).dx),
      );
      expect(
        tester.getTopLeft(find.text('My actions')).dy,
        greaterThan(tester.getTopLeft(find.text('Defense Schedule')).dy),
      );
      expect(
        tester.getTopLeft(find.text('My actions')).dx,
        greaterThan(tester.getTopLeft(find.text('My teams')).dx),
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('team-requirement-badge')),
          matching: find.text('Ready to schedule'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Room 301'), findsOneWidget);
      expect(find.textContaining('Room 302'), findsNothing);
      expect(find.text('Ready to schedule'), findsNWidgets(2));
      expect(
        find.text('No submissions need review right now.'),
        findsOneWidget,
      );
      expect(find.text('Other section'), findsNothing);
      await tester.tap(find.text('Month'));
      await tester.pump();
      expect(find.text('Week'), findsOneWidget);
      await tester.tap(find.text('Team AlphaWave').first);
      expect(openedTeam, 7);
      await tester.tap(find.byTooltip('Actions for Team AlphaWave'));
      await tester.pumpAndSettle();
      final menu = tester.widget<PopupMenuButton<int>>(
        find.ancestor(
          of: find.byTooltip('Actions for Team AlphaWave'),
          matching: find.byType(PopupMenuButton<int>),
        ),
      );
      expect(menu.color, Colors.white);
      expect(menu.shape, isA<RoundedRectangleBorder>());
      await tester.tap(find.text('View grades'));
      expect(openedGradeTeam, 7);
    },
  );

  testWidgets('instructor can page through PIT teams and open the full list', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    int? openedTeam = -1;

    await pumpDefensysWidget(
      tester,
      SingleChildScrollView(
        child: PitInstructorDashboardContent(
          data: {
            'pit_teams': List.generate(
              6,
              (index) => {
                'id': index + 1,
                'name': 'Paging Team ${index + 1}',
                'projectTitle': 'Project ${index + 1}',
              },
            ),
          },
          facultyName: 'Eduardo Padilla',
          onOpenDeliverables: (id) => openedTeam = id,
          onOpenGrading: (_) {},
        ),
      ),
      overrides: [
        capstoneDeliverablesProvider.overrideWith(_PitDeliverablesNotifier.new),
        pitInstructorDefenseProvider.overrideWith(_PitDefenseNotifier.new),
      ],
    );

    final previous = find.byKey(const Key('team-page-previous'));
    final next = find.byKey(const Key('team-page-next'));
    expect(find.text('Paging Team 1'), findsOneWidget);
    expect(find.text('Paging Team 5'), findsNothing);
    expect(tester.widget<OutlinedButton>(previous).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(next).onPressed, isNotNull);
    expect(find.text('1–4 of 6'), findsOneWidget);

    await tester.tap(next);
    await tester.pump();
    expect(find.text('Paging Team 1'), findsNothing);
    expect(find.text('Paging Team 5'), findsOneWidget);
    expect(find.text('Paging Team 6'), findsOneWidget);
    expect(find.text('5–6 of 6'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(next).onPressed, isNull);

    await tester.tap(previous);
    await tester.pump();
    expect(find.text('Paging Team 1'), findsOneWidget);

    final viewAll = find.widgetWithText(OutlinedButton, 'View all 6 PIT teams');
    expect(viewAll, findsOneWidget);
    await tester.tap(viewAll);
    expect(openedTeam, isNull);
  });

  test('badge counts each missing material once and keeps review separate', () {
    final team = <String, dynamic>{
      'current_stage': 'Proposal',
      'stages': [
        {
          'stage_label': 'Proposal',
          'deliverables_configured': true,
          'pre': [
            {
              'id': 'DECK',
              'required': true,
              'type': 'pre',
              'requirement_timing': 'defense',
              'materials_submitted': false,
              'materials_status': 'overdue',
              'uploaded': false,
            },
            {
              'id': 'PAPER',
              'required': true,
              'type': 'pre',
              'uploaded': true,
              'submission': {'status': 'pending_review'},
            },
          ],
          'materials_readiness': {
            'status': 'overdue',
            'missing': [
              {'id': 'DECK', 'materials_status': 'overdue'},
            ],
          },
        },
      ],
    };
    final summary = TeamRequirementSummary.fromTeam(team);
    expect(summary.missing, 1);
    expect(summary.awaitingReview, 1);
    expect(summary.label, '1 needs review');
  });

  test('team badge counts every missing required pre-defense file', () {
    Map<String, dynamic> team({required bool paperUploaded}) => {
      'current_stage': 'Proposal',
      'stages': [
        {
          'stage_label': 'Proposal',
          'deliverables_configured': true,
          'required_complete': false,
          'pre': [
            {
              'id': 'PAPER',
              'type': 'pre',
              'required': true,
              'uploaded': paperUploaded,
              'requirement_timing': 'scheduling',
              if (paperUploaded) 'submission': {'status': 'accepted'},
            },
            {
              'id': 'DECK',
              'type': 'pre',
              'required': true,
              'uploaded': false,
              'requirement_timing': 'defense',
              'materials_status': 'awaiting_schedule',
            },
          ],
          'materials_readiness': {
            'status': 'awaiting_schedule',
            'missing': [
              {'id': 'DECK', 'materials_status': 'awaiting_schedule'},
            ],
          },
        },
      ],
    };

    final blocked = TeamRequirementSummary.fromTeam(team(paperUploaded: false));
    expect(blocked.missingForEndorsement, 2);
    expect(blocked.label, 'Awaiting files');

    final ready = TeamRequirementSummary.fromTeam(team(paperUploaded: true));
    expect(ready.missingForEndorsement, 1);
    expect(ready.label, 'Awaiting files');
  });

  testWidgets('team badge preserves completion workflow and guidance', (
    tester,
  ) async {
    await pumpDefensysWidget(
      tester,
      TeamRequirementBadge(
        team: {
          'selected_stage': {
            'deliverables_configured': true,
            'required_complete': true,
            'has_done_schedule': true,
            'assessment_progress': {'display_status': 'awaiting_completion'},
          },
        },
      ),
    );

    expect(find.text('Awaiting completion'), findsOneWidget);
    expect(find.text('Ready'), findsNothing);
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, contains('Waiting for authorized finalization'));
  });

  test('team badge follows workflow after file requirements are satisfied', () {
    for (final entry in {
      'awaiting_completion': 'Awaiting completion',
      'completed': 'Completed',
      'grading_incomplete': 'Grading incomplete',
      'defense_scheduled': 'Scheduled',
      'failed': 'Failed',
      'endorsed': 'Ready to schedule',
    }.entries) {
      final summary = TeamRequirementSummary.fromTeam({
        'selected_stage': {
          'deliverables_configured': true,
          'required_complete': true,
          'stage_status_detail': entry.key,
        },
      });
      expect(summary.label, entry.value, reason: entry.key);
    }
    final awaitingEndorsement = TeamRequirementSummary.fromTeam({
      'selected_stage': {
        'deliverables_configured': true,
        'required_complete': true,
      },
    });
    expect(awaitingEndorsement.label, 'Awaiting endorsement');
  });

  testWidgets('defense calendar fits a narrow dashboard card', (tester) async {
    tester.view.physicalSize = const Size(350, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    final date = DateTime.now();
    await pumpDefensysWidget(
      tester,
      SingleChildScrollView(
        child: DefenseScheduleCalendar(
          title: 'Defense schedule & materials',
          subtitle: 'Select a date to see team defenses and file progress.',
          programScope: 'pit',
          schedules: [
            {
              'team_id': 7,
              'scheduled_date':
                  '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
              'start_time': '09:30:00',
              'stage_label': 'System Concept Pitching',
              'room': 'Room 301',
              'materials_readiness': {
                'required_total': 2,
                'submitted_total': 0,
              },
            },
          ],
          teamNames: const {7: 'Team AlphaWave'},
          loading: false,
          hasError: false,
          onOpenDefense: (_, _) {},
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Today'), findsOneWidget);
    expect(
      find.textContaining('1 defense is scheduled for 1 team'),
      findsOneWidget,
    );
    await tester.tap(find.text('Month'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('instructor team has read only Schedule tab and scoped exports', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1500, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);

    await pumpDefensysWidget(
      tester,
      const SingleChildScrollView(
        child: DeliverablesTablePane(
          state: CapstoneDeliverablesState(
            scope: 'pit',
            selectedStage: 'System Concept Pitching',
            stageOptions: ['System Concept Pitching'],
            teams: [_pitTeam],
          ),
          isAdviser: false,
          isPitInstructor: true,
          initialTeamId: 7,
        ),
      ),
      overrides: [
        adviserGradingProvider.overrideWith(_PitGradesNotifier.new),
        pitInstructorDefenseProvider.overrideWith(_PitDefenseNotifier.new),
      ],
    );

    expect(find.text('Export teams'), findsOneWidget);
    expect(find.text('Export team summary'), findsOneWidget);
    final summary = find.byKey(const Key('instructor-team-summary'));
    expect(summary, findsOneWidget);
    expect(
      find.descendant(of: summary, matching: find.text('Project title')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: summary, matching: find.text('Library tracker')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: summary, matching: find.text('Year level: 1st Year')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: summary, matching: find.text('Section: BSIT-1A')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: summary, matching: find.text('Team roster (2)')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: summary, matching: find.text('Next step')),
      findsOneWidget,
    );
    expect(find.text('Stage status'), findsNothing);
    expect(find.text('PIT: System Concept Pitching'), findsNothing);
    expect(
      tester
          .getTopLeft(
            find.descendant(
              of: summary,
              matching: find.text('Export team summary'),
            ),
          )
          .dy,
      closeTo(
        tester
            .getTopLeft(
              find.descendant(
                of: summary,
                matching: find.text('Ready to schedule'),
              ),
            )
            .dy,
        16,
      ),
    );
    expect(find.textContaining('Review first'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Export teams')).dx,
      greaterThan(tester.getTopLeft(find.text('Teams (1)')).dx),
    );
    await tester.tap(find.text('Export teams'));
    await tester.pumpAndSettle();
    expect(find.text('Download PDF'), findsOneWidget);
    expect(find.text('Download Excel'), findsOneWidget);
    await tester.tap(find.text('Teams (1)'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Schedule'));
    await tester.tap(find.text('Schedule'));
    await tester.pumpAndSettle();
    expect(find.text('Event schedule'), findsOneWidget);
    expect(find.text('Room: Room 301'), findsOneWidget);
    expect(find.text('Room: Room 302'), findsNothing);
    expect(find.textContaining('minutes', findRichText: true), findsNothing);
  });

  testWidgets(
    'instructor keeps By team and exports when opening an old matrix link',
    (tester) async {
      tester.view.physicalSize = const Size(1500, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);

      await pumpDefensysWidget(
        tester,
        const TeamDeliverablesScreen(
          initialScope: 'pit',
          isPitInstructor: true,
        ),
        overrides: [
          capstoneDeliverablesProvider.overrideWith(
            _PitDeliverablesNotifier.new,
          ),
          adviserGradingProvider.overrideWith(_PitGradesNotifier.new),
          weeklyProgressProvider.overrideWith(_PitWeeklyNotifier.new),
          pitInstructorDefenseProvider.overrideWith(_PitDefenseNotifier.new),
        ],
      );
      await tester.pump();
      expect(find.byType(DeliverablesTablePane), findsOneWidget);

      // Existing links to the removed faculty matrix resolve to By team.
      await pumpDefensysWidget(
        tester,
        const TeamDeliverablesScreen(
          initialScope: 'pit',
          isPitInstructor: true,
          initialViewMode: DeliverablesViewMode.matrix,
        ),
        overrides: [
          capstoneDeliverablesProvider.overrideWith(
            _PitDeliverablesNotifier.new,
          ),
          adviserGradingProvider.overrideWith(_PitGradesNotifier.new),
          weeklyProgressProvider.overrideWith(_PitWeeklyNotifier.new),
          pitInstructorDefenseProvider.overrideWith(_PitDefenseNotifier.new),
        ],
      );
      await tester.pump();
      expect(find.byType(CohortSubmissionsMatrix), findsNothing);
      expect(find.byType(DeliverablesTablePane), findsOneWidget);
      expect(find.text('Cohort Matrix'), findsNothing);
      expect(find.text('Export teams'), findsOneWidget);
    },
  );

  testWidgets('instructor dossier follows the PIT event selected above', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    final team = <String, dynamic>{
      ..._pitTeam,
      'stages': [
        _pitStage,
        {
          ..._pitStage,
          'stage_label': 'Prototype Demo',
          'stage_status_detail': 'awaiting_endorsement',
          'endorsement_required': true,
          'required_complete': false,
          'required_total': 1,
          'required_uploaded': 0,
        },
      ],
    };
    await pumpDefensysWidget(
      tester,
      SingleChildScrollView(
        child: DeliverablesTablePane(
          state: CapstoneDeliverablesState(
            scope: 'pit',
            selectedStage: 'Prototype Demo',
            stageOptions: const ['System Concept Pitching', 'Prototype Demo'],
            teams: [team],
          ),
          isAdviser: false,
          isPitInstructor: true,
          initialTeamId: 7,
        ),
      ),
      overrides: [adviserGradingProvider.overrideWith(_PitGradesNotifier.new)],
    );
    final summary = find.byKey(const Key('instructor-team-summary'));
    expect(
      find.descendant(of: summary, matching: find.text('Awaiting files')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: summary, matching: find.text('Ready to schedule')),
      findsNothing,
    );
    expect(find.text('0/1'), findsWidgets);
  });

  testWidgets('instructor export and team actions fit a narrow phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);

    await pumpDefensysWidget(
      tester,
      const SingleChildScrollView(
        child: DeliverablesTablePane(
          state: CapstoneDeliverablesState(
            scope: 'pit',
            selectedStage: 'System Concept Pitching',
            stageOptions: ['System Concept Pitching'],
            teams: [_pitTeam],
          ),
          isAdviser: false,
          isPitInstructor: true,
        ),
      ),
      overrides: [
        adviserGradingProvider.overrideWith(_PitGradesNotifier.new),
        pitInstructorDefenseProvider.overrideWith(_PitDefenseNotifier.new),
      ],
    );

    expect(find.text('Teams (1)'), findsOneWidget);
    expect(find.text('Export'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();
    expect(find.text('Download PDF'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Teams (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Team AlphaWave'));
    await tester.pumpAndSettle();
    expect(find.text('Export summary'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('required PIT scheduling files still allow manual endorsement', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1500, 1050);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);

    final stage = <String, dynamic>{
      ..._pitStage,
      'endorsement_required': true,
      'stage_status_detail': 'awaiting_endorsement',
      'required_total': 1,
      'required_uploaded': 1,
      'endorsement_review': {
        'can_review_and_endorse': true,
        'review_token': 'pit-reviewed-files',
        'files': [],
      },
      'materials_readiness': {'required_total': 0, 'submitted_total': 0},
      'pre': [
        {
          'id': 'PAPER',
          'label': 'Concept Paper',
          'type': 'pre',
          'required': true,
          'uploaded': true,
          'submission': {'status': 'accepted'},
        },
      ],
    };
    final team = <String, dynamic>{
      ..._pitTeam,
      'stages': [stage],
    };
    await pumpDefensysWidget(
      tester,
      SingleChildScrollView(
        child: DeliverablesTablePane(
          state: CapstoneDeliverablesState(
            scope: 'pit',
            selectedStage: 'System Concept Pitching',
            stageOptions: const ['System Concept Pitching'],
            teams: [team],
          ),
          isAdviser: false,
          initialTeamId: 7,
        ),
      ),
      overrides: [adviserGradingProvider.overrideWith(_PitGradesNotifier.new)],
    );

    expect(find.text('Awaiting endorsement'), findsWidgets);
    final endorseButton = find.ancestor(
      of: find.text('Endorse team'),
      matching: find.byWidgetPredicate((widget) => widget is ElevatedButton),
    );
    expect(tester.widget<ElevatedButton>(endorseButton).onPressed, isNotNull);
  });

  testWidgets('compact team card shows the name with a small status below', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1500, 1050);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);

    final stageWithReview = <String, dynamic>{
      ..._pitStage,
      'endorsement_required': true,
      'required_complete': false,
      'stage_status_detail': 'awaiting_endorsement',
      'pre': [
        {
          'id': 'PAPER',
          'label': 'Concept Paper',
          'type': 'pre',
          'required': true,
          'uploaded': true,
          'submission': {'status': 'pending'},
        },
      ],
    };
    final teamWithReview = <String, dynamic>{
      ..._pitTeam,
      'adviser_name': 'Eduardo Padilla',
      'stages': [stageWithReview],
    };

    await pumpDefensysWidget(
      tester,
      SingleChildScrollView(
        child: DeliverablesTablePane(
          state: CapstoneDeliverablesState(
            scope: 'pit',
            selectedStage: 'System Concept Pitching',
            stageOptions: const ['System Concept Pitching'],
            teams: [teamWithReview],
          ),
          isAdviser: false,
          isPitInstructor: true,
          initialTeamId: 7,
        ),
      ),
      overrides: [adviserGradingProvider.overrideWith(_PitGradesNotifier.new)],
    );

    // Keep review status visible without repeating the project title in the list.
    expect(find.text('1 needs review'), findsNWidgets(2));

    // No competing separate banners or bottom tags on the compact card list:
    expect(find.text('1 awaiting review'), findsNothing);
    expect(find.text('Library tracker'), findsOneWidget);
  });
}
