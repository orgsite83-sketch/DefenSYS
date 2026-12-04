import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/adviser_workflow.dart';
import '../../../models/documenter_assignment.dart';
import '../../../services/adviser_grading_provider.dart';
import '../../../services/auth_provider.dart';
import '../../../services/capstone_deliverables_provider.dart';
import '../../../services/dashboard_provider.dart';
import '../../../services/defense/adviser_defense_provider.dart';
import '../../../services/documenter_provider.dart';
import '../shared/team_deliverables/deliverables_view_types.dart';

/// Task rules shared by the faculty overviews and their sidebar badges, so a
/// badge always equals the number of tasks its overview lists.
class FacultyWorkspaceTasks {
  const FacultyWorkspaceTasks._();

  static int? id(dynamic value) => int.tryParse(value?.toString() ?? '');

  /// Dashboard teams in the active term, optionally narrowed to a year/section.
  static List<Map<String, dynamic>> activeTermTeams(
    List? raw,
    String? activeTerm, {
    String? yearLevel,
    String? section,
  }) {
    bool matches(String? filter, dynamic value) =>
        filter == null ||
        filter.isEmpty ||
        value?.toString().toLowerCase() == filter.toLowerCase();
    return (raw ?? const [])
        .whereType<Map>()
        .map((team) => Map<String, dynamic>.from(team))
        .where((team) {
          final semester = team['semester'];
          final schoolYear = team['schoolYear'];
          final inTerm =
              activeTerm == null ||
              activeTerm == 'Not configured' ||
              semester == null ||
              schoolYear == null ||
              '$semester, A.Y. $schoolYear' == activeTerm;
          return inTerm &&
              matches(yearLevel, team['yearLevel']) &&
              matches(section, team['section']);
        })
        .toList();
  }

  /// PIT instructor: required items are in but the stage is not yet endorsed.
  static bool pitInstructorAwaitsEndorsement(Map<String, dynamic> stage) =>
      stage['required_complete'] == true &&
      stage['deliverables_configured'] == true &&
      stage['endorsed'] != true &&
      stage['endorsement_required'] != false;

  /// Adviser: nothing left to review and required items are complete.
  static bool adviserAwaitsEndorsement(
    Map<String, dynamic>? stage,
    int pendingReviews,
  ) =>
      stage != null &&
      pendingReviews == 0 &&
      stage['required_complete'] == true &&
      (stage['deliverables_configured'] == true ||
          stage['is_presentation_only'] == true) &&
      stage['endorsed'] != true;

  /// One task per team: pending submissions first, otherwise endorsement.
  static int pitInstructorTaskCount({
    required List<Map<String, dynamic>> teams,
    required Map<int, Map<String, dynamic>> details,
  }) {
    var count = 0;
    for (final team in teams) {
      final detail = details[id(team['id'])];
      if (detail == null) continue;
      final stage = DeliverablesTriageHelper.resolveActiveStage(detail);
      if (stage == null) continue;
      if (DeliverablesTriageHelper.pendingReviewCount(detail) > 0 ||
          pitInstructorAwaitsEndorsement(stage)) {
        count++;
      }
    }
    return count;
  }

  /// Reviews, endorsements, grades and minutes signatures, as listed on the
  /// adviser overview.
  static int adviserTaskCount({
    required Set<int> teamIds,
    required Iterable<Map<String, dynamic>> deliverableTeams,
    required AdviserGradingState grading,
    required Iterable<Map<String, dynamic>> schedules,
  }) {
    var count = 0;
    for (final team in deliverableTeams) {
      if (!teamIds.contains(id(team['id']))) continue;
      final pending = DeliverablesTriageHelper.pendingReviewCount(team);
      if (pending > 0) count++;
      final stage = DeliverablesTriageHelper.resolveActiveStage(team);
      if (adviserAwaitsEndorsement(stage, pending)) count++;
    }
    for (final grade in grading.grades) {
      if (!teamIds.contains(id(grade['team_id']))) continue;
      final guidance = AdviserGradingStatus.fromGrade(
        grade,
        enabled: grading.adviserGradingEnabled,
        error: grading.error,
      );
      if (guidance.needsGrade) count++;
    }
    for (final schedule in schedules) {
      if (schedule['scope'] != 'capstone' ||
          !teamIds.contains(id(schedule['team_id']))) {
        continue;
      }
      if (AdviserMinutesStatus.fromSchedule(schedule).needsSignature) count++;
    }
    return count;
  }

  static int documenterTaskCount(Iterable<Map<String, dynamic>> assignments) {
    final now = DocumenterAssignment.manilaNow;
    return assignments
        .map(DocumenterAssignment.new)
        .where((a) => a.matches(DocumenterFilter.needsAction, now))
        .length;
  }
}

enum FacultyTaskWorkspace { adviser, pitInstructor, documenter }

typedef FacultyTaskScope = ({
  FacultyTaskWorkspace workspace,
  String yearLevel,
  String section,
});

class FacultyTaskCount {
  const FacultyTaskCount(this.count, {this.token, this.filteredTeams});

  final int count;
  final String? token;

  /// Deliverables list last seen while the Teams screen was filtered. It is
  /// never counted, even after the filters reset but before the refetch lands.
  final List<Map<String, dynamic>>? filteredTeams;
}

/// Sidebar badge count for a faculty workspace. The deliverables list is
/// shared with the Teams screen; while that screen is filtered the last
/// unfiltered count is kept rather than counting a partial list.
final facultyTaskCountProvider =
    NotifierProvider.family<
      FacultyTaskCountNotifier,
      FacultyTaskCount,
      FacultyTaskScope
    >(FacultyTaskCountNotifier.new);

class FacultyTaskCountNotifier extends Notifier<FacultyTaskCount> {
  FacultyTaskCountNotifier(this.scope);

  final FacultyTaskScope scope;

  @override
  FacultyTaskCount build() {
    final token = ref.watch(authProvider.select((s) => s.token));
    final previous = stateOrNull?.token == token ? stateOrNull : null;
    switch (scope.workspace) {
      case FacultyTaskWorkspace.documenter:
        final assignments = ref.watch(
          documenterProvider.select((s) => s.assignments),
        );
        return FacultyTaskCount(
          FacultyWorkspaceTasks.documenterTaskCount(assignments),
          token: token,
        );
      case FacultyTaskWorkspace.adviser:
      case FacultyTaskWorkspace.pitInstructor:
        final isAdviser = scope.workspace == FacultyTaskWorkspace.adviser;
        final data = ref.watch(dashboardProvider('faculty')).data;
        final deliverables = ref.watch(capstoneDeliverablesProvider);
        final unfiltered =
            deliverables.workspace == (isAdviser ? 'adviser' : 'instructor') &&
            deliverables.scope == (isAdviser ? 'capstone' : 'pit') &&
            (isAdviser ||
                ((deliverables.yearLevel ?? '') == scope.yearLevel &&
                    (deliverables.section ?? '') == scope.section)) &&
            deliverables.search.isEmpty &&
            deliverables.status.isEmpty &&
            deliverables.selectedStage.isEmpty &&
            deliverables.batchId.isEmpty &&
            deliverables.participation == 'ongoing';
        if (!unfiltered ||
            identical(deliverables.teams, previous?.filteredTeams)) {
          return FacultyTaskCount(
            previous?.count ?? 0,
            token: token,
            filteredTeams: unfiltered
                ? previous?.filteredTeams
                : deliverables.teams,
          );
        }
        final activeTerm = data?['active_semester']?.toString();
        if (isAdviser) {
          final teams = FacultyWorkspaceTasks.activeTermTeams(
            data?['advised_teams'] as List?,
            activeTerm,
          );
          return FacultyTaskCount(
            FacultyWorkspaceTasks.adviserTaskCount(
              teamIds: teams
                  .map((t) => FacultyWorkspaceTasks.id(t['id']))
                  .whereType<int>()
                  .toSet(),
              deliverableTeams: deliverables.teams,
              grading: ref.watch(adviserGradingProvider),
              schedules: ref.watch(adviserDefenseProvider).schedules,
            ),
            token: token,
          );
        }
        final teams = FacultyWorkspaceTasks.activeTermTeams(
          data?['pit_teams'] as List?,
          activeTerm,
          yearLevel: scope.yearLevel,
          section: scope.section,
        );
        return FacultyTaskCount(
          FacultyWorkspaceTasks.pitInstructorTaskCount(
            teams: teams,
            details: {
              for (final team in deliverables.teams)
                if (FacultyWorkspaceTasks.id(team['id']) != null)
                  FacultyWorkspaceTasks.id(team['id'])!: team,
            },
          ),
          token: token,
        );
    }
  }
}
