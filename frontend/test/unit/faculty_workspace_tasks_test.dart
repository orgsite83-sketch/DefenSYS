import 'package:defensys/screens/web/faculty/faculty_workspace_tasks.dart';
import 'package:defensys/services/adviser_grading_provider.dart';
import 'package:defensys/services/auth_provider.dart';
import 'package:defensys/services/capstone_deliverables_provider.dart';
import 'package:defensys/services/dashboard_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _team(int id, Map<String, dynamic> stage) => {
  'id': id,
  'name': 'Team $id',
  'current_stage': 'Proposal',
  'stages': [
    {'stage_label': 'Proposal', ...stage},
  ],
};

final _pendingReview = {
  'deliverables': [
    {
      'source': 'weekly_reports',
      'weekly_summary': {'pending': 2},
    },
  ],
};

final _awaitsEndorsement = {
  'deliverables': const [],
  'required_complete': true,
  'deliverables_configured': true,
  'endorsed': false,
};

final _idle = {'deliverables': const [], 'required_complete': false};

class _Auth extends AuthNotifier {
  @override
  AuthState build() =>
      const AuthState(isRestoring: false, token: 't', user: {'role': 'faculty'});
}

class _Dashboard extends DashboardNotifier {
  _Dashboard() : super('faculty');
  @override
  DashboardState build() => DashboardState(
    data: const {
      'pit_teams': [
        {'id': 1, 'yearLevel': '1st Year', 'section': 'A'},
        {'id': 2, 'yearLevel': '1st Year', 'section': 'A'},
        {'id': 3, 'yearLevel': '1st Year', 'section': 'B'},
      ],
    },
  );
  @override
  Future<void> fetchDashboardData({bool silent = false}) async {}
}

class _Deliverables extends CapstoneDeliverablesNotifier {
  @override
  CapstoneDeliverablesState build() => const CapstoneDeliverablesState();
  void set(CapstoneDeliverablesState next) => state = next;
}

void main() {
  test('PIT instructor counts one task per team needing review or endorsement',
      () {
    final teams = FacultyWorkspaceTasks.activeTermTeams(
      [
        {'id': 1, 'yearLevel': '1st Year', 'section': 'A'},
        {'id': 2, 'yearLevel': '1st Year', 'section': 'A'},
        {'id': 3, 'yearLevel': '1st Year', 'section': 'A'},
        {'id': 4, 'yearLevel': '1st Year', 'section': 'B'},
      ],
      null,
      yearLevel: '1st Year',
      section: 'A',
    );
    final count = FacultyWorkspaceTasks.pitInstructorTaskCount(
      teams: teams,
      details: {
        1: _team(1, _pendingReview),
        2: _team(2, _awaitsEndorsement),
        3: _team(3, _idle),
        4: _team(4, _pendingReview), // other section
      },
    );
    expect(count, 2);
  });

  test('PIT instructor skips endorsement when the stage does not require it',
      () {
    expect(
      FacultyWorkspaceTasks.pitInstructorAwaitsEndorsement({
        ..._awaitsEndorsement,
        'endorsement_required': false,
      }),
      isFalse,
    );
  });

  test('adviser counts reviews, endorsements, grades and signatures', () {
    final count = FacultyWorkspaceTasks.adviserTaskCount(
      teamIds: {1, 2},
      deliverableTeams: [
        _team(1, _pendingReview),
        _team(2, _awaitsEndorsement),
        _team(9, _pendingReview), // not advised
      ],
      grading: const AdviserGradingState(),
      schedules: const [],
    );
    expect(count, 2);
  });

  test('documenter counts past unsigned defenses only', () {
    final count = FacultyWorkspaceTasks.documenterTaskCount([
      {'id': 1, 'status': 'done', 'scheduled_date': '2020-01-01'},
      {
        'id': 2,
        'status': 'done',
        'scheduled_date': '2020-01-01',
        'minutes_status': 'submitted',
      },
      {'id': 3, 'status': 'scheduled', 'scheduled_date': '2999-01-01'},
    ]);
    expect(count, 1);
  });

  test('instructor badge keeps the unfiltered count while Teams is filtered',
      () {
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(_Auth.new),
        dashboardProvider('faculty').overrideWith(_Dashboard.new),
        capstoneDeliverablesProvider.overrideWith(_Deliverables.new),
      ],
    );
    addTearDown(container.dispose);
    const scope = (
      workspace: FacultyTaskWorkspace.pitInstructor,
      yearLevel: '1st Year',
      section: 'A',
    );
    container.listen(facultyTaskCountProvider(scope), (_, _) {});
    final deliverables =
        container.read(capstoneDeliverablesProvider.notifier) as _Deliverables;
    final all = CapstoneDeliverablesState(
      workspace: 'instructor',
      scope: 'pit',
      yearLevel: '1st Year',
      section: 'A',
      teams: [_team(1, _pendingReview), _team(2, _awaitsEndorsement)],
    );

    deliverables.set(all);
    expect(container.read(facultyTaskCountProvider(scope)).count, 2);

    // Searching narrows the shared list; the badge must not drop.
    final searched = CapstoneDeliverablesState(
      workspace: 'instructor',
      scope: 'pit',
      yearLevel: '1st Year',
      section: 'A',
      search: 'Team 1',
      teams: [_team(1, _pendingReview)],
    );
    deliverables.set(searched);
    expect(container.read(facultyTaskCountProvider(scope)).count, 2);

    // Clearing the search before the refetch lands still shows the old list.
    deliverables.set(
      CapstoneDeliverablesState(
        workspace: 'instructor',
        scope: 'pit',
        yearLevel: '1st Year',
        section: 'A',
        teams: searched.teams,
      ),
    );
    expect(container.read(facultyTaskCountProvider(scope)).count, 2);

    // A fresh unfiltered list is counted again.
    deliverables.set(
      CapstoneDeliverablesState(
        workspace: 'instructor',
        scope: 'pit',
        yearLevel: '1st Year',
        section: 'A',
        teams: [_team(1, _idle), _team(2, _awaitsEndorsement)],
      ),
    );
    expect(container.read(facultyTaskCountProvider(scope)).count, 1);
  });
}
