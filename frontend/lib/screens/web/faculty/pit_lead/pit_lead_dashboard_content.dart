import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../services/dashboard_provider.dart';
import '../../admin/admin_overview_workspace.dart';

/// Reuses the admin overview with the lead's authorized year projection.
class PitLeadDashboardContent extends ConsumerWidget {
  final Map<String, dynamic>? data;
  final String facultyName;
  final String? error;
  final bool refreshing;
  final VoidCallback onOpenStudentTeams;
  final VoidCallback onFormTeams;
  final VoidCallback onAssignInstructors;
  final VoidCallback onCreatePitEvent;
  final VoidCallback onOpenScheduler;
  final VoidCallback onOpenDefenseBoard;
  final VoidCallback onOpenGradeCenter;
  final VoidCallback onOpenRubrics;
  final VoidCallback onOpenCohort;
  final VoidCallback onOpenPitEvents;
  final VoidCallback onOpenAuditCompliance;

  const PitLeadDashboardContent({
    super.key,
    required this.data,
    required this.facultyName,
    this.error,
    this.refreshing = false,
    required this.onOpenStudentTeams,
    required this.onFormTeams,
    required this.onAssignInstructors,
    required this.onCreatePitEvent,
    required this.onOpenScheduler,
    required this.onOpenDefenseBoard,
    required this.onOpenGradeCenter,
    required this.onOpenRubrics,
    required this.onOpenCohort,
    required this.onOpenPitEvents,
    required this.onOpenAuditCompliance,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = Map<String, dynamic>.from(
      data?['pit_lead_overview'] as Map? ?? {},
    );
    return AdminOverviewWorkspace(
      pitLeadYear: data?['pit_lead_year']?.toString() ?? 'Unassigned year',
      data: data == null
          ? null
          : {
              'active_semester':
                  overview['active_semester'] ?? data?['active_semester'],
              'overview': overview,
              'recent_activity': overview['recent_activity'],
            },
      error: error,
      loading: data == null && error == null,
      refreshing: refreshing,
      onRefresh: () => ref
          .read(dashboardProvider('faculty').notifier)
          .fetchDashboardData(silent: true),
      onAction: (item) {
        switch (item['id']) {
          case 'unassigned_students':
            onFormTeams();
            return;
          case 'unassigned_instructors':
            onAssignInstructors();
            return;
          case 'missing_pit_events':
            onCreatePitEvent();
            return;
        }
        // Never follow an admin route from this workspace.
        switch (item['target_section']) {
          case 'userManagement':
          case 'pit_instructors':
          case 'cohort':
            onOpenCohort();
          case 'defenseStages':
          case 'pit_events':
            onOpenPitEvents();
          case 'studentTeams':
          case 'student_teams':
            onOpenStudentTeams();
          case 'defenseBoardReadiness':
          case 'defense_scheduler':
            onOpenScheduler();
          case 'defenseBoardSchedules':
          case 'defense_board':
            onOpenDefenseBoard();
          case 'gradeCenter':
          case 'grade_center':
            onOpenGradeCenter();
          case 'rubrics':
            onOpenRubrics();
          case 'auditCompliance':
          case 'audit_compliance':
            onOpenAuditCompliance();
        }
      },
    );
  }
}
