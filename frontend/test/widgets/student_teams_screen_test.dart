import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:defensys/screens/web/admin/student_teams_screen.dart';
import 'package:defensys/services/dashboard_provider.dart';
import 'package:defensys/services/student_teams_provider.dart';
import 'package:defensys/screens/web/admin/student_teams/components/student_teams_bulk_import.dart';

import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

class _FakeStudentTeamsNotifier extends StudentTeamsNotifier {
  _FakeStudentTeamsNotifier(this.initial);

  final StudentTeamsState initial;

  @override
  StudentTeamsState build() => initial;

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

  @override
  Future<List<Map<String, dynamic>>> fetchSectionTeams({
    required String level,
    String scope = 'active',
    String? yearLevel,
    String? section,
  }) async => initial.teams;

  @override
  Future<Map<String, dynamic>> fetchSectionDetails(int teamId) async => {
    'section': initial.teams.firstWhere(
      (team) => team['id'] == teamId,
    )['section'],
    'year_level': '4th Year',
    'semester_label': '1st Semester 2026-2027',
    'system_name': '',
    'team_count': 1,
    'students': [],
  };
}

class _FakeAdminDashboardNotifier extends DashboardNotifier {
  _FakeAdminDashboardNotifier() : super('admin');

  @override
  DashboardState build() {
    return DashboardState(data: {'active_semester': '2026-2027'});
  }

  @override
  Future<void> fetchDashboardData({bool silent = false}) async {}
}

class _FakeFacultyPitLeadDashboardNotifier extends DashboardNotifier {
  _FakeFacultyPitLeadDashboardNotifier() : super('faculty');

  @override
  DashboardState build() {
    return DashboardState(
      data: {
        'pit_lead_year': '3rd Year',
        'roles': {'pit_lead': true, 'pit_lead_year': '3rd Year'},
      },
    );
  }

  @override
  Future<void> fetchDashboardData({bool silent = false}) async {}
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  Future<void> pumpTeamsScreen(
    WidgetTester tester, {
    required TeamListMode mode,
    required List<Override> overrides,
  }) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await loadPreviewFonts();

    await pumpDefensysWidget(
      tester,
      StudentTeamsScreen(mode: mode),
      overrides: overrides,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('capstone admin mode aligns a View action with each team row', (
    tester,
  ) async {
    await pumpTeamsScreen(
      tester,
      mode: TeamListMode.capstoneAdmin,
      overrides: [
        studentTeamsProvider.overrideWith(
          () => _FakeStudentTeamsNotifier(
            const StudentTeamsState(
              teams: [
                {
                  'id': 1,
                  'name': 'Team CodeLearners',
                  'project_title': 'Smart Campus Navigator',
                  'year_level': '3rd Year',
                  'status': 'Pending',
                  'leader_name': 'Carlos Reyes',
                  'adviser_name': 'Ricardo Fontanilla',
                  'member_count': 4,
                },
              ],
              level: 'Capstone',
            ),
          ),
        ),
        dashboardProvider(
          'admin',
        ).overrideWith(_FakeAdminDashboardNotifier.new),
        dashboardProvider(
          'faculty',
        ).overrideWith(_FakeFacultyPitLeadDashboardNotifier.new),
      ],
    );

    expect(find.text('Student Teams'), findsOneWidget);
    expect(
      find.text(
        'Manage capstone project teams, assign advisers, and review defense context.',
      ),
      findsOneWidget,
    );
    expect(find.text('Capstone Teams'), findsOneWidget);
    await tester.tap(find.text('Unassigned Section'));
    await tester.pumpAndSettle();
    expect(find.text('DETAILS'), findsWidgets);
    expect(find.text('View'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);
    expect(find.byIcon(Icons.delete_rounded), findsNothing);
  });

  testWidgets('team toolbar opens centralized section editing', (tester) async {
    await pumpTeamsScreen(
      tester,
      mode: TeamListMode.capstoneAdmin,
      overrides: [
        studentTeamsProvider.overrideWith(
          () => _FakeStudentTeamsNotifier(
            const StudentTeamsState(
              level: 'Capstone',
              teams: [
                {
                  'id': 1,
                  'section': 'BSIT-4A',
                  'level': 'Capstone',
                  'is_editable': true,
                },
              ],
            ),
          ),
        ),
        dashboardProvider(
          'admin',
        ).overrideWith(_FakeAdminDashboardNotifier.new),
        dashboardProvider(
          'faculty',
        ).overrideWith(_FakeFacultyPitLeadDashboardNotifier.new),
      ],
    );
    expect(find.text('Edit section'), findsNothing);
    await tester.tap(find.byKey(const Key('manage-sections')));
    await tester.pumpAndSettle();
    expect(find.byType(ShadDialog), findsOneWidget);
    expect(find.byKey(const Key('section-picker')), findsOneWidget);
    expect(find.byKey(const Key('edit-section-name')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final audit in [false, true]) {
    testWidgets(
      'section management is disabled ${audit ? 'in PIT audit mode' : 'during save'}',
      (tester) async {
        await pumpTeamsScreen(
          tester,
          mode: TeamListMode.pitLead,
          overrides: [
            studentTeamsProvider.overrideWith(
              () => _FakeStudentTeamsNotifier(
                StudentTeamsState(
                  level: 'PIT',
                  isSaving: !audit,
                  operatingMode: audit ? 'audit' : 'active',
                ),
              ),
            ),
            dashboardProvider(
              'faculty',
            ).overrideWith(_FakeFacultyPitLeadDashboardNotifier.new),
            dashboardProvider(
              'admin',
            ).overrideWith(_FakeAdminDashboardNotifier.new),
          ],
        );
        expect(
          tester
              .widget<ShadButton>(find.byKey(const Key('manage-sections')))
              .enabled,
          isFalse,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('current stage progress takes precedence over team result', (
    tester,
  ) async {
    await pumpTeamsScreen(
      tester,
      mode: TeamListMode.capstoneAdmin,
      overrides: [
        studentTeamsProvider.overrideWith(
          () => _FakeStudentTeamsNotifier(
            const StudentTeamsState(
              level: 'Capstone',
              teams: [
                {
                  'id': 1,
                  'name': 'Team One',
                  'section': 'BSIT-4A',
                  'status': 'Approved',
                  'adviser_name': 'Adviser One',
                  'defense_context': {
                    'current_stage': 'Project Proposal',
                    'stage_status': 'ready',
                  },
                },
                {
                  'id': 2,
                  'name': 'Team Two',
                  'section': 'BSIT-4A',
                  'status': 'Delayed/Extended',
                  'adviser_name': 'Adviser One',
                  'defense_context': {
                    'current_stage': 'Concept Proposal',
                    'stage_status': 'passed',
                  },
                },
                {
                  'id': 3,
                  'name': 'Team Three',
                  'section': 'BSIT-4A',
                  'adviser_name': 'Adviser Two',
                  'defense_context': {
                    'current_stage': 'Project Proposal',
                    'stage_status': 'scheduled',
                  },
                },
                {
                  'id': 4,
                  'name': 'Team Four',
                  'section': 'BSIT-4A',
                  'defense_context': {'current_stage': 'Project Proposal'},
                },
              ],
            ),
          ),
        ),
        dashboardProvider(
          'admin',
        ).overrideWith(_FakeAdminDashboardNotifier.new),
      ],
    );

    for (final (id, label, count) in [
      ('teams', 'Teams', '4'),
      ('needs-adviser', 'Needs adviser', '1'),
      ('ready', 'Ready to schedule', '1'),
      ('scheduled', 'Scheduled', '1'),
    ]) {
      final card = find.byKey(Key('student-teams-summary-$id'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.text(label)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text(count)),
        findsOneWidget,
      );
    }
    expect(
      find.text('1 team has no current-stage update yet.'),
      findsOneWidget,
    );
    expect(find.text('Pending result'), findsNothing);
    await tester.tap(find.text('BSIT-4A'));
    await tester.pumpAndSettle();
    expect(find.text('STAGE & DELIVERABLES'), findsOneWidget);
    expect(find.text('Ready to schedule'), findsNWidgets(2));
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('View'), findsNWidgets(4));
  });

  testWidgets('capstone admin shows closed dialog when window is closed', (
    tester,
  ) async {
    await pumpTeamsScreen(
      tester,
      mode: TeamListMode.capstoneAdmin,
      overrides: [
        studentTeamsProvider.overrideWith(
          () => _FakeStudentTeamsNotifier(
            const StudentTeamsState(
              level: 'Capstone',
              canCreateCapstoneTeams: false,
              capstoneModeMessage:
                  'Capstone team creation is not open for this term.',
            ),
          ),
        ),
        dashboardProvider(
          'admin',
        ).overrideWith(_FakeAdminDashboardNotifier.new),
      ],
    );

    await tester.tap(find.text('Team options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add team'));
    await tester.pumpAndSettle();

    expect(find.text('Capstone team creation closed'), findsOneWidget);
  });

  testWidgets('Capstone 2 manual capability opens the single add form', (
    tester,
  ) async {
    await pumpTeamsScreen(
      tester,
      mode: TeamListMode.capstoneAdmin,
      overrides: [
        studentTeamsProvider.overrideWith(
          () => _FakeStudentTeamsNotifier(
            const StudentTeamsState(
              level: 'Capstone',
              capstoneMode: 'capstone_2_continue',
              canCreateCapstoneTeams: false,
              canAddCapstone2Team: true,
              activeSemester: {
                'label': '1st Semester',
                'school_year': '2026–2027',
              },
            ),
          ),
        ),
        dashboardProvider(
          'admin',
        ).overrideWith(_FakeAdminDashboardNotifier.new),
      ],
    );
    await tester.tap(find.text('Team options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add team'));
    await tester.pumpAndSettle();
    expect(find.text('Add Capstone 2 team'), findsOneWidget);
    expect(find.text('Capstone team creation closed'), findsNothing);
  });

  testWidgets('PIT lead mode uses PIT copy and hides capstone filter', (
    tester,
  ) async {
    await pumpTeamsScreen(
      tester,
      mode: TeamListMode.pitLead,
      overrides: [
        studentTeamsProvider.overrideWith(
          () => _FakeStudentTeamsNotifier(
            const StudentTeamsState(
              teams: [
                {
                  'id': 2,
                  'name': 'Team CodeLearners',
                  'project_title': 'Smart Campus Navigator',
                  'year_level': '3rd Year',
                  'level': '3rd Year PIT',
                  'status': 'Pending',
                  'leader_name': 'Carlos Reyes',
                  'member_count': 4,
                },
              ],
            ),
          ),
        ),
        dashboardProvider(
          'faculty',
        ).overrideWith(_FakeFacultyPitLeadDashboardNotifier.new),
        dashboardProvider(
          'admin',
        ).overrideWith(_FakeAdminDashboardNotifier.new),
      ],
    );

    expect(
      find.text(
        'Manage PIT teams and PIT events setup for your assigned year level.',
      ),
      findsOneWidget,
    );
    expect(find.text('Capstone Teams'), findsNothing);
    expect(find.text('Adviser Review'), findsNothing);
    await tester.tap(find.text('Unassigned Section'));
    await tester.pumpAndSettle();
    expect(find.text('PIT EVENT'), findsOneWidget);
  });

  testWidgets('PIT lead imports directly when capstone window is closed', (
    tester,
  ) async {
    await pumpTeamsScreen(
      tester,
      mode: TeamListMode.pitLead,
      overrides: [
        studentTeamsProvider.overrideWith(
          () => _FakeStudentTeamsNotifier(
            const StudentTeamsState(
              canCreateCapstoneTeams: false,
              capstoneModeMessage:
                  'Capstone team creation is not open for this term.',
            ),
          ),
        ),
        dashboardProvider(
          'faculty',
        ).overrideWith(_FakeFacultyPitLeadDashboardNotifier.new),
        dashboardProvider(
          'admin',
        ).overrideWith(_FakeAdminDashboardNotifier.new),
      ],
    );

    expect(find.text('Capstone team creation closed'), findsNothing);
    expect(find.text('Team roster'), findsNothing);
    await tester.tap(find.text('Team options'));
    await tester.pumpAndSettle();
    expect(find.text('Add team'), findsOneWidget);
    expect(find.text('Assign instructors'), findsOneWidget);
    expect(find.text('Refresh sections'), findsNothing);
    expect(find.text('Prepare event'), findsNothing);
    await capturePreview(
      tester,
      find.byType(StudentTeamsScreen),
      'pit-lead-team-options',
      viewport: true,
    );
    await tester.tap(find.text('Import teams'));
    await tester.pumpAndSettle();
    expect(find.byType(StudentTeamsBulkImportView), findsOneWidget);
    expect(find.text('Choose a section'), findsNothing);
  });

  testWidgets(
    'Admin in PIT mode displays Year Level and PIT Event dropdown filters and event badge',
    (tester) async {
      await pumpTeamsScreen(
        tester,
        mode: TeamListMode.capstoneAdmin,
        overrides: [
          studentTeamsProvider.overrideWith(
            () => _FakeStudentTeamsNotifier(
              const StudentTeamsState(
                level: 'PIT',
                yearLevel: '1st Year',
                eventName: '1st Year Concept Pitch',
                pitEvents: [
                  {
                    'event_name': '1st Year Concept Pitch',
                    'year_level': '1st Year',
                  },
                  {
                    'event_name': '2nd Year Innovation Expo',
                    'year_level': '2nd Year',
                  },
                ],
                teams: [
                  {
                    'id': 101,
                    'name': 'Team Alpha',
                    'project_title': 'Alpha Project',
                    'level': '1st Year PIT',
                    'year_level': '1st Year',
                    'section': 'CS-1A',
                    'leader_id': 1,
                    'leader_name': 'Juan Cruz',
                    'members': [
                      {'id': 1, 'name': 'Juan Cruz', 'is_enrolled': true},
                    ],
                    'member_count': 1,
                    'pit_event_name': '1st Year Concept Pitch',
                    'current_defense_stage': '1st Year Concept Pitch',
                    'status': 'Pending',
                  },
                ],
              ),
            ),
          ),
          dashboardProvider(
            'faculty',
          ).overrideWith(_FakeFacultyPitLeadDashboardNotifier.new),
          dashboardProvider(
            'admin',
          ).overrideWith(_FakeAdminDashboardNotifier.new),
        ],
      );

      // Verify filters are rendered
      expect(find.text('1st Year'), findsWidgets);
      expect(find.text('1st Year Concept Pitch'), findsWidgets);

      // Expand section to view table
      await tester.tap(find.text('CS-1A'));
      await tester.pumpAndSettle();

      expect(find.text('PIT EVENT'), findsOneWidget);
      expect(find.text('Team Alpha'), findsOneWidget);
      // The event name should be displayed
      expect(find.text('1st Year Concept Pitch'), findsWidgets);
    },
  );

  testWidgets(
    'admin student teams scopes to Capstone initially even if state contains PIT teams',
    (tester) async {
      await pumpTeamsScreen(
        tester,
        mode: TeamListMode.capstoneAdmin,
        overrides: [
          studentTeamsProvider.overrideWith(
            () => _FakeStudentTeamsNotifier(
              const StudentTeamsState(
                teams: [
                  {
                    'id': 1,
                    'name': 'PIT 1 Team',
                    'section': 'BSIT-1A',
                    'level': '1st Year PIT',
                    'year_level': '1st Year',
                    'status': 'Pending',
                  },
                  {
                    'id': 2,
                    'name': 'PIT 2 Team',
                    'section': 'BSIT-2A',
                    'level': '2nd Year PIT',
                    'year_level': '2nd Year',
                    'status': 'Pending',
                  },
                  {
                    'id': 3,
                    'name': 'Capstone 4 Team',
                    'section': 'BSIT-4A',
                    'level': '4th Year Capstone',
                    'year_level': '4th Year',
                    'status': 'Pending',
                  },
                ],
                counts: {'all': 3, 'pending': 3, 'approved': 0, 'failed': 0},
              ),
            ),
          ),
          dashboardProvider(
            'faculty',
          ).overrideWith(_FakeFacultyPitLeadDashboardNotifier.new),
          dashboardProvider(
            'admin',
          ).overrideWith(_FakeAdminDashboardNotifier.new),
        ],
      );

      // Verify that Capstone Teams is selected
      expect(find.text('Capstone Teams'), findsOneWidget);

      // Verify only Capstone section (BSIT-4A) is displayed
      expect(find.text('BSIT-4A'), findsOneWidget);
      expect(find.text('BSIT-1A'), findsNothing);
      expect(find.text('BSIT-2A'), findsNothing);

      // Verify footer says Showing 1 of 1 teams
      expect(find.text('Showing 1 of 1 teams'), findsOneWidget);
    },
  );
}
