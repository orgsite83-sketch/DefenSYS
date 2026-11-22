import 'package:defensys/models/team_workflow_status.dart';

enum DeliverablesViewMode { dossier, matrix }

/// Only submitted titles that this faculty member can act on enter the queue.
List<({int teamId, String stageLabel, String conceptKey})>
pendingTeamTitleReviews(
  Iterable<Map<String, dynamic>> teams, {
  required String stageLabel,
}) {
  final targets = <({int teamId, String stageLabel, String conceptKey})>[];
  for (final team in teams) {
    final stage = (team['stages'] as List? ?? [])
        .whereType<Map>()
        .where((stage) => stage['stage_label'] == stageLabel)
        .firstOrNull;
    final selected = team['selected_stage'];
    final active =
        stage ??
        (selected is Map && selected['stage_label'] == stageLabel
            ? selected
            : null);
    final workflow = active?['concept_workflow'] as Map? ?? {};
    final teamId = int.tryParse('${team['id']}');
    if (teamId == null || workflow['enabled'] != true) continue;
    final selectedKey = '${workflow['section_selected_key'] ?? ''}';
    for (final concept
        in (workflow['concepts'] as List? ?? []).whereType<Map>()) {
      final review = concept['title_review'] as Map? ?? {};
      final key = '${concept['key'] ?? ''}';
      if (key.isNotEmpty &&
          (selectedKey.isEmpty || selectedKey == key) &&
          review['state'] == 'submitted' &&
          review['can_accept'] == true) {
        targets.add((teamId: teamId, stageLabel: stageLabel, conceptKey: key));
      }
    }
  }
  return targets;
}

/// Discover normal-stage shared work once per section/context without opening
/// or creating a concept round. Concept hearings keep their existing workspace.
List<Map<String, dynamic>> sharedChecklistsForTeams(
  Iterable<Map<String, dynamic>> teams, {
  required String stageLabel,
}) {
  final groups = <String, Map<String, dynamic>>{};
  for (final team in teams) {
    final stage = DeliverablesTriageHelper.resolveActiveStage(team);
    final summary = stage?['shared_deliverables_summary'];
    if (stage?['stage_label'] != stageLabel ||
        (stage?['concept_workflow'] as Map?)?['enabled'] == true ||
        summary is! Map) {
      continue;
    }
    final row = Map<String, dynamic>.from(summary);
    groups.putIfAbsent('${row['section_id']}-${row['context_id']}', () => row);
  }
  return groups.values.toList();
}

enum TeamTriageFilter {
  all,
  needsAttention,
  forReview,
  readyToSchedule,
  inProgress,
  closed,
  needsReview,
  awaitingEndorsement,
  readyForDefense,
  overdue,
  replacementConcepts,
  adviserReview,
  readyRedefense,
  redefenseScheduled,
  failed,
  awaitingFiles,
  changesRequested,
  scheduled,
  awaitingEvaluation,
  evaluating,
  awaitingVerdict,
  gradingIncomplete,
  awaitingResults,
  awaitingCompletion,
  pendingPostDefense,
  archiveReviewPending,
  revisionsPending,
  redefenseRequired,
  completed,
  moduleConfirmation,
  sharedAcknowledgment,
  sharedClearance,
  paused,
  postponed,
  noShow,
  cancelled,
  archived,
  notConfigured,
  onHold,
}

class DeliverablesTriageHelper {
  /// The short menu groups detailed workflow states without changing them.
  /// Each team belongs to exactly one group for the selected stage/event.
  static const summaryFilters = <TeamTriageFilter, String>{
    TeamTriageFilter.all: 'All teams',
    TeamTriageFilter.needsAttention: 'Needs attention',
    TeamTriageFilter.forReview: 'For review',
    TeamTriageFilter.readyToSchedule: 'Ready to schedule',
    TeamTriageFilter.inProgress: 'In progress',
    TeamTriageFilter.closed: 'Closed',
    TeamTriageFilter.notConfigured: 'Not configured',
  };

  static TeamTriageFilter summaryFilter(
    Map<String, dynamic> team, {
    String scope = 'capstone',
  }) {
    final status = TeamWorkflowStatus.fromStage(
      resolveActiveStage(team) ?? {},
      scope: scope,
    );
    return switch (status.code) {
      'not_configured' => TeamTriageFilter.notConfigured,
      'needs_review' ||
      'concept_review_pending' ||
      'module_confirmation_pending' ||
      'shared_acknowledgment_pending' ||
      'awaiting_endorsement' ||
      'archive_review_pending' => TeamTriageFilter.forReview,
      'ready_to_schedule' ||
      'ready_to_schedule_redefense' => TeamTriageFilter.readyToSchedule,
      'scheduled' ||
      'awaiting_evaluation' ||
      'evaluating' ||
      'awaiting_verdict' ||
      'awaiting_concept_selection' ||
      'grading_incomplete' ||
      'awaiting_results' ||
      'awaiting_completion' ||
      'pending_post_defense' => TeamTriageFilter.inProgress,
      'completed' ||
      'passed' ||
      'failed' ||
      'project_rejected' ||
      'cancelled' ||
      'archived' => TeamTriageFilter.closed,
      _ => TeamTriageFilter.needsAttention,
    };
  }

  /// Use the workflow codes behind team badges, rather than the legacy
  /// four-option server dropdown. Counts follow the selected stage.
  static const workflowFilters = <TeamTriageFilter, (String, String)>{
    TeamTriageFilter.awaitingFiles: ('awaiting_files', 'Awaiting files'),
    TeamTriageFilter.changesRequested: (
      'changes_requested',
      'Changes requested',
    ),
    TeamTriageFilter.scheduled: ('scheduled', 'Scheduled'),
    TeamTriageFilter.awaitingEvaluation: (
      'awaiting_evaluation',
      'Awaiting evaluation',
    ),
    TeamTriageFilter.evaluating: ('evaluating', 'Evaluation in progress'),
    TeamTriageFilter.awaitingVerdict: ('awaiting_verdict', 'Awaiting verdict'),
    TeamTriageFilter.gradingIncomplete: (
      'grading_incomplete',
      'Grading incomplete',
    ),
    TeamTriageFilter.awaitingResults: ('awaiting_results', 'Awaiting results'),
    TeamTriageFilter.awaitingCompletion: (
      'awaiting_completion',
      'Awaiting completion',
    ),
    TeamTriageFilter.pendingPostDefense: (
      'pending_post_defense',
      'Awaiting post-defense',
    ),
    TeamTriageFilter.archiveReviewPending: (
      'archive_review_pending',
      'Archive review',
    ),
    TeamTriageFilter.revisionsPending: (
      'revisions_pending',
      'Revisions pending',
    ),
    TeamTriageFilter.redefenseRequired: (
      'redefense_required',
      'Re-defense required',
    ),
    TeamTriageFilter.completed: ('completed', 'Completed / Passed'),
    TeamTriageFilter.moduleConfirmation: (
      'module_confirmation_pending',
      'Confirm module names',
    ),
    TeamTriageFilter.sharedAcknowledgment: (
      'shared_acknowledgment_pending',
      'Review shared systems',
    ),
    TeamTriageFilter.sharedClearance: (
      'shared_clearance_pending',
      'Shared papers pending',
    ),
    TeamTriageFilter.paused: ('paused', 'Interrupted'),
    TeamTriageFilter.postponed: ('postponed', 'Postponed'),
    TeamTriageFilter.noShow: ('no_show', 'No-show'),
    TeamTriageFilter.cancelled: ('cancelled', 'Cancelled'),
    TeamTriageFilter.archived: ('archived', 'Archived'),
    TeamTriageFilter.notConfigured: ('not_configured', 'Not configured'),
    TeamTriageFilter.onHold: ('on_hold', 'On hold'),
  };

  /// Dashboard summaries follow the current stage, independent of a historical
  /// stage selected in the deliverables workspace.
  static Map<String, dynamic>? resolveCurrentStage(Map<String, dynamic> team) {
    final current = team['current_stage']?.toString();
    for (final stage in (team['stages'] as List? ?? []).whereType<Map>()) {
      if (current != null && stage['stage_label']?.toString() == current) {
        return Map<String, dynamic>.from(stage);
      }
    }
    return resolveActiveStage(team);
  }

  static Map<String, dynamic>? resolveActiveStage(Map<String, dynamic> team) {
    final stages =
        (team['stages'] as List?)
            ?.whereType<Map>()
            .map((s) => Map<String, dynamic>.from(s))
            .toList() ??
        [];
    final currentStageLabel = team['current_stage']?.toString();
    final selectedStageMap = team['selected_stage'] is Map
        ? Map<String, dynamic>.from(team['selected_stage'] as Map)
        : null;

    Map<String, dynamic>? activeStage = selectedStageMap;
    if (activeStage == null &&
        currentStageLabel != null &&
        currentStageLabel.isNotEmpty) {
      activeStage = stages.firstWhere(
        (s) => s['stage_label']?.toString() == currentStageLabel,
        orElse: () => stages.isNotEmpty ? stages.first : <String, dynamic>{},
      );
    }
    if ((activeStage == null || activeStage.isEmpty) && stages.isNotEmpty) {
      activeStage = stages.first;
    }
    return activeStage != null && activeStage.isNotEmpty ? activeStage : null;
  }

  static List<Map> items(Map<String, dynamic> stage) =>
      TeamWorkflowStatus.items(stage);

  static bool isPending(Map item) {
    return TeamWorkflowStatus.isPendingReview(item);
  }

  static int pendingReviewCount(Map<String, dynamic> team) {
    final stage = resolveActiveStage(team);
    return stage == null ? 0 : TeamWorkflowStatus.pendingReviewCount(stage);
  }

  static bool hasPendingReview(Map<String, dynamic> team) =>
      pendingReviewCount(team) > 0;

  // Stable partition: preserve API ordering within each group and never mutate
  // provider state. Selection is tracked separately by team ID.
  static List<Map<String, dynamic>> reviewFirst(
    Iterable<Map<String, dynamic>> teams,
  ) {
    final pending = <Map<String, dynamic>>[];
    final other = <Map<String, dynamic>>[];
    for (final team in teams) {
      (hasPendingReview(team) ? pending : other).add(team);
    }
    return [...pending, ...other];
  }

  static bool isReadyForDefense(Map<String, dynamic> team) {
    final activeStage = resolveActiveStage(team);
    if (activeStage == null) return false;
    if (activeStage['has_active_schedule'] == true ||
        activeStage['has_done_schedule'] == true) {
      return false;
    }

    return !hasPendingReview(team) &&
        TeamWorkflowStatus.fromStage(activeStage).code == 'ready_to_schedule';
  }

  static bool isAwaitingEndorsement(Map<String, dynamic> team) {
    final stage = resolveActiveStage(team);
    return stage != null &&
        TeamWorkflowStatus.fromStage(stage).code == 'awaiting_endorsement';
  }

  static bool isOverdueOrMissing(Map<String, dynamic> team) {
    final activeStage = resolveActiveStage(team);
    if (activeStage == null) return false;

    final statusDetail =
        activeStage['stage_status_detail']?.toString() ??
        activeStage['status']?.toString();
    if (statusDetail == 'missing_requirements' ||
        statusDetail == 'missing' ||
        activeStage['required_complete'] == false) {
      final pre =
          (activeStage['pre'] as List?)?.whereType<Map>().toList() ?? [];
      final hasMissing = pre.any(
        (d) =>
            d['required'] == true &&
            d['uploaded'] != true &&
            d['is_waived'] != true,
      );
      if (hasMissing ||
          statusDetail == 'missing' ||
          statusDetail == 'missing_requirements') {
        return true;
      }
    }
    return false;
  }

  static bool matchesFilter(
    Map<String, dynamic> team,
    TeamTriageFilter filter, {
    String scope = 'capstone',
  }) {
    if (filter == TeamTriageFilter.all) return true;
    if (summaryFilters.containsKey(filter)) {
      return summaryFilter(team, scope: scope) == filter;
    }
    final workflowFilter = workflowFilters[filter];
    if (workflowFilter != null) {
      final status = TeamWorkflowStatus.fromStage(
        resolveActiveStage(team) ?? {},
        scope: scope,
      ).code;
      return status == workflowFilter.$1 ||
          filter == TeamTriageFilter.awaitingVerdict &&
              status == 'awaiting_concept_selection' ||
          filter == TeamTriageFilter.completed && status == 'passed';
    }
    switch (filter) {
      case TeamTriageFilter.replacementConcepts:
        return (resolveActiveStage(team)?['concept_workflow'] as Map? ??
                {})['status'] ==
            'replacement_concepts_needed';
      case TeamTriageFilter.adviserReview:
        return [
          'concept_review_pending',
          'concept_endorsement_pending',
          'module_confirmation_pending',
          'shared_acknowledgment_pending',
        ].contains(
          (resolveActiveStage(team)?['concept_workflow'] as Map? ??
              {})['status'],
        );
      case TeamTriageFilter.readyRedefense:
        return TeamWorkflowStatus.fromStage(
              resolveActiveStage(team) ?? {},
            ).code ==
            'ready_to_schedule_redefense';
      case TeamTriageFilter.redefenseScheduled:
        final workflow =
            resolveActiveStage(team)?['concept_workflow'] as Map? ?? {};
        return workflow['status'] == 'scheduled' &&
            (workflow['round'] as int? ?? 1) > 1;
      case TeamTriageFilter.failed:
        return ['failed', 'project_rejected'].contains(
          TeamWorkflowStatus.fromStage(resolveActiveStage(team) ?? {}).code,
        );
      case TeamTriageFilter.all:
        return true;
      case TeamTriageFilter.needsReview:
        return hasPendingReview(team);
      case TeamTriageFilter.awaitingEndorsement:
        return isAwaitingEndorsement(team);
      case TeamTriageFilter.readyForDefense:
        return isReadyForDefense(team);
      case TeamTriageFilter.overdue:
        return isOverdueOrMissing(team);
      default:
        return false;
    }
  }

  static Map<TeamTriageFilter, int> computeCounts(
    List<Map<String, dynamic>> teams, {
    String scope = 'capstone',
  }) {
    return {
      for (final filter in TeamTriageFilter.values)
        filter: teams
            .where((team) => matchesFilter(team, filter, scope: scope))
            .length,
    };
  }
}
