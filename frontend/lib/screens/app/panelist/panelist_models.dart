import 'dart:convert';
import 'package:flutter/material.dart';
import '../../../utils/rubric_scoring.dart';
import '../../../models/team_workflow_status.dart';

class TeamMember {
  final String id;
  final String name;
  final bool isLeader;
  const TeamMember({
    required this.id,
    required this.name,
    this.isLeader = false,
  });
}

class TeamData {
  final String activityType;
  final int? reDemoId;
  final int? sourceScheduleId;
  final Map<String, dynamic> reDemo;
  Map<String, dynamic> reDemoDraft = {};
  bool get isReDemo => activityType == 're_demo';
  bool get usesReDemoMinutes =>
      isReDemo &&
      (reDemo['uses_minutes'] == true || reDemo['documenter_id'] != null);
  bool get reDemoReviewed => reDemo['reviewed_at'] != null;
  bool get canFinishReDemoReview =>
      usesReDemoMinutes &&
      !reDemoReviewed &&
      reDemo['can_finish_review'] == true;
  final String name, project, defenseDate;
  final String teamId;
  final String scheduleId;
  final String sessionId;
  final String legacySessionId;
  final String sessionLabel, sessionStartTime, sessionEndTime;
  final String semesterId;
  final String semesterLabel;
  final String defenseStageId;
  final String displayStatus;
  final bool isCompleted;
  final String scope;
  final bool isCapstone;
  final List<String> members;
  final List<TeamMember> memberDetails;
  final List<Criterion> criteria;
  final int panelWeight;
  final int peerWeight;
  final int adviserWeight;
  final Map<String, dynamic>? panelRubric;
  final String stageName;
  final String eventName;
  final String startTime;
  final String room;
  final String leaderName;
  final String adviserName;
  final String instructorName;
  final String section;
  final String level;

  bool get isLockedByDate {
    if (scheduledDate == null) return true;
    return manilaToday.isBefore(scheduledDate!);
  }

  final DateTime? scheduledDate;
  final bool? serverGradingAvailable;
  final String gradingUnavailableReason;
  final String evaluationContext;
  final String draftContext;
  final bool? serverCanIssueVerdict;
  final String verdictUnavailableReason;
  final String scheduleStatus;
  List<Map<String, dynamic>> draftSubmissions;
  String? draftSavedAt;
  String? draftVersion;
  bool hasUnsavedChanges = false;
  bool hasSubmissionMismatch = false;
  bool isPosted;
  List<Map<String, dynamic>> submittedSubmissions;
  final List<Map<String, dynamic>> defenseMaterials;
  final List<Map<String, dynamic>> assessmentConcepts;
  final Map<String, dynamic> gradingWorkspace;

  final bool isChair;
  String? verdict;
  String? verdictRemarks;
  String? verdictByName;
  String? revisionDeadline;
  bool redefenseVerificationRequired;
  Map<String, dynamic>? workflowGrade;
  int attemptCount;
  int? gradeId;

  TeamData({
    this.activityType = 'defense',
    this.reDemoId,
    this.sourceScheduleId,
    this.reDemo = const {},
    required this.name,
    required this.project,
    required this.defenseDate,
    required this.teamId,
    this.scheduleId = '',
    this.sessionId = '',
    this.legacySessionId = '',
    this.sessionLabel = '',
    this.sessionStartTime = '',
    this.sessionEndTime = '',
    this.semesterId = '',
    this.semesterLabel = '',
    this.defenseStageId = '',
    this.displayStatus = '',
    this.isCompleted = false,
    required this.scope,
    required this.isCapstone,
    required this.members,
    required this.memberDetails,
    required this.criteria,
    required this.isPosted,
    this.stageName = '',
    this.eventName = '',
    this.startTime = '',
    this.room = '',
    this.leaderName = '',
    this.adviserName = '',
    this.instructorName = '',
    this.section = '',
    this.level = '',
    this.submittedSubmissions = const [],
    this.defenseMaterials = const [],
    this.assessmentConcepts = const [],
    this.gradingWorkspace = const {},
    this.panelWeight = 50,
    this.peerWeight = 20,
    this.adviserWeight = 0,
    this.panelRubric,
    DateTime? scheduledDate,
    this.serverGradingAvailable,
    this.gradingUnavailableReason = '',
    this.evaluationContext = '',
    this.draftContext = '',
    this.serverCanIssueVerdict,
    this.verdictUnavailableReason = '',
    this.scheduleStatus = 'scheduled',
    this.draftSubmissions = const [],
    this.draftSavedAt,
    this.draftVersion,
    this.isChair = false,
    this.verdict,
    this.verdictRemarks,
    this.verdictByName,
    this.revisionDeadline,
    this.redefenseVerificationRequired = false,
    this.workflowGrade,
    this.attemptCount = 1,
    this.gradeId,
  }) : scheduledDate =
           scheduledDate ??
           DateTime.tryParse(
             RegExp(r'\d{4}-\d{2}-\d{2}').firstMatch(defenseDate)?.group(0) ??
                 '',
           );

  static DateTime get manilaToday {
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));
    return DateTime(now.year, now.month, now.day);
  }

  String get defenseStage => stageName.isNotEmpty ? stageName : eventName;
  bool get isToday => scheduledDate == manilaToday;
  bool get usesDefenseVerdict => isCapstone || usesAutomaticOutcomes;
  bool get usesAutomaticOutcomes => outcomeRule?['automatic'] == true;
  bool get usesDocumenterOutcome =>
      isCapstone &&
      ((workflowGrade?['workflow'] as Map?)?['deliberation']
              as Map?)?['revision_mode'] ==
          'documenter';
  bool get usesConceptWorkspace =>
      assessmentConcepts.isNotEmpty || conceptWorkflow?['enabled'] == true;
  bool get showsOutcomeWorkspace =>
      usesConceptWorkspace && !usesDocumenterOutcome;
  Map<String, dynamic>? get sharedReview {
    final value = gradingWorkspace['shared_review'];
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  bool get hasSharedSystem =>
      sharedReview != null ||
      conceptWorkflow?['selection_mode'] == 'shared_module' ||
      conceptWorkflow?['section_project_id'] != null;

  bool get usesSharedConceptWorkspace =>
      usesConceptWorkspace && hasSharedSystem;

  List<Map<String, dynamic>> get hearingConcepts =>
      ((conceptWorkflow?['hearing_concepts'] ?? conceptWorkflow?['concepts'])
                  as List? ??
              assessmentConcepts)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();

  String systemTitleFor(String key) {
    final candidate = assessmentConcepts
        .where((row) => row['key'] == key)
        .firstOrNull;
    final systems = (sharedReview?['systems'] as List? ?? []).whereType<Map>();
    return (candidate?['system_title'] ??
            systems.where((row) => row['key'] == key).firstOrNull?['title'] ??
            hearingConcepts
                .where((row) => row['key'] == key)
                .firstOrNull?['system_title'] ??
            '')
        .toString();
  }

  String get selectedSharedConceptKey =>
      (sharedReview?['selected_key'] ??
              conceptWorkflow?['section_selected_key'] ??
              (conceptWorkflow?['shared_selection'] as Map?)?['selected_key'] ??
              hearingConcepts
                  .where((row) => row['section_selected'] == true)
                  .firstOrNull?['key'] ??
              '')
          .toString();

  /// Assignment identity comes from the captured hearing, never the first seed.
  String get assignmentProjectTitle {
    if (!usesConceptWorkspace) return project;
    if (hasSharedSystem && selectedSharedConceptKey.isNotEmpty) {
      final candidates = [...assessmentConcepts, ...hearingConcepts];
      final title =
          candidates
              .where((row) => row['key'] == selectedSharedConceptKey)
              .firstOrNull?['title']
              ?.toString() ??
          '';
      if (title.isNotEmpty) return title;
    }
    if (hasPitConceptDecision && (pitSelectedTitle ?? '').isNotEmpty) {
      return pitSelectedTitle!;
    }
    final recorded = verdict ?? workflowGrade?['verdict'];
    if (['approved', 'approved_with_revisions'].contains(recorded)) {
      final title =
          hearingConcepts
              .where(
                (row) => [
                  'approved',
                  'approved_with_revisions',
                ].contains(row['decision']),
              )
              .firstOrNull?['title']
              ?.toString() ??
          '';
      return title.isNotEmpty ? title : project;
    }
    final candidates = assessmentConcepts.isNotEmpty
        ? assessmentConcepts
        : hearingConcepts;
    final count = candidates
        .map((row) => row['key'])
        .where((key) => key != null)
        .toSet()
        .length;
    final label = hasSharedSystem
        ? count == 1
              ? 'Module proposal under assessment'
              : 'Module proposals under assessment'
        : count == 1
        ? 'Concept under assessment'
        : 'Concepts under assessment';
    return count > 0
        ? '$label · $count ${count == 1 ? 'proposal' : 'proposals'}'
        : label;
  }

  List<Map<String, dynamic>> get sharedMaterials =>
      (gradingWorkspace['shared_materials'] as List? ?? [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
  List<Map<String, dynamic>> get teamMaterials {
    final raw = gradingWorkspace['team_materials'] as List?;
    if (raw != null) {
      return raw
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
    }
    final keys = assessmentConcepts.map((row) => row['key']).toSet();
    return defenseMaterials.map((row) {
      final key = (row['slot_key'] ?? '').toString().split(':').first;
      return {...row, 'candidate_key': keys.contains(key) ? key : ''};
    }).toList();
  }

  Map<String, dynamic> get assessmentProgress => Map<String, dynamic>.from(
    (workflowGrade?['workflow'] as Map?)?['assessment_progress'] as Map? ?? {},
  );
  int? get panelSubmitted =>
      (assessmentProgress['panel_evaluators_submitted'] as num?)?.toInt();
  int? get panelRequired =>
      (assessmentProgress['panel_evaluators_required'] as num?)?.toInt();
  Map<String, dynamic>? get conceptWorkflow {
    final raw = (workflowGrade?['workflow'] as Map? ?? {})['concept_workflow'];
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  Map<String, dynamic>? get outcomeRule {
    final value = (workflowGrade?['workflow'] as Map?)?['outcome_rule'];
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  /// Decision duties are separate from this evaluator's submitted scores.
  /// Only server-authorized actions receive an actionable status.
  TeamWorkflowStatus? get teamOutcomeStatus {
    if (!usesConceptWorkspace) return null;
    final workflow = workflowGrade?['workflow'] as Map? ?? {};
    final finalized = isCompleted || workflowGrade?['status'] == 'published';
    final direction = workflow['redefense_direction'];
    if (!finalized &&
        isChair &&
        direction is Map &&
        '${direction['direction'] ?? ''}'.isEmpty &&
        direction['can_decide'] == true) {
      return const TeamWorkflowStatus(
        'next_attempt_decision_required',
        'Next attempt decision needed',
        WorkflowStatusTone.attention,
      );
    }
    if (hasVerdict || '${workflowGrade?['verdict'] ?? ''}'.isNotEmpty) {
      return null;
    }
    if (!usesDefenseVerdict) {
      if (!hasConceptWorkflow || hasPitConceptDecision) return null;
      return !finalized && canRecordPitConceptDecision
          ? const TeamWorkflowStatus(
              'project_decision_required',
              'Project decision needed',
              WorkflowStatusTone.attention,
            )
          : const TeamWorkflowStatus(
              'project_decision_pending',
              'Project decision pending',
              WorkflowStatusTone.neutral,
            );
    }
    if (usesAutomaticOutcomes) {
      final rule = outcomeRule!;
      if (rule['panel_complete'] == false) {
        return const TeamWorkflowStatus(
          'outcome_awaiting_panel',
          'Outcome: awaiting panel',
          WorkflowStatusTone.neutral,
        );
      }
      if (hasSharedSystem &&
          selectedSharedConceptKey.isEmpty &&
          '${sharedReview?['verdict'] ?? ''}'.isEmpty) {
        return const TeamWorkflowStatus(
          'outcome_awaiting_shared_decision',
          'Outcome: awaiting shared decision',
          WorkflowStatusTone.neutral,
        );
      }
      final qualifying = (rule['assessments'] as List? ?? [])
          .whereType<Map>()
          .where((row) => row['qualifies'] == true)
          .length;
      if (!hasSharedSystem &&
          rule['panel_complete'] == true &&
          rule['per_concept'] == true &&
          rule['outcome'] == 'approved' &&
          qualifying > 1) {
        return !finalized &&
                isChair &&
                workflow['can_save_recommendations'] == true
            ? const TeamWorkflowStatus(
                'team_concept_selection_required',
                'Choose team concept',
                WorkflowStatusTone.attention,
              )
            : const TeamWorkflowStatus(
                'team_concept_selection_pending',
                'Awaiting chair concept selection',
                WorkflowStatusTone.neutral,
              );
      }
    } else if (!finalized && canIssueVerdict) {
      return const TeamWorkflowStatus(
        'team_outcome_required',
        'Team outcome needed',
        WorkflowStatusTone.attention,
      );
    }
    return const TeamWorkflowStatus(
      'team_outcome_pending',
      'Team outcome pending',
      WorkflowStatusTone.neutral,
    );
  }

  TeamWorkflowStatus? get sharedDecisionStatus {
    final review = sharedReview;
    if (review == null) return null;
    final recorded = '${review['verdict'] ?? ''}';
    if (recorded == 'for_redefense') {
      return const TeamWorkflowStatus(
        'shared_redefense',
        'Shared re-defense required',
        WorkflowStatusTone.attention,
      );
    }
    if (recorded.isNotEmpty) {
      return const TeamWorkflowStatus(
        'shared_decision_recorded',
        'Shared system selected',
        WorkflowStatusTone.success,
      );
    }
    return !isCompleted &&
            workflowGrade?['status'] != 'published' &&
            review['can_decide'] == true
        ? const TeamWorkflowStatus(
            'shared_decision_required',
            'Shared decision needed',
            WorkflowStatusTone.attention,
          )
        : const TeamWorkflowStatus(
            'shared_decision_pending',
            'Shared decision pending',
            WorkflowStatusTone.neutral,
          );
  }

  bool get needsChairDecision =>
      !isCompleted &&
      (sharedDecisionStatus?.code == 'shared_decision_required' ||
          const {
            'next_attempt_decision_required',
            'team_concept_selection_required',
            'team_outcome_required',
            'project_decision_required',
          }.contains(teamOutcomeStatus?.code));

  bool get hasConceptWorkflow => conceptWorkflow != null;
  bool get hasPitConceptDecision =>
      conceptWorkflow?['decision']?.toString().isNotEmpty ?? false;
  String? get pitConceptDecision => conceptWorkflow?['decision']?.toString();
  String? get pitSelectedTitle =>
      conceptWorkflow?['selected_title']?.toString();
  bool get canManagePitConceptDecision =>
      conceptWorkflow?['can_manage_decision'] == true;
  bool get canRecordPitConceptDecision =>
      conceptWorkflow?['can_record_decision'] == true;
  String get pitDecisionUnavailableReason =>
      conceptWorkflow?['decision_unavailable_reason']?.toString() ?? '';
  String get pitDecisionReviewToken =>
      conceptWorkflow?['decision_review_token']?.toString() ?? '';
  bool get panelWorkFinished {
    if (isReDemo) {
      return reDemoReviewed || (isCompleted && !canFinishReDemoReview);
    }
    if (hasSubmissionMismatch) return false;
    if (isCompleted) return true;
    if (needsChairDecision) return false;
    if (!isPosted) return false;
    if (usesConceptWorkspace && usesDefenseVerdict && isChair && !hasVerdict) {
      if (!usesAutomaticOutcomes ||
          (outcomeRule?['panel_complete'] == true &&
              outcomeRule?['outcome'] == 'approved' &&
              outcomeRule?['per_concept'] == true)) {
        return false;
      }
    }
    if (!usesDefenseVerdict &&
        isChair &&
        canManagePitConceptDecision &&
        !hasPitConceptDecision) {
      return false;
    }
    return true;
  }

  bool get gradingAvailable =>
      !isReDemo &&
      !isCompleted &&
      !isPosted &&
      !isLockedByDate &&
      scheduleStatus == 'scheduled' &&
      (serverGradingAvailable ?? true);
  bool get canIssueVerdict =>
      !isCompleted &&
      usesConceptWorkspace &&
      usesDefenseVerdict &&
      !usesAutomaticOutcomes &&
      isChair &&
      !isLockedByDate &&
      scheduleStatus == 'scheduled' &&
      (serverCanIssueVerdict ?? isPosted);

  /// A selection narrows final work without changing the underlying rubric.
  void retainDraftFrom(TeamData? previous) {
    if (isReDemo && previous?.scheduleId == scheduleId) {
      reDemoDraft = previous!.reDemoDraft;
      return;
    }
    final signature = draftContext.isEmpty ? evaluationContext : draftContext;
    final previousSignature = previous == null
        ? null
        : previous.draftContext.isEmpty
        ? previous.evaluationContext
        : previous.draftContext;
    if (!isPosted &&
        previous != null &&
        previous.scheduleId == scheduleId &&
        previous.teamId == teamId &&
        signature == previousSignature &&
        (previous.hasUnsavedChanges ||
            (previous.draftSavedAt != null && draftSavedAt == null))) {
      draftSubmissions = previous.draftSubmissions;
      draftSavedAt = previous.draftSavedAt;
      draftVersion = previous.draftVersion;
      hasUnsavedChanges = previous.hasUnsavedChanges;
    }
  }

  bool get hasDraft => draftSubmissions.any(
    (s) =>
        (s['criteria_scores'] as List? ?? []).isNotEmpty ||
        (s['section_scores'] as List? ?? []).isNotEmpty ||
        (s['remarks']?.toString().trim() ?? '').isNotEmpty,
  );
  String get evaluationStatus {
    if (isReDemo) {
      if (reDemoReviewed) return 'Reviewed';
      if (canFinishReDemoReview) return 'Ready to review';
      if (isCompleted) {
        return reDemo['verification_result'] == 'verified'
            ? 'Verified'
            : 'Needs work';
      }
      if (reDemo['uses_minutes'] == true &&
          !isLockedByDate &&
          reDemo['operation_state'] == 'normal') {
        return 'Awaiting recorded outcome';
      }
      return switch (reDemo['operation_state']) {
        'paused' => 'Interrupted',
        'postponed' => 'Postponed',
        'no_show' => 'No-show',
        _ => isLockedByDate ? 'Upcoming' : 'Awaiting verification',
      };
    }
    if (hasSubmissionMismatch) return 'Incomplete';
    if (isCompleted) return 'Completed';
    if (isPosted) return 'Submitted';
    if (isLockedByDate && scheduledDate != null) return 'Upcoming';
    if (!gradingAvailable) return 'Unavailable';
    return hasDraft ? 'Draft' : 'Ready to evaluate';
  }

  bool get hasVerdict => verdict != null && verdict!.isNotEmpty;
  bool get isApproved => verdict == 'approved';
  bool get isApprovedWithRevisions => verdict == 'approved_with_revisions';
  bool get isForRedefense => verdict == 'for_redefense';

  bool get hasValidScope => scope == 'capstone' || scope == 'pit';
  String get scopeLabel {
    if (scope == 'capstone') return 'Capstone';
    if (scope == 'pit') return 'PIT';
    return 'Scope missing';
  }

  String get targetType => panelRubric?['target_type']?.toString() ?? 'team';
  bool get isIndividualTarget => targetType == 'individual';

  /// Counts valid answers for the configured target, including deliberate zero.
  /// Team criteria are counted once; individual criteria once per member.
  EvaluationProgress progressFor(
    String? studentId, {
    String? conceptKey,
    List<Map<String, dynamic>>? answers,
  }) {
    final definitions = (panelRubric?['criteria'] as List? ?? [])
        .whereType<Map>()
        .where((criterion) {
          final target = targetType == 'both'
              ? criterion['target_type']?.toString() ?? 'team'
              : targetType;
          return target == (studentId == null ? 'team' : 'individual');
        })
        .toList();
    if (assessmentConcepts.isNotEmpty && conceptKey == null) {
      final results = assessmentConcepts.map(
        (c) => progressFor(
          studentId,
          conceptKey: c['key'].toString(),
          answers: answers,
        ),
      );
      return EvaluationProgress(
        results.fold(0, (n, r) => n + r.entered),
        results.fold(0, (n, r) => n + r.required),
      );
    }
    answers ??= isPosted
        ? submittedSubmissions
        : [...draftSubmissions, ...submittedSubmissions];
    final scores = <String, num>{};
    final sectionScores = <String, double>{};
    for (final submission in answers) {
      if (submission['student_id']?.toString() != studentId) continue;
      if (conceptKey != null && submission['concept_key'] != conceptKey) {
        continue;
      }
      for (final item
          in (submission['criteria_scores'] as List? ?? []).whereType<Map>()) {
        final score = item['score'];
        if (score is num) scores[item['criterion_id'].toString()] = score;
      }
      for (final item
          in (submission['section_scores'] as List? ?? []).whereType<Map>()) {
        final score = double.tryParse(item['score'].toString());
        if (score != null) {
          sectionScores[item['section_key'].toString()] = score;
        }
      }
    }
    final sections = (panelRubric?['scoring_sections'] as List? ?? [])
        .whereType<Map>()
        .where(
          (s) =>
              s['target_type'] == (studentId == null ? 'team' : 'individual'),
        )
        .toList();
    if (sections.isNotEmpty) {
      final covered = <String>{};
      var entered = 0;
      for (final section in sections) {
        final ids = (section['criterion_ids'] as List)
            .map((id) => id.toString())
            .toSet();
        covered.addAll(ids);
        final score = sectionScores[section['section_key']];
        final maximum = double.parse(section['max_score'].toString());
        final validOverall =
            score != null && score.isFinite && score >= 0 && score <= maximum;
        final sectionCriteria = definitions
            .where((c) => ids.contains(c['id'].toString()))
            .toList();
        final completeCriteria =
            sectionCriteria.isNotEmpty &&
            sectionCriteria.every((c) {
              final mark = scores[c['id'].toString()];
              return mark != null &&
                  mark.isFinite &&
                  mark >= 0 &&
                  mark <= (c['max_score'] as num);
            });
        if (validOverall || completeCriteria) entered++;
      }
      final remaining = definitions
          .where((c) => !covered.contains(c['id'].toString()))
          .toList();
      entered += remaining.where((c) {
        final score = scores[c['id'].toString()];
        return score != null &&
            score.isFinite &&
            score >= 0 &&
            score <= (c['max_score'] as num);
      }).length;
      return EvaluationProgress(entered, sections.length + remaining.length);
    }
    final entered = definitions.where((criterion) {
      final score = scores[criterion['id'].toString()];
      final maximum = criterion['max_score'] as num? ?? 10;
      return score != null && score.isFinite && score >= 0 && score <= maximum;
    }).length;
    return EvaluationProgress(entered, definitions.length);
  }

  EvaluationProgress get evaluationProgress => _evaluationProgress();

  EvaluationProgress _evaluationProgress([
    List<Map<String, dynamic>>? answers,
  ]) {
    final team = progressFor(null, answers: answers);
    final individuals = targetType == 'team'
        ? <EvaluationProgress>[]
        : memberDetails.map(
            (member) => progressFor(member.id, answers: answers),
          );
    return EvaluationProgress(
      team.entered +
          individuals.fold(0, (sum, progress) => sum + progress.entered),
      team.required +
          individuals.fold(0, (sum, progress) => sum + progress.required),
    );
  }

  bool submissionIsComplete(List<Map<String, dynamic>> submissions) =>
      (targetType == 'team' || memberDetails.isNotEmpty) &&
      _evaluationProgress(submissions).complete;

  /// A submitted flag cannot hide members missing from the persisted payload.
  void reconcileServerSubmission() {
    if (isPosted &&
        panelRubric != null &&
        !submissionIsComplete(submittedSubmissions)) {
      isPosted = false;
      hasSubmissionMismatch = true;
    }
  }

  EvaluationProgress progressForConcept(String key) {
    final team = progressFor(null, conceptKey: key);
    final individuals = targetType == 'team'
        ? <EvaluationProgress>[]
        : memberDetails.map(
            (member) => progressFor(member.id, conceptKey: key),
          );
    return EvaluationProgress(
      team.entered + individuals.fold(0, (n, p) => n + p.entered),
      team.required + individuals.fold(0, (n, p) => n + p.required),
    );
  }

  String get displayStage {
    if (stageName.isNotEmpty && stageName != 'No stage') return stageName;
    if (defenseDate.contains(' - ')) {
      final part = defenseDate.split(' - ').first.trim();
      if (part.isNotEmpty && part != 'No stage') return part;
    }
    return isCapstone ? 'Capstone Defense' : 'PIT Presentation';
  }

  String get displaySupervisorLabel => isCapstone ? 'Adviser' : 'Instructor';

  String get displayInstructor => instructorName.isNotEmpty
      ? instructorName
      : (adviserName.isNotEmpty ? adviserName : 'No instructor assigned');

  String get displaySupervisor =>
      isCapstone ? displayAdviser : displayInstructor;

  String get displayAdviser =>
      adviserName.isNotEmpty ? adviserName : 'No adviser assigned';

  String get displayLeader {
    if (leaderName.isNotEmpty) return leaderName;
    final leader = memberDetails.where((m) => m.isLeader).firstOrNull;
    if (leader != null) return leader.name;
    return members.isNotEmpty ? members.first : 'Leader TBD';
  }

  String get displayEvent {
    if (isReDemo) return 'Re-demo';
    if (eventName.isNotEmpty) return eventName;
    return isCapstone ? 'Capstone Defense Session' : 'PIT Project Expo';
  }

  String get displayRoom {
    if (room.isNotEmpty) return room;
    return 'Room TBD';
  }

  String get formattedTime {
    if (startTime.isNotEmpty) {
      final parts = startTime.split(':');
      if (parts.length >= 2) {
        final hour = int.tryParse(parts[0]);
        final min = parts[1];
        if (hour != null) {
          final isPm = hour >= 12;
          final h12 = hour % 12 == 0 ? 12 : hour % 12;
          return '$h12:$min ${isPm ? 'PM' : 'AM'}';
        }
      }
      return startTime;
    }
    if (defenseDate.isNotEmpty) {
      final match = RegExp(r'(\d{1,2}:\d{2})').firstMatch(defenseDate);
      if (match != null) {
        final timeStr = match.group(1)!;
        final parts = timeStr.split(':');
        final hour = int.tryParse(parts[0]);
        if (hour != null) {
          final isPm = hour >= 12;
          final h12 = hour % 12 == 0 ? 12 : hour % 12;
          return '$h12:${parts[1]} ${isPm ? 'PM' : 'AM'}';
        }
        return timeStr;
      }
    }
    return '--:--';
  }
}

/// Compare a request with its server acknowledgement independently of JSON key
/// order, optional empty fields, and integer versus decimal score encoding.
String evaluationSnapshot(List<Map<String, dynamic>> submissions) {
  final rows =
      submissions.map((row) {
        final criteria =
            (row['criteria_scores'] as List? ?? [])
                .whereType<Map>()
                .map(
                  (score) => <String, dynamic>{
                    'criterion_id': score['criterion_id'].toString(),
                    'score': double.tryParse(score['score'].toString()),
                  },
                )
                .toList()
              ..sort(
                (a, b) => a['criterion_id'].toString().compareTo(
                  b['criterion_id'].toString(),
                ),
              );
        final sections =
            (row['section_scores'] as List? ?? [])
                .whereType<Map>()
                .map(
                  (score) => <String, dynamic>{
                    'section_key': score['section_key'].toString(),
                    'score': double.tryParse(score['score'].toString()),
                  },
                )
                .toList()
              ..sort(
                (a, b) => a['section_key'].toString().compareTo(
                  b['section_key'].toString(),
                ),
              );
        return <String, dynamic>{
          'student_id': row['student_id']?.toString(),
          'concept_key': row['concept_key'] ?? '',
          'criteria_scores': criteria,
          'section_scores': sections,
          'remarks': row['remarks'] ?? '',
        };
      }).toList()..sort(
        (a, b) => '${a['concept_key']}:${a['student_id']}'.compareTo(
          '${b['concept_key']}:${b['student_id']}',
        ),
      );
  return jsonEncode(rows);
}

class SectionScore {
  SectionScore(this.key, this.name, this.maximum, this.weight);
  final String key, name;
  final double maximum, weight;
  double? score;
  bool usingOverall = false;
  bool get isScored =>
      score != null && score!.isFinite && score! >= 0 && score! <= maximum;
}

bool criterionCovered(Criterion criterion) =>
    criterion.sectionScore?.usingOverall == true
    ? criterion.sectionScore!.isScored
    : criterion.isScored;

List<RubricScore> criterionScoreRows(List<Criterion> criteria) => [
  for (final c in criteria.where((c) => c.sectionScore?.usingOverall != true))
    RubricScore(c.score ?? 0, c.maxScore, c.weight),
  for (final s
      in criteria
          .map((c) => c.sectionScore)
          .whereType<SectionScore>()
          .toSet()
          .where((s) => s.usingOverall))
    RubricScore(s.score ?? 0, s.maximum, s.weight),
];

EvaluationProgress criteriaProgress(List<Criterion> criteria) {
  final sections = criteria
      .map((c) => c.sectionScore)
      .whereType<SectionScore>()
      .toSet();
  final unsectioned = criteria.where((c) => c.sectionScore == null).toList();
  final entered = sections
      .where(
        (s) => s.usingOverall
            ? s.isScored
            : criteria
                  .where((c) => identical(c.sectionScore, s))
                  .every((c) => c.isScored),
      )
      .length;
  return EvaluationProgress(
    entered + unsectioned.where((c) => c.isScored).length,
    sections.length + unsectioned.length,
  );
}

class Criterion {
  final int? id;
  final String section;
  final String name;
  final double maxScore;
  final double? weight;
  final String description;
  double? score;
  SectionScore? sectionScore;
  Criterion(
    this.name,
    this.maxScore, {
    this.id,
    this.section = '',
    this.score,
    this.description = '',
    this.weight,
  });
  bool get isScored =>
      score != null && score!.isFinite && score! >= 0 && score! <= maxScore;
}

class EvaluationProgress {
  const EvaluationProgress(this.entered, this.required);
  final int entered, required;
  bool get complete => required > 0 && entered == required;
  String get label => '$entered/$required scored';
}

class Award {
  final String category, team, project;
  final IconData icon;
  final Color color;
  Award(this.category, this.icon, this.color, this.team, this.project);
}

/// Scores submitted by one panelist for one team.
class PanelistScore {
  final String panelistName;
  final Map<String, double> criteriaScores; // criterion name → score
  final bool isPosted;

  const PanelistScore({
    required this.panelistName,
    required this.criteriaScores,
    this.isPosted = true,
  });

  double get total => criteriaScores.values.fold(0, (s, v) => s + v);
}

/// Mock overall results for a team across 4 panelists.
class TeamOverallResult {
  final String teamName;
  final String project;
  final List<PanelistScore> panelistScores;
  final double maxScore;

  const TeamOverallResult({
    required this.teamName,
    required this.project,
    required this.panelistScores,
    required this.maxScore,
  });

  double get average => panelistScores.isEmpty
      ? 0
      : panelistScores.map((p) => p.total).reduce((a, b) => a + b) /
            panelistScores.length;

  double get averagePct => average / maxScore * 100;
}
