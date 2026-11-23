import 'dart:async';
import 'package:defensys/utils/rubric_scoring.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:defensys/widgets/repository/concept_workspace.dart';
import 'package:defensys/widgets/repository/section_concept_workspace.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'panelist_models.dart';
import '../../../models/defense_workflow_labels.dart';
import '../../web/admin/grade_center/defense_workflow_panel.dart';
import '../../../utils/universal_file_viewer.dart';
import '../../../config/api_config.dart';
import '../../../services/auth_provider.dart';
import '../../../services/authenticated_client.dart';
import '../../../services/authz_errors.dart';
import '../../../services/session_expired.dart';
import '../../../theme/defensys_tokens.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../toasts/feedback_toast.dart';
import '../../../widgets/tactile_button.dart';
import '../../../widgets/shadcn/defensys_shadcn_scope.dart';
import '../../../widgets/grading/automatic_assessment_panel.dart';
import 'widgets/evaluation_score_input.dart';
import 'widgets/evaluation_review_screen.dart';
import 'widgets/evaluation_navigation.dart';
import 'widgets/team_grade_chooser.dart';
import 'widgets/defense_team_summary.dart';
import '../../../widgets/defense/re_demo_session.dart';
import 'widgets/re_demo_review_card.dart';
import 'widgets/defense_materials_card.dart';
import 'widgets/grading_workspace_navigation.dart';
import 'widgets/shared_system_assessment_review.dart';

class GradeSheetTab extends ConsumerStatefulWidget {
  final List<TeamData> teams;
  final int selectedTeamIndex;
  final void Function(int) onTeamChanged;
  final VoidCallback? onGradesSubmitted;
  final VoidCallback? onEvaluationChanged;
  final VoidCallback? onReturnToAssignments;
  final Future<void> Function()? onRefresh;
  final String emptyMessage;
  final bool stageScoped;

  const GradeSheetTab({
    super.key,
    required this.teams,
    required this.selectedTeamIndex,
    required this.onTeamChanged,
    this.onGradesSubmitted,
    this.onEvaluationChanged,
    this.onReturnToAssignments,
    this.onRefresh,
    this.emptyMessage = 'No teams available',
    this.stageScoped = false,
  });

  @override
  ConsumerState<GradeSheetTab> createState() => GradeSheetTabState();
}

class GradeSheetTabState extends ConsumerState<GradeSheetTab> {
  static const draftRequestTimeout = Duration(seconds: 20);
  static const submissionRequestTimeout = Duration(seconds: 30);
  static const _statusRequestTimeout = Duration(seconds: 10);
  final _draftAttempts = <String, Set<String>>{};
  List<Criterion> _criteria = [];
  TeamData? _lastTeam;
  int _formGeneration = 0;
  bool _isSavingDraft = false;
  bool _isSubmittingGrades = false;
  bool _isReviewingGrades = false;
  bool _isChoosingTeam = false;
  bool _isNavigatingEvaluation = false;
  bool _showIndividualCriteria = false;
  String? _verifiedTeamIdentity;
  String? _draftSaveError;
  String? _submissionError;
  Timer? _autoSaveTimer;
  Future<bool>? _draftSaveFuture;
  final _scrollController = ScrollController();
  final _outcomeScrollController = ScrollController();
  final _sharedScrollController = ScrollController();
  GradingWorkspaceView _workspaceView = GradingWorkspaceView.evaluation;
  final _footerActions = ShadPopoverController();
  final _evaluationKey = GlobalKey();
  final _criterionKeys = <Criterion, GlobalKey>{};
  final _scoreInputKeys = <Criterion, GlobalKey<EvaluationScoreInputState>>{};
  final _sectionInputKeys =
      <SectionScore, GlobalKey<EvaluationScoreInputState>>{};

  Future<bool> _commitSectionInputs() async {
    for (final key in _sectionInputKeys.values.toList()) {
      if (key.currentState != null && !await key.currentState!.commit()) {
        return false;
      }
    }
    return mounted;
  }

  Future<bool> _replaceSectionScore(
    SectionScore section,
    List<Criterion> criteria,
    double? value, {
    bool byCriteria = false,
  }) async {
    if (!mounted || _lastTeam?.gradingAvailable != true) return false;
    final team = _lastTeam!;
    final identity = _identity(team);
    final generation = _formGeneration;
    final hasCriteria = criteria.any(
      (c) =>
          c.score != null ||
          _scoreInputKeys[c]?.currentState?.hasEnteredText == true,
    );
    if (value == null && !section.usingOverall && !byCriteria) {
      _sectionInputKeys[section]?.currentState?.restoreValue();
      return true;
    }
    final deleting = byCriteria
        ? section.score != null
        : !section.usingOverall && hasCriteria;
    if (deleting) {
      final student =
          _showingStudents && _selectedStudentIndex < team.memberDetails.length
          ? ' for ${team.memberDetails[_selectedStudentIndex].name}'
          : '';
      final score = formatEvaluationScore(byCriteria ? section.score! : value!);
      final maximum = formatEvaluationScore(section.maximum);
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => DefensysShadcnScope(
          child: ShadDialog(
            title: Text(
              byCriteria ? 'Score by criteria?' : 'Use overall section score?',
            ),
            description: Text(
              byCriteria
                  ? 'This will clear the overall score of $score/$maximum for ${section.name}$student. Enter a score for each criterion to complete this section.'
                  : 'This will clear the criterion scores you entered for ${section.name}$student and use $score/$maximum as the section score.',
            ),
            actions: [
              ShadButton.outline(
                autofocus: true,
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(
                  byCriteria ? 'Keep overall score' : 'Keep criterion scores',
                ),
              ),
              ShadButton(
                backgroundColor: DefensysTokens.maroonOf(context),
                foregroundColor: Colors.white,
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(
                  byCriteria ? 'Score by criteria' : 'Use overall score',
                ),
              ),
            ],
          ),
        ),
      );
      if (accepted != true) {
        if (mounted) _scheduleAutoSave(team);
        return false;
      }
    }
    if (!mounted ||
        _lastTeam == null ||
        _identity(_lastTeam!) != identity ||
        generation != _formGeneration) {
      return false;
    }
    setState(() {
      for (final criterion in criteria) {
        criterion.score = null;
        _scoreInputKeys.remove(criterion);
      }
      section.usingOverall = !byCriteria;
      section.score = byCriteria ? null : value;
    });
    _rememberDraft();
    return true;
  }

  final Map<String, List<Criterion>> _studentCriteria = {};
  final Map<String, TextEditingController> _studentRemarksControllers = {};
  TextEditingController _teamRemarksController = TextEditingController();
  TextEditingController _verdictRemarksController = TextEditingController();
  TextEditingController _pitDecisionRemarksController = TextEditingController();
  String? _selectedVerdict;
  String? _activeConceptKey;
  String? _conceptOwner;
  DateTime? _revisionDeadline;
  bool _redefenseVerificationRequired = false;
  List<Map<String, dynamic>> _conceptDecisions = [];
  int? _sectionProjectId;
  bool _isSubmittingVerdict = false;
  bool _isSubmittingPitDecision = false;
  int _selectedStudentIndex = 0;
  bool get _hasStudentCriteria =>
      _studentCriteria.values.any((cs) => cs.isNotEmpty);
  bool get _showingStudents =>
      _hasStudentCriteria && (_showIndividualCriteria || _criteria.isEmpty);
  String _identity(TeamData team) => json.encode([
    team.scheduleId,
    team.teamId,
    team.evaluationContext.isNotEmpty
        ? team.evaluationContext
        : team.panelRubric,
  ]);

  bool _isVerified(TeamData team) => _verifiedTeamIdentity == _identity(team);

  @override
  void initState() {
    super.initState();
    _syncRubricForCurrentTeam();
  }

  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    _scrollController.dispose();
    _outcomeScrollController.dispose();
    _sharedScrollController.dispose();
    _footerActions.dispose();
    for (var controller in _studentRemarksControllers.values) {
      controller.dispose();
    }
    _teamRemarksController.dispose();
    _verdictRemarksController.dispose();
    _pitDecisionRemarksController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(GradeSheetTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedTeamIndex != widget.selectedTeamIndex ||
        oldWidget.teams != widget.teams) {
      _syncRubricForCurrentTeam();
    }
  }

  List<Criterion> _parseCriteriaFromRubricMap(
    Map<String, dynamic> rubric, {
    String? filterTargetType,
  }) {
    final list = rubric['criteria'] as List? ?? [];
    final sections = <String, SectionScore>{};
    for (final definition
        in (rubric['scoring_sections'] as List? ?? []).whereType<Map>()) {
      final section = SectionScore(
        definition['section_key'].toString(),
        definition['name'].toString(),
        rubricWeight(definition['max_score'])!,
        rubricWeight(definition['weight'])!,
      );
      for (final id in definition['criterion_ids'] as List) {
        sections[id.toString()] = section;
      }
    }
    return list
        .where((c) {
          if (filterTargetType == null) return true;
          final t = c['target_type']?.toString() ?? 'team';
          return t == filterTargetType;
        })
        .map((c) {
          final criterion = Criterion(
            (c['name'] ?? 'Criterion').toString(),
            ((c['max_score'] as num?) ?? 10).toDouble(),
            id: int.tryParse(c['id']?.toString() ?? ''),
            section: (c['section'] ?? '').toString(),
            weight: rubricWeight(c['weight']),
            description: (c['description'] ?? '').toString(),
          );
          criterion.sectionScore = sections[c['id'].toString()];
          return criterion;
        })
        .toList();
  }

  void _syncRubricForCurrentTeam() {
    if (widget.teams.isEmpty) {
      return;
    }

    final team = widget.teams[widget.selectedTeamIndex];

    if (!identical(_lastTeam, team)) {
      final retainTarget =
          _lastTeam != null && _conceptOwner == _identity(team);
      final selectedMemberId =
          retainTarget &&
              _selectedStudentIndex < _lastTeam!.memberDetails.length
          ? _lastTeam!.memberDetails[_selectedStudentIndex].id
          : null;
      _autoSaveTimer?.cancel();
      _lastTeam = team;
      if (_conceptOwner != _identity(team) ||
          !team.usesConceptWorkspace ||
          (_workspaceView == GradingWorkspaceView.outcome &&
              !team.showsOutcomeWorkspace) ||
          (_workspaceView == GradingWorkspaceView.sharedSystems &&
              !team.usesSharedConceptWorkspace)) {
        _workspaceView = GradingWorkspaceView.evaluation;
      }
      if (team.assessmentConcepts.isNotEmpty &&
          (_conceptOwner != _identity(team) ||
              !team.assessmentConcepts.any(
                (c) => c['key'] == _activeConceptKey,
              ))) {
        _activeConceptKey = team.assessmentConcepts.first['key'].toString();
      }
      _conceptOwner = _identity(team);
      _formGeneration++;
      final refreshedMemberIndex = team.memberDetails.indexWhere(
        (member) => member.id == selectedMemberId,
      );
      _selectedStudentIndex = refreshedMemberIndex < 0
          ? 0
          : refreshedMemberIndex;
      _draftSaveError = null;
      _submissionError = null;
      if (!retainTarget) _showIndividualCriteria = team.isIndividualTarget;

      _criteria = [];
      _criterionKeys.clear();
      _scoreInputKeys.clear();
      _sectionInputKeys.clear();
      _studentCriteria.clear();
      for (var controller in _studentRemarksControllers.values) {
        controller.dispose();
      }
      _studentRemarksControllers.clear();
      _teamRemarksController.dispose();
      _teamRemarksController = TextEditingController();
      _verdictRemarksController.dispose();
      _verdictRemarksController = TextEditingController(
        text: team.verdictRemarks ?? '',
      );
      _selectedVerdict = team.hasVerdict
          ? team.verdict
          : const [
              'approved',
              'for_redefense',
            ].contains(team.outcomeRule?['outcome'])
          ? team.outcomeRule!['outcome'] as String
          : null;
      _redefenseVerificationRequired =
          team.outcomeRule == null && team.redefenseVerificationRequired;
      final conceptWorkflow =
          (team.workflowGrade?['workflow'] as Map? ?? {})['concept_workflow']
              as Map?;
      _sectionProjectId = conceptWorkflow?['section_project_id'] as int?;
      _conceptDecisions =
          ((conceptWorkflow?['hearing_concepts'] ??
                          conceptWorkflow?['concepts'])
                      as List? ??
                  [])
              .whereType<Map>()
              .map((c) => Map<String, dynamic>.from(c))
              .toList();
      _pitDecisionRemarksController.dispose();
      _pitDecisionRemarksController = TextEditingController(
        text: conceptWorkflow?['decision_remarks']?.toString() ?? '',
      );
      _revisionDeadline = team.revisionDeadline != null
          ? DateTime.tryParse(team.revisionDeadline!)
          : null;

      final embedded = team.panelRubric;
      if (embedded != null) {
        if (team.targetType == 'both') {
          _criteria = _parseCriteriaFromRubricMap(
            embedded,
            filterTargetType: 'team',
          );
          for (var member in team.memberDetails) {
            _studentCriteria[member.id] = _parseCriteriaFromRubricMap(
              embedded,
              filterTargetType: 'individual',
            );
            _studentRemarksControllers[member.id] = TextEditingController();
          }
        } else if (team.isIndividualTarget) {
          for (var member in team.memberDetails) {
            _studentCriteria[member.id] = _parseCriteriaFromRubricMap(embedded);
            _studentRemarksControllers[member.id] = TextEditingController();
          }
        } else {
          _criteria = _parseCriteriaFromRubricMap(embedded);
        }
      } else {
        _criteria = [];
      }

      _hydrateSubmissions([
        ...team.draftSubmissions,
        ...team.submittedSubmissions,
      ]);
      if (_criteria.isEmpty &&
          _studentCriteria.values.any((criteria) => criteria.isNotEmpty)) {
        _showIndividualCriteria = true;
      }
      if (team.hasUnsavedChanges) _scheduleAutoSave(team);
    }
  }

  void _hydrateSubmissions(List<Map<String, dynamic>> submissions) {
    for (final sub in submissions) {
      if (_lastTeam?.assessmentConcepts.isNotEmpty == true &&
          sub['concept_key'] != _activeConceptKey) {
        continue;
      }
      final rawStudentId = sub['student_id']?.toString();
      final remarks = (sub['remarks'] ?? '').toString();
      final scoresList = sub['criteria_scores'] as List? ?? [];
      final sectionValues = {
        for (final s in (sub['section_scores'] as List? ?? []).whereType<Map>())
          s['section_key'].toString(): rubricWeight(s['score']),
      };
      final targetCriteria =
          rawStudentId == null || rawStudentId == 'null' || rawStudentId.isEmpty
          ? _criteria
          : _studentCriteria[rawStudentId] ?? <Criterion>[];
      for (final section
          in targetCriteria
              .map((c) => c.sectionScore)
              .whereType<SectionScore>()
              .toSet()) {
        if (sectionValues.containsKey(section.key)) {
          section.usingOverall = true;
          section.score = sectionValues[section.key];
        }
      }
      final scoreMap = <int, double>{};
      for (final s in scoresList) {
        if (s is Map) {
          final cId = int.tryParse(s['criterion_id']?.toString() ?? '');
          final scoreVal = (s['score'] as num?)?.toDouble();
          if (cId != null && scoreVal != null) {
            scoreMap[cId] = scoreVal;
          }
        }
      }

      if (rawStudentId == null ||
          rawStudentId == 'null' ||
          rawStudentId.isEmpty) {
        _teamRemarksController.text = remarks;
        for (var c in _criteria) {
          if (c.id != null && scoreMap.containsKey(c.id)) {
            c.score = scoreMap[c.id]!;
          }
        }
      } else {
        if (_studentRemarksControllers.containsKey(rawStudentId)) {
          _studentRemarksControllers[rawStudentId]!.text = remarks;
        }
        final memberCriteria = _studentCriteria[rawStudentId] ?? [];
        for (var c in memberCriteria) {
          if (c.id != null && scoreMap.containsKey(c.id)) {
            c.score = scoreMap[c.id]!;
          }
        }
      }
    }
  }

  String? _panelRubricName(TeamData team) {
    return team.panelRubric?['name']?.toString();
  }

  List<Criterion> _requiredCriteria(TeamData team) => [
    ..._criteria,
    if (team.targetType != 'team')
      for (final member in team.memberDetails) ...?_studentCriteria[member.id],
  ];

  bool _isComplete(TeamData team) {
    if (team.targetType != 'team' && team.memberDetails.isEmpty) return false;
    if (team.assessmentConcepts.isNotEmpty) {
      return team.evaluationProgress.complete;
    }
    final criteria = _requiredCriteria(team);
    return criteria.isNotEmpty && criteria.every(criterionCovered);
  }

  double _panelSubmissionPercentage(List<Criterion> criteria) {
    return rubricPercentage([
          ...criteria
              .where((c) => c.sectionScore?.usingOverall != true)
              .map(
                (criterion) => RubricScore(
                  criterion.score ?? 0,
                  criterion.maxScore,
                  criterion.weight,
                ),
              ),
          ...criteria
              .map((c) => c.sectionScore)
              .whereType<SectionScore>()
              .toSet()
              .where((s) => s.usingOverall)
              .map((s) => RubricScore(s.score ?? 0, s.maximum, s.weight)),
        ]) ??
        0;
  }

  List<Map<String, dynamic>> _evaluationSubmissions(TeamData team) {
    List<Map<String, dynamic>> scores(List<Criterion> criteria) => [
      for (final c in criteria)
        if (c.sectionScore?.usingOverall != true && c.isScored)
          {'criterion_id': c.id, 'score': c.score},
    ];
    List<Map<String, dynamic>> sections(List<Criterion> criteria) => [
      for (final s
          in criteria
              .map((c) => c.sectionScore)
              .whereType<SectionScore>()
              .toSet())
        if (s.usingOverall && s.isScored)
          {'section_key': s.key, 'score': s.score},
    ];
    return [
      if (team.assessmentConcepts.isNotEmpty)
        ...(team.isPosted ? team.submittedSubmissions : team.draftSubmissions)
            .where((s) => s['concept_key'] != _activeConceptKey),
      if (_criteria.isNotEmpty)
        {
          'student_id': null,
          if (team.assessmentConcepts.isNotEmpty)
            'concept_key': _activeConceptKey,
          'criteria_scores': scores(_criteria),
          'section_scores': sections(_criteria),
          'remarks': _teamRemarksController.text,
        },
      if (team.targetType != 'team')
        for (final member in team.memberDetails)
          if ((_studentCriteria[member.id] ?? []).isNotEmpty)
            {
              'student_id': int.tryParse(member.id) ?? member.id,
              if (team.assessmentConcepts.isNotEmpty)
                'concept_key': _activeConceptKey,
              'criteria_scores': scores(_studentCriteria[member.id]!),
              'section_scores': sections(_studentCriteria[member.id]!),
              'remarks': _studentRemarksControllers[member.id]?.text ?? '',
            },
    ];
  }

  void _rememberDraft() {
    final team = _lastTeam;
    if (team == null || !team.gradingAvailable) return;
    team.draftSubmissions = _evaluationSubmissions(team);
    team.hasUnsavedChanges = true;
    _draftSaveError = null;
    _submissionError = null;
    _scheduleAutoSave(team);
    widget.onEvaluationChanged?.call();
  }

  void _scheduleAutoSave(TeamData team) {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted &&
          team.hasUnsavedChanges &&
          !_isSubmittingGrades &&
          !_hasInvalidScores) {
        unawaited(_saveDraft(team));
      }
    });
  }

  TeamData _liveTeam(TeamData original) =>
      widget.teams
          .where((team) => _identity(team) == _identity(original))
          .firstOrNull ??
      original;

  /// Used by both the chooser and dashboard navigation. A failed save keeps the
  /// current sheet open; edits made during an in-flight save require another ACK.
  bool get hasPendingChanges =>
      _draftSaveFuture != null ||
      _lastTeam?.hasUnsavedChanges == true ||
      _sectionInputKeys.values.any(
        (key) => key.currentState?.hasPendingEdit == true,
      );

  bool get _hasInvalidScores =>
      _scoreInputKeys.values.any(
        (key) => key.currentState?.hasInvalidValue == true,
      ) ||
      _sectionInputKeys.values.any(
        (key) =>
            key.currentState?.hasInvalidValue == true ||
            key.currentState?.hasPendingEdit == true,
      );

  bool _validateScoreInputs() {
    for (final key in _sectionInputKeys.values) {
      if (key.currentState?.validate(requestFocus: true) == false) return false;
    }
    for (final key in _scoreInputKeys.values) {
      if (key.currentState?.validate(requestFocus: true) == false) return false;
    }
    return true;
  }

  Future<bool> savePendingChanges() async {
    _footerActions.hide();
    final original = _lastTeam;
    final generation = _formGeneration;
    if (!await _commitSectionInputs()) return false;
    if (!_validateScoreInputs()) return false;
    if (original != _lastTeam || generation != _formGeneration) return false;
    _autoSaveTimer?.cancel();
    if (_isSubmittingGrades || _isSubmittingVerdict) return false;
    if (original == null) return true;
    if (_draftSaveFuture != null && !await _draftSaveFuture!) return false;
    while (mounted && _liveTeam(original).hasUnsavedChanges) {
      if (!await _saveDraft(_liveTeam(original))) return false;
    }
    return mounted;
  }

  Future<bool> _saveDraft(TeamData team, {bool feedback = false}) async {
    if (!_validateScoreInputs()) return false;
    if (_draftSaveFuture != null) return _draftSaveFuture!;
    if (!team.gradingAvailable || _isSubmittingGrades) {
      return !team.hasUnsavedChanges;
    }
    if (!team.hasDraft && !team.hasUnsavedChanges) return true;
    // Snapshot the draft owned by this schedule, not the currently displayed form.
    final submissions = _submissionRows(
      json.decode(json.encode(team.draftSubmissions)),
    );
    final snapshot = evaluationSnapshot(submissions);
    setState(() {
      _isSavingDraft = true;
      _draftSaveError = null;
    });
    final future = _persistDraft(team, submissions, snapshot, feedback);
    _draftSaveFuture = future;
    return future;
  }

  Future<bool> _persistDraft(
    TeamData team,
    List<Map<String, dynamic>> submissions,
    String snapshot,
    bool feedback,
  ) async {
    bool saved = false;
    String? error;
    try {
      final isGuest = ref.read(authProvider).user?['role'] == 'guest_panelist';
      final path = isGuest ? 'guest-grade-draft/' : 'grade-draft/';
      final attempts = _draftAttempts.putIfAbsent(_identity(team), () => {});
      attempts.add(snapshot);
      for (var retry = 0; retry < 2; retry++) {
        final response = await ref
            .read(authenticatedHttpClientProvider)
            .post(
              Uri.parse('${ApiConfig.defenseSchedulesUrl}/$path'),
              body: json.encode({
                'schedule_id': team.scheduleId,
                'evaluation_context': team.evaluationContext,
                'draft_version': _liveTeam(team).draftVersion ?? '',
                'section_scoring_version': 1,
                'submissions': submissions,
              }),
            )
            .timeout(draftRequestTimeout);
        if (!mounted) return false;
        final data = json.decode(response.body) as Map;
        final draft = data['draft'] as Map?;
        if (response.statusCode == 409 &&
            draft != null &&
            draft['version'] is String) {
          final serverSnapshot = evaluationSnapshot(
            _submissionRows(draft['submissions']),
          );
          if (attempts.contains(serverSnapshot)) {
            // Recover our own lost acknowledgement, never overwrite another
            // tab's different work with a refreshed version token.
            _liveTeam(team).draftVersion = draft['version'] as String;
            if (serverSnapshot != snapshot) continue;
          } else {
            error = data['detail']?.toString();
            break;
          }
        } else if (response.statusCode != 200) {
          error = friendlyHttpErrorMessage(response.statusCode, response.body);
          break;
        }
        if (draft == null ||
            (draft['submissions'] != null &&
                evaluationSnapshot(_submissionRows(draft['submissions'])) !=
                    snapshot)) {
          error =
              'The saved draft could not be verified. Your changes are still here.';
          break;
        }
        final current = _liveTeam(team);
        if (!current.isPosted) {
          setState(() {
            current.draftSavedAt = draft['saved_at']?.toString();
            current.draftVersion = draft['version']?.toString();
            current.hasUnsavedChanges =
                evaluationSnapshot(current.draftSubmissions) != snapshot;
          });
        }
        saved = true;
        _draftAttempts.remove(_identity(team));
        widget.onEvaluationChanged?.call();
        if (feedback) {
          showSuccessToast(context, 'Draft saved. You can continue later.');
        }
        break;
      }
      error ??= saved
          ? null
          : 'Draft changed while saving. Your changes are still here. Retry save.';
    } on TimeoutException {
      error = 'Saving timed out. Your changes are still here. Retry save.';
    } on SessionExpiredException {
      error = 'Sign in again to save your draft. Your changes are still here.';
    } catch (_) {
      error = 'Draft could not be saved. Your changes are still here.';
    } finally {
      _draftSaveFuture = null;
      if (mounted) {
        setState(() {
          _isSavingDraft = false;
          if (_lastTeam != null && _identity(_lastTeam!) == _identity(team)) {
            _draftSaveError = error;
          }
        });
        if (saved && _liveTeam(team).hasUnsavedChanges) {
          _scheduleAutoSave(_liveTeam(team));
        }
      }
    }
    return saved;
  }

  List<Map<String, dynamic>> _submissionRows(dynamic value) =>
      (value as List? ?? [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();

  Future<Map<String, dynamic>> _readEvaluationState(TeamData team) async {
    final guest = ref.read(authProvider).user?['role'] == 'guest_panelist';
    final path = guest ? 'guest-grade-draft/' : 'grade-draft/';
    final client = ref.read(authenticatedHttpClientProvider);
    final response = await client
        .get(
          Uri.parse(
            '${ApiConfig.defenseSchedulesUrl}/$path',
          ).replace(queryParameters: {'schedule_id': team.scheduleId}),
        )
        .timeout(
          _statusRequestTimeout,
          onTimeout: () {
            client.discardPendingReads();
            throw TimeoutException('Evaluation status unavailable');
          },
        );
    if (response.statusCode != 200) {
      throw StateError('Evaluation status unavailable');
    }
    return Map<String, dynamic>.from(json.decode(response.body) as Map);
  }

  bool _applySubmittedState(TeamData original, Map evaluation) {
    final team = _liveTeam(original);
    if (evaluation['schedule_id']?.toString() != team.scheduleId ||
        evaluation['team_id']?.toString() != team.teamId ||
        evaluation['evaluation_context'] != team.evaluationContext ||
        evaluation['is_submitted'] != true) {
      return false;
    }
    final rows = _submissionRows(evaluation['submissions']);
    if (!team.submissionIsComplete(rows)) return false;
    setState(() {
      team.isPosted = true;
      team.hasSubmissionMismatch = false;
      team.submittedSubmissions = rows;
      final requiredKeys = team.assessmentConcepts.map((c) => c['key']).toSet();
      team.draftSubmissions = team.draftSubmissions
          .where(
            (row) =>
                requiredKeys.isNotEmpty &&
                !requiredKeys.contains(row['concept_key']),
          )
          .toList();
      team.draftSavedAt = null;
      team.draftVersion = null;
      team.hasUnsavedChanges = false;
      _submissionError = null;
      _draftAttempts.remove(_identity(team));
      if (_lastTeam != null && _identity(_lastTeam!) == _identity(team)) {
        final memberIndex = _selectedStudentIndex;
        _lastTeam = null;
        _syncRubricForCurrentTeam();
        _selectedStudentIndex = memberIndex.clamp(
          0,
          team.memberDetails.isEmpty ? 0 : team.memberDetails.length - 1,
        );
        if (team.showsOutcomeWorkspace) {
          _workspaceView = GradingWorkspaceView.outcome;
        }
      }
    });
    return true;
  }

  Future<void> _checkSubmissionStatus(TeamData team) async {
    if (_isSubmittingGrades ||
        _isNavigatingEvaluation ||
        _isReviewingGrades ||
        _isChoosingTeam ||
        _isSavingDraft) {
      return;
    }
    setState(() => _isSubmittingGrades = true);
    try {
      final evaluation = await _readEvaluationState(team);
      if (!mounted) return;
      if (_applySubmittedState(team, evaluation)) {
        widget.onEvaluationChanged?.call();
        widget.onGradesSubmitted?.call();
      } else {
        setState(
          () => _submissionError =
              'Submission is not confirmed. Your scores are still here. Review and submit when ready.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _submissionError =
              'Couldn’t check submission status. Your scores are still here. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmittingGrades = false);
    }
  }

  /// Assignments uses this same verification flow rather than directly changing
  /// the selected index. The final lookup uses schedule/context identity so a
  /// refreshed or reordered assignment list cannot activate the wrong team.
  Future<bool> openTeam(TeamData requested) async {
    final index = widget.teams.indexWhere(
      (team) => _identity(team) == _identity(requested),
    );
    if (index < 0) {
      showErrorToast(
        context,
        'This assignment changed. Refresh the assignments and try again.',
      );
      return false;
    }
    final candidate = widget.teams[index];
    if (candidate.isReDemo) {
      if (!await savePendingChanges() || !mounted) return false;
      widget.onTeamChanged(index);
      return true;
    }
    if (_lastTeam != null &&
        _identity(candidate) == _identity(_lastTeam!) &&
        _isVerified(candidate)) {
      return savePendingChanges();
    }
    return _chooseTeam(initialPreview: candidate);
  }

  Future<bool> _chooseTeam({TeamData? initialPreview}) async {
    if (_isChoosingTeam ||
        _isNavigatingEvaluation ||
        _isReviewingGrades ||
        _isSubmittingGrades ||
        _isSubmittingVerdict ||
        widget.teams.isEmpty) {
      return false;
    }
    if (!await _commitSectionInputs() || !_validateScoreInputs()) return false;
    if (!mounted) return false;
    final current = widget.teams[widget.selectedTeamIndex];
    setState(() => _isChoosingTeam = true);
    try {
      final chosen = await Navigator.push<TeamData>(
        context,
        MaterialPageRoute(
          builder: (_) => TeamGradeChooser(
            teams: widget.teams,
            current: current,
            initialPreview: initialPreview,
            stageScoped: widget.stageScoped,
            onConfirm: (candidate) async {
              if (!await savePendingChanges()) {
                return 'Your current draft could not be saved. Your team has not changed. Check your connection and retry.';
              }
              if (!mounted ||
                  !widget.teams.any(
                    (team) => _identity(team) == _identity(candidate),
                  )) {
                return 'This assignment changed. Close the chooser and refresh before grading.';
              }
              return null;
            },
          ),
        ),
      );
      if (!mounted || chosen == null) return false;
      final index = widget.teams.indexWhere(
        (team) => _identity(team) == _identity(chosen),
      );
      if (index < 0) return false;
      setState(
        () => _verifiedTeamIdentity = widget.teams[index].isReDemo
            ? null
            : _identity(widget.teams[index]),
      );
      widget.onTeamChanged(index);
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
      return true;
    } finally {
      if (mounted) setState(() => _isChoosingTeam = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.teams.isEmpty) {
      return Center(
        child: Text(widget.emptyMessage, textAlign: TextAlign.center),
      );
    }
    final team = widget.teams[widget.selectedTeamIndex];
    final unavailable = !team.gradingAvailable && !team.isPosted;
    if (team.isReDemo) {
      final next = _nextReviewAssignment();
      return DefensysShadcnScope(
        child: Column(
          children: [
            _buildGradingContext(team),
            Expanded(
              child: team.usesReDemoMinutes
                  ? SingleChildScrollView(
                      key: ValueKey(team.scheduleId),
                      controller: _scrollController,
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DefenseTeamSummary(
                            key: const ValueKey('team-defense-brief'),
                            team: team,
                            showDetailsInitially: !_isVerified(team),
                          ),
                          const SizedBox(height: 16),
                          if (_isVerified(team) ||
                              team.isCompleted ||
                              team.reDemoReviewed)
                            ReDemoReviewCard(
                              key: ValueKey(team.reDemoId),
                              team: team,
                              onReviewed: (reviewedAt) {
                                team.reDemo['reviewed_at'] = reviewedAt;
                                team.reDemo['can_finish_review'] = false;
                                setState(() {});
                                widget.onEvaluationChanged?.call();
                              },
                              onNextTeam: next == null
                                  ? null
                                  : _goToNextReviewAssignment,
                              onReturnToAssignments:
                                  widget.onReturnToAssignments,
                            )
                          else
                            _buildTeamEntry(team),
                        ],
                      ),
                    )
                  : ReDemoSession(
                      key: ValueKey(team.scheduleId),
                      appointmentId: team.reDemoId!,
                      draft: team.reDemoDraft,
                      onVerified: widget.onRefresh,
                      onBusyChanged: (busy) {
                        if (mounted) {
                          setState(() => _isSubmittingVerdict = busy);
                        }
                      },
                    ),
            ),
          ],
        ),
      );
    }
    final canScore = team.isPosted || _isVerified(team);
    final workspaceViews = [
      GradingWorkspaceView.evaluation,
      if (team.usesSharedConceptWorkspace) GradingWorkspaceView.sharedSystems,
      if (team.showsOutcomeWorkspace) GradingWorkspaceView.outcome,
    ];
    final activeConcept = team.assessmentConcepts
        .where((row) => row['key'] == _activeConceptKey)
        .firstOrNull;
    final scrollContent = SingleChildScrollView(
      key: const ValueKey('evaluation-scroll'),
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: team.usesConceptWorkspace ? 960 : double.infinity,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DefenseTeamSummary(
                key: const ValueKey('team-defense-brief'),
                team: team,
                showDetailsInitially: !canScore,
                assessmentTitle: activeConcept?['title']?.toString(),
                parentSystemTitle: activeConcept == null
                    ? ''
                    : team.systemTitleFor(_activeConceptKey!),
                materials: activeConcept == null
                    ? null
                    : _buildAssessmentMaterials(team),
              ),
              const SizedBox(height: 16),
              if (unavailable && !team.isPosted) ...[
                _buildAvailabilityNotice(team),
                const SizedBox(height: 16),
              ],
              if (activeConcept == null) _buildAssessmentMaterials(team),
              const SizedBox(height: 16),
              if (unavailable)
                _buildRubricPreview(team)
              else if (!canScore)
                _buildTeamEntry(team)
              else
                _buildEvaluationCard(team),
              if (canScore && team.assessmentConcepts.length > 1) ...[
                const SizedBox(height: 16),
                _buildAssessmentNavigation(team),
              ],
            ],
          ),
        ),
      ),
    );
    return DefensysShadcnScope(
      child: Column(
        children: [
          _buildGradingContext(team),
          if (workspaceViews.length > 1)
            GradingWorkspaceTabs(
              shared: team.usesSharedConceptWorkspace,
              outcome: team.showsOutcomeWorkspace,
              value: _workspaceView,
              onChanged: (value) {
                FocusScope.of(context).unfocus();
                setState(() => _workspaceView = value);
              },
            ),
          Expanded(
            child: IndexedStack(
              index: workspaceViews
                  .indexOf(_workspaceView)
                  .clamp(0, workspaceViews.length - 1),
              children: [
                _buildEvaluationLayout(
                  team,
                  widget.onRefresh == null
                      ? scrollContent
                      : RefreshIndicator(
                          color: DefensysTokens.maroonOf(context),
                          onRefresh: () async {
                            if (await savePendingChanges()) {
                              await widget.onRefresh!();
                            }
                          },
                          child: scrollContent,
                        ),
                ),
                if (team.usesSharedConceptWorkspace)
                  SingleChildScrollView(
                    controller: _sharedScrollController,
                    padding: const EdgeInsets.all(20),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 800),
                        child: _buildSharedSystems(team),
                      ),
                    ),
                  ),
                if (team.showsOutcomeWorkspace)
                  SingleChildScrollView(
                    controller: _outcomeScrollController,
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 960),
                        child: _buildTeamOutcome(team),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (team.showsOutcomeWorkspace &&
              _workspaceView == GradingWorkspaceView.outcome)
            _buildOutcomeFooter(team)
          else if (_workspaceView == GradingWorkspaceView.evaluation &&
              canScore &&
              !unavailable)
            _buildEvaluationFooter(team),
        ],
      ),
    );
  }

  int? _nextReviewAssignment() {
    final current = widget.selectedTeamIndex;
    final teams = widget.teams;
    for (var offset = 1; offset < teams.length; offset++) {
      final index = (current + offset) % teams.length;
      final team = teams[index];
      if (team.panelWorkFinished || team.isLockedByDate) continue;
      if (team.usesReDemoMinutes
          ? team.canFinishReDemoReview
          : team.isReDemo || team.gradingAvailable || team.needsChairDecision) {
        return index;
      }
    }
    return null;
  }

  void _goToNextReviewAssignment() {
    final next = _nextReviewAssignment();
    if (next == null) {
      widget.onReturnToAssignments?.call();
      return;
    }
    setState(() => _verifiedTeamIdentity = null);
    widget.onTeamChanged(next);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  Widget _buildEvaluationLayout(TeamData team, Widget content) {
    if (team.assessmentConcepts.isEmpty) return content;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= 1000 &&
            MediaQuery.textScalerOf(context).scale(1) <= 1.3;
        final navigator = ConceptAssessmentNavigator(
          team: team,
          activeKey: _activeConceptKey!,
          sidebar: wide,
          enabled:
              !_isSubmittingGrades &&
              !_isReviewingGrades &&
              !_isNavigatingEvaluation,
          onChanged: (key) => _selectAssessment(team, key),
        );
        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 285, child: navigator),
              VerticalDivider(
                width: 1,
                color: DefensysTokens.borderOf(context),
              ),
              Expanded(child: content),
            ],
          );
        }
        return Column(
          children: [
            navigator,
            Expanded(child: content),
          ],
        );
      },
    );
  }

  Widget _buildSharedSystems(TeamData team) {
    if (team.sharedReview != null) {
      return SharedSystemAssessmentReview(
        key: ValueKey(
          'shared-review-${team.sharedReview!['id']}-${team.sharedReview!['round_id']}',
        ),
        team: team,
        onView: _viewDefenseMaterial,
        onUpdated: _refreshOutcome,
      );
    }
    // Keep already-authorized files readable when decision context is absent.
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final file in team.sharedMaterials) {
      groups
          .putIfAbsent((file['candidate_key'] ?? '').toString(), () => [])
          .add(file);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Shared systems',
          style: DefensysTokens.sectionTitle.copyWith(
            color: DefensysTokens.textPrimaryOf(context),
          ),
        ),
        const SizedBox(height: 10),
        const Text('Shared system review is unavailable for this hearing.'),
        for (final group in groups.entries) ...[
          const SizedBox(height: 24),
          DefenseMaterialsCard(
            title: group.key.isEmpty
                ? 'Section common files'
                : team.systemTitleFor(group.key).isNotEmpty
                ? team.systemTitleFor(group.key)
                : 'Shared system files',
            materials: group.value,
            onView: _viewDefenseMaterial,
            flat: true,
          ),
        ],
      ],
    );
  }

  Future<void> _selectAssessment(TeamData team, String key) async {
    if (key == _activeConceptKey) return;
    await _navigateEvaluation(team, () {
      _activeConceptKey = key;
      _lastTeam = null;
      _syncRubricForCurrentTeam();
    }, reveal: false);
    if (mounted && _activeConceptKey == key && _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  Future<void> _refreshOutcome() async {
    if (widget.onRefresh != null) {
      await widget.onRefresh!();
    } else {
      widget.onGradesSubmitted?.call();
    }
  }

  Widget _buildTeamOutcome(TeamData team) {
    if (team.usesAutomaticOutcomes && team.workflowGrade != null) {
      return AutomaticAssessmentPanel(
        key: ValueKey('automatic-outcome-${team.scheduleId}'),
        grade: team.workflowGrade!,
        isChair: team.isChair,
        embedded: true,
        showSharedLink: false,
        teamName: team.name,
        sharedContext: team.hasSharedSystem
            ? team.sharedReview ??
                  {
                    'selected_key': team.selectedSharedConceptKey,
                    'verdict':
                        (team.conceptWorkflow?['shared_selection']
                            as Map?)?['decision'] ??
                        '',
                  }
            : null,
        assessmentConcepts: team.assessmentConcepts,
        onUpdated: () => _refreshOutcome(),
      );
    }
    if (team.isLockedByDate) {
      return const Text('This hearing is read-only.');
    }
    if (team.usesDefenseVerdict) {
      return team.isChair
          ? _buildChairVerdictCard(team)
          : _buildPanelistVerdictCard(team);
    }
    if (team.hasConceptWorkflow) {
      return team.isChair
          ? _buildChairPitConceptCard(team)
          : _buildPanelistPitConceptCard(team);
    }
    return const Text('Awaiting panel evaluations');
  }

  Widget _buildOutcomeFooter(TeamData team) => Container(
    key: const ValueKey('outcome-footer'),
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    decoration: BoxDecoration(
      color: DefensysTokens.surfaceOf(context),
      border: Border(top: BorderSide(color: DefensysTokens.borderOf(context))),
    ),
    child: SafeArea(
      top: false,
      child: Text(
        team.panelRequired != null && team.panelRequired! > 0
            ? '${team.panelSubmitted ?? 0} of ${team.panelRequired} panelists submitted'
            : team.outcomeRule?['panel_complete'] == true
            ? 'Panel evaluations complete'
            : 'Awaiting panel evaluations',
        style: TextStyle(
          color: DefensysTokens.textSecondaryOf(context),
          fontSize: 12,
        ),
      ),
    ),
  );

  Widget _buildAssessmentNavigation(TeamData team) {
    final index = team.assessmentConcepts.indexWhere(
      (c) => c['key'] == _activeConceptKey,
    );
    final enabled =
        !_isNavigatingEvaluation && !_isSubmittingGrades && !_isReviewingGrades;
    final noun = team.hasSharedSystem ? 'module' : 'concept';
    return Row(
      children: [
        Expanded(
          child: ShadButton.outline(
            key: const ValueKey('previous-assessment'),
            height: 0,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
            enabled: enabled && index > 0,
            onPressed: () => _selectAssessment(
              team,
              team.assessmentConcepts[index - 1]['key'].toString(),
            ),
            child: Flexible(
              child: Text('Previous $noun', textAlign: TextAlign.center),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ShadButton.outline(
            key: const ValueKey('next-assessment'),
            height: 0,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
            enabled: enabled && index < team.assessmentConcepts.length - 1,
            onPressed: () => _selectAssessment(
              team,
              team.assessmentConcepts[index + 1]['key'].toString(),
            ),
            child: Flexible(
              child: Text('Next $noun', textAlign: TextAlign.center),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAssessmentMaterials(TeamData team) {
    final concepts = team.assessmentConcepts.isNotEmpty;
    List<Map<String, dynamic>> scoped(List<Map<String, dynamic>> files) =>
        concepts
        ? files.where((f) => f['candidate_key'] == _activeConceptKey).toList()
        : files;
    final separateShared = team.usesSharedConceptWorkspace;
    final shared = separateShared
        ? <Map<String, dynamic>>[]
        : scoped(team.sharedMaterials);
    final own = scoped(team.teamMaterials);
    final common = concepts
        ? [
            if (!separateShared) ...team.sharedMaterials,
            ...team.teamMaterials,
          ].where((f) => (f['candidate_key'] ?? '').toString().isEmpty).toList()
        : <Map<String, dynamic>>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!separateShared &&
            (team.hasSharedSystem ||
                team.gradingWorkspace['shared_materials_configured'] == true ||
                shared.isNotEmpty)) ...[
          DefenseMaterialsCard(
            key: const ValueKey('shared-assessment-materials'),
            title: 'Shared system files',
            materials: shared,
            onView: _viewDefenseMaterial,
            emptyLabel:
                team.gradingWorkspace['shared_materials_configured'] == false
                ? 'No shared defense materials configured.'
                : team.gradingWorkspace.containsKey(
                    'shared_materials_configured',
                  )
                ? 'No shared files uploaded yet.'
                : 'Shared materials are unavailable.',
          ),
          const SizedBox(height: 12),
        ],
        if (own.isNotEmpty || concepts)
          DefenseMaterialsCard(
            key: const ValueKey('defense-materials'),
            flat: team.usesConceptWorkspace,
            title: team.hasSharedSystem
                ? 'Team module files'
                : concepts
                ? 'Concept files'
                : 'Defense materials',
            materials: own,
            onView: _viewDefenseMaterial,
          ),
        if (common.isNotEmpty) ...[
          const SizedBox(height: 12),
          ShadAccordion<String>(
            children: [
              ShadAccordionItem<String>(
                value: 'common-files',
                title: const Text(
                  'Team common files',
                  style: TextStyle(fontSize: 12),
                ),
                child: DefenseMaterialsCard(
                  materials: common,
                  onView: _viewDefenseMaterial,
                  embedded: true,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildGradingContext(TeamData team) {
    final sharedView = _workspaceView == GradingWorkspaceView.sharedSystems;
    final outcomeRecorded =
        team.hasVerdict || '${team.workflowGrade?['verdict'] ?? ''}'.isNotEmpty;
    final submittedLabel = team.usesDocumenterOutcome
        ? 'Evaluation submitted · Outcome ${outcomeRecorded ? 'recorded' : 'pending'}'
        : 'Submitted grades';
    final statusColor = team.isPosted
        ? (DefensysTokens.isDark(context)
              ? const Color(0xFF6EE7B7)
              : DefensysTokens.successText)
        : DefensysTokens.maroonTextOf(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceOf(context),
        border: Border(
          bottom: BorderSide(color: DefensysTokens.borderOf(context)),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: .025),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: DefensysTokens.surfaceHigherOf(context),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  sharedView
                      ? Icons.hub_outlined
                      : team.isPosted
                      ? Icons.check_circle_outline_rounded
                      : _isVerified(team)
                      ? Icons.edit_outlined
                      : Icons.groups_outlined,
                  size: 15,
                  color: statusColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_workspaceView == GradingWorkspaceView.evaluation &&
                        !(team.isPosted && team.usesDocumenterOutcome))
                      Text(
                        team.isReDemo
                            ? 'Demonstration verification'
                            : team.isPosted
                            ? submittedLabel
                            : _isVerified(team)
                            ? 'Currently grading'
                            : 'Verify the presenting team',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                    Text(
                      sharedView
                          ? (team.sharedReview?['section'] ?? 'Shared systems')
                                .toString()
                          : team.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: DefensysTokens.textPrimaryOf(context),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              ShadButton.outline(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                leading: Icon(
                  Icons.swap_horiz_rounded,
                  size: 16,
                  color: DefensysTokens.textSecondaryOf(context),
                ),
                enabled:
                    !_isSubmittingGrades &&
                    !_isReviewingGrades &&
                    !_isChoosingTeam &&
                    !_isNavigatingEvaluation &&
                    !_isSubmittingVerdict,
                onPressed: () => _chooseTeam(),
                child: const Text(
                  'Change team',
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
          if (_workspaceView == GradingWorkspaceView.evaluation &&
              team.isPosted &&
              team.usesDocumenterOutcome) ...[
            const SizedBox(height: 6),
            Text(
              submittedLabel,
              style: TextStyle(
                fontFamily: DefensysTokens.fontFamilyInter,
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: statusColor,
              ),
            ),
          ],
          if (_workspaceView == GradingWorkspaceView.evaluation &&
              _showingStudents &&
              team.memberDetails.isNotEmpty &&
              (team.isPosted || _isVerified(team))) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.person_outline_rounded,
                  size: 16,
                  color: DefensysTokens.maroonTextOf(context),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${team.isPosted ? 'Viewing' : 'Scoring'} ${team.memberDetails[_selectedStudentIndex].name}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTeamEntry(TeamData team) => ShadCard(
    backgroundColor: DefensysTokens.surfaceOf(context),
    radius: BorderRadius.circular(16),
    border: ShadBorder.all(
      color: DefensysTokens.borderOf(context),
      radius: BorderRadius.circular(16),
    ),
    shadows: const [],
    padding: const EdgeInsets.all(18),
    width: double.infinity,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          team.isReDemo ? 'Ready for the re-demo?' : 'Ready to evaluate?',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Text(
          team.isReDemo
              ? 'Match the project and presenting members before starting.'
              : 'Match the project and presenting members above before starting. These scores will belong to ${team.name}.',
          style: TextStyle(
            fontSize: 12,
            height: 1.5,
            color: DefensysTokens.textSecondaryOf(context),
          ),
        ),
        const SizedBox(height: 16),
        ShadButton(
          key: const ValueKey('start-team-evaluation'),
          height: 0,
          expands: true,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          backgroundColor: DefensysTokens.maroonOf(context),
          foregroundColor: Colors.white,
          onPressed: () =>
              setState(() => _verifiedTeamIdentity = _identity(team)),
          child: Text(
            team.isReDemo
                ? 'Start re-demo'
                : '${team.hasDraft ? 'Resume grading' : 'Start grading'} ${team.name}',
            textAlign: TextAlign.center,
          ),
        ),
      ],
    ),
  );

  Widget _buildEvaluationFooter(TeamData team) {
    final required = _requiredCriteria(team);
    final entered = team.assessmentConcepts.isEmpty
        ? criteriaProgress(required).entered
        : team.evaluationProgress.entered;
    final requiredCount = team.assessmentConcepts.isEmpty
        ? criteriaProgress(required).required
        : team.evaluationProgress.required;
    final complete = _isComplete(team);
    final panelPct = !complete
        ? null
        : team.targetType == 'team'
        ? _panelSubmissionPercentage(_criteria)
        : team.memberDetails
                  .map(
                    (member) => _panelSubmissionPercentage([
                      ..._criteria,
                      ...?_studentCriteria[member.id],
                    ]),
                  )
                  .reduce((a, b) => a + b) /
              team.memberDetails.length;
    final busy =
        _isSubmittingGrades ||
        _isReviewingGrades ||
        _isChoosingTeam ||
        _isNavigatingEvaluation ||
        _isSubmittingVerdict;
    final guided = _hasStudentCriteria && !team.isPosted;
    final hasNext =
        !_showingStudents ||
        _selectedStudentIndex < team.memberDetails.length - 1;
    final saveLabel = team.isPosted
        ? 'Submitted'
        : _hasInvalidScores
        ? 'Fix invalid scores'
        : _draftSaveError != null
        ? 'Couldn’t save draft. Your changes are still here.'
        : _isSavingDraft
        ? 'Saving draft…'
        : team.hasUnsavedChanges
        ? 'Changes pending'
        : team.draftSavedAt != null
        ? 'Draft saved'
        : 'No saved draft yet';
    return Container(
      key: const ValueKey('evaluation-footer'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceOf(context),
        border: Border(
          top: BorderSide(color: DefensysTokens.borderOf(context)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        complete
                            ? team.assessmentConcepts.isNotEmpty
                                  ? 'All concept assessments complete'
                                  : 'Your panel score ${panelPct!.toStringAsFixed(1)}%'
                            : '$entered of $requiredCount scores entered',
                        key: const ValueKey('evaluation-progress'),
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_draftSaveError == null)
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            complete
                                ? '$entered/$requiredCount scored · $saveLabel'
                                : saveLabel,
                            key: const ValueKey('draft-save-state'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: team.isPosted
                                  ? (DefensysTokens.isDark(context)
                                        ? DefensysTokens.success
                                        : DefensysTokens.successText)
                                  : DefensysTokens.textSecondaryOf(context),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (guided && hasNext)
                  ShadButton.ghost(
                    key: const ValueKey('review-evaluation'),
                    height: 40,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    enabled: !busy && required.isNotEmpty && team.hasValidScope,
                    onPressed: () => _confirmPost(team),
                    child: const Text(
                      'Review grades',
                      style: TextStyle(fontSize: 12),
                    ),
                  )
                else if (!guided)
                  ShadButton(
                    key: const ValueKey('review-evaluation'),
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    enabled: !busy && required.isNotEmpty && team.hasValidScope,
                    backgroundColor: DefensysTokens.maroonOf(context),
                    foregroundColor: Colors.white,
                    onPressed: () => _confirmPost(team),
                    child: Text(
                      _isSubmittingGrades
                          ? 'Submitting…'
                          : team.isPosted
                          ? 'View scores'
                          : complete
                          ? 'Review & Submit'
                          : 'Review grades',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                if (!team.isPosted) ...[
                  const SizedBox(width: 4),
                  ShadPopover(
                    controller: _footerActions,
                    popover: (context) => SizedBox(
                      width: 180,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ShadButton.ghost(
                            key: const ValueKey('save-evaluation-draft'),
                            height: 44,
                            enabled:
                                !busy &&
                                !_isSavingDraft &&
                                (team.hasDraft || team.hasUnsavedChanges),
                            onPressed: () {
                              _footerActions.hide();
                              _saveDraft(team, feedback: true);
                            },
                            child: Text(
                              _draftSaveError != null
                                  ? 'Retry save'
                                  : 'Save Draft',
                            ),
                          ),
                          if (!complete)
                            ShadButton.ghost(
                              height: 44,
                              enabled: !busy,
                              onPressed: () {
                                _footerActions.hide();
                                _goToNextUnscored(team);
                              },
                              child: const Text('Next unscored'),
                            ),
                        ],
                      ),
                    ),
                    child: Tooltip(
                      message: 'More grading actions',
                      child: ShadButton.ghost(
                        key: const ValueKey('more-grading-actions'),
                        width: 44,
                        height: 44,
                        padding: EdgeInsets.zero,
                        enabled: !busy,
                        onPressed: _footerActions.toggle,
                        child: const Icon(LucideIcons.ellipsis, size: 18),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            if (guided) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  ShadButton.outline(
                    key: const ValueKey('previous-evaluation-member'),
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    enabled:
                        !busy &&
                        _showingStudents &&
                        (_selectedStudentIndex > 0 || _criteria.isNotEmpty),
                    onPressed: () => _previousEvaluationTarget(team),
                    child: const Text(
                      'Previous',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ShadButton(
                      key: ValueKey(
                        hasNext
                            ? 'next-evaluation-member'
                            : 'review-evaluation',
                      ),
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      enabled:
                          !busy && required.isNotEmpty && team.hasValidScope,
                      backgroundColor: DefensysTokens.maroonOf(context),
                      foregroundColor: Colors.white,
                      onPressed: () => hasNext
                          ? _advanceEvaluationTarget(team)
                          : _confirmPost(team),
                      child: Text(
                        hasNext
                            ? _showingStudents
                                  ? 'Next member →'
                                  : 'Continue to individuals →'
                            : 'Review grades',
                        style: const TextStyle(fontSize: 12),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (_draftSaveError != null) ...[
              const SizedBox(height: 6),
              Semantics(
                liveRegion: true,
                child: Text(
                  '$saveLabel ${_draftSaveError!}',
                  key: const ValueKey('draft-save-state'),
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
            ],
            if (_submissionError != null) ...[
              const SizedBox(height: 6),
              Semantics(
                liveRegion: true,
                child: Text(
                  _submissionError!,
                  key: const ValueKey('evaluation-submit-error'),
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: DefensysTokens.fontFamilyInter,
                    color: DefensysTokens.textSecondaryOf(context),
                  ),
                ),
              ),
              ShadButton.ghost(
                key: const ValueKey('check-evaluation-submission'),
                enabled: !busy && !_isSavingDraft,
                onPressed: () => _checkSubmissionStatus(team),
                child: const Text('Check submission status'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _navigateEvaluation(
    TeamData team,
    VoidCallback change, {
    GlobalKey? Function()? scrollTarget,
    bool reveal = true,
  }) async {
    if (_isNavigatingEvaluation ||
        _isChoosingTeam ||
        _isReviewingGrades ||
        _isSubmittingGrades ||
        _isSubmittingVerdict) {
      return;
    }
    final identity = _identity(team);
    final generation = _formGeneration;
    setState(() => _isNavigatingEvaluation = true);
    try {
      if (!await _commitSectionInputs() || !_validateScoreInputs()) return;
      if (!team.isPosted && !await savePendingChanges()) return;
      if (!mounted ||
          _lastTeam == null ||
          _identity(_lastTeam!) != identity ||
          _formGeneration != generation) {
        return;
      }
      FocusScope.of(context).unfocus();
      setState(change);
      if (reveal) _revealEvaluation(scrollTarget);
    } finally {
      if (mounted) setState(() => _isNavigatingEvaluation = false);
    }
  }

  void _revealEvaluation([GlobalKey? Function()? scrollTarget]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target =
          scrollTarget?.call()?.currentContext ?? _evaluationKey.currentContext;
      if (mounted && target != null) {
        Scrollable.ensureVisible(
          target,
          alignment: 0,
          duration: const Duration(milliseconds: 200),
        );
      }
    });
  }

  Future<void> _advanceEvaluationTarget(TeamData team) =>
      _navigateEvaluation(team, () {
        if (!_showingStudents) {
          final next = team.memberDetails.indexWhere(
            (member) => (_studentCriteria[member.id] ?? []).any(
              (criterion) => !criterionCovered(criterion),
            ),
          );
          _selectedStudentIndex = next < 0 ? 0 : next;
          _showIndividualCriteria = true;
        } else if (_selectedStudentIndex < team.memberDetails.length - 1) {
          _selectedStudentIndex++;
        }
      });

  Future<void> _previousEvaluationTarget(TeamData team) =>
      _navigateEvaluation(team, () {
        if (_selectedStudentIndex > 0) {
          _selectedStudentIndex--;
        } else if (_criteria.isNotEmpty) {
          _showIndividualCriteria = false;
        }
      });

  Future<void> _goToNextUnscored(TeamData team) {
    Criterion? next;
    return _navigateEvaluation(team, () {
      if (team.assessmentConcepts.isNotEmpty &&
          _requiredCriteria(team).every(criterionCovered)) {
        final missing = team.assessmentConcepts.where((concept) {
          final key = concept['key'].toString();
          if (!team.progressFor(null, conceptKey: key).complete &&
              team.targetType != 'individual') {
            return true;
          }
          return team.targetType != 'team' &&
              team.memberDetails.any(
                (m) => !team.progressFor(m.id, conceptKey: key).complete,
              );
        }).firstOrNull;
        if (missing != null) {
          _activeConceptKey = missing['key'].toString();
          _lastTeam = null;
          _syncRubricForCurrentTeam();
        }
      }
      if (_criteria.any((criterion) => !criterionCovered(criterion))) {
        _showIndividualCriteria = false;
        next = _criteria
            .where((criterion) => !criterionCovered(criterion))
            .first;
      } else {
        final index = team.memberDetails.indexWhere(
          (member) => (_studentCriteria[member.id] ?? []).any(
            (criterion) => !criterionCovered(criterion),
          ),
        );
        if (index >= 0) {
          _showIndividualCriteria = true;
          _selectedStudentIndex = index;
          next = _studentCriteria[team.memberDetails[index].id]!
              .where((criterion) => !criterionCovered(criterion))
              .first;
        }
      }
    }, scrollTarget: () => _criterionKeys[next]);
  }

  Widget _buildAvailabilityNotice(TeamData team) {
    final upcoming = team.isLockedByDate && team.scheduledDate != null;
    final title = team.hasSubmissionMismatch
        ? 'Evaluation incomplete'
        : upcoming
        ? 'Upcoming defense'
        : team.gradingAvailable
        ? (team.isToday ? 'Today · Grading available' : 'Grading available')
        : 'Grading unavailable';
    final message = team.hasSubmissionMismatch
        ? 'Some submitted scores are missing. Refresh this evaluation to verify its saved status.'
        : upcoming
        ? 'Grading opens on ${DateFormat('MMMM d, yyyy').format(team.scheduledDate!)}. Review the materials and rubric below to prepare.'
        : team.gradingAvailable
        ? 'Evaluate when this team presents. The allotted time does not limit grading.'
        : team.gradingUnavailableReason.isNotEmpty
        ? team.gradingUnavailableReason
        : 'The schedule must be configured before grading is available.';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceHigherOf(context),
        borderRadius: BorderRadius.circular(DefensysTokens.radiusLg),
        border: Border.all(color: DefensysTokens.borderOf(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 4),
          Text(message, style: const TextStyle(fontSize: 12, height: 1.4)),
        ],
      ),
    );
  }

  Widget _buildRubricPreview(TeamData team) => Card(
    child: ExpansionTile(
      title: const Text('Rubric preview'),
      subtitle: Text(_panelRubricName(team) ?? 'No panel rubric configured'),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        for (final raw in team.panelRubric?['criteria'] as List? ?? [])
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(raw['name']?.toString() ?? 'Criterion'),
            subtitle: Text(
              [
                raw['target_type'] == 'individual'
                    ? 'Per student'
                    : 'Team criterion',
                if ((raw['description']?.toString() ?? '').isNotEmpty)
                  raw['description'].toString(),
              ].join(' · '),
            ),
            trailing: Text('${raw['max_score']} pts'),
          ),
      ],
    ),
  );

  Widget _buildEvaluationCard(TeamData team) {
    final member = team.memberDetails.elementAtOrNull(_selectedStudentIndex);
    final showStudents = _showingStudents;
    final targetSubmitted = team.submittedSubmissions.any(
      (row) =>
          (team.assessmentConcepts.isEmpty ||
              row['concept_key'] == _activeConceptKey) &&
          row['student_id']?.toString() == (showStudents ? member?.id : null),
    );
    final locked =
        team.isPosted ||
        targetSubmitted ||
        !team.gradingAvailable ||
        !_isVerified(team) ||
        _isSubmittingGrades ||
        _isReviewingGrades ||
        _isChoosingTeam;
    final hasStudents = _hasStudentCriteria;
    final visible = showStudents && member != null
        ? _studentCriteria[member.id] ?? <Criterion>[]
        : _criteria;
    final progress = criteriaProgress(visible);
    final entered = progress.entered;
    final unit = visible.any((c) => c.sectionScore != null)
        ? 'sections'
        : 'criteria';
    final hasSections = visible.any((c) => c.section.trim().isNotEmpty);
    final sectionGroups = _groupCriteriaBySection(visible);
    return ShadCard(
      key: _evaluationKey,
      backgroundColor: DefensysTokens.surfaceOf(context),
      width: double.infinity,
      radius: BorderRadius.circular(16),
      border: ShadBorder.all(
        color: DefensysTokens.borderOf(context),
        radius: BorderRadius.circular(16),
      ),
      shadows: const [],
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: DefensysTokens.surfaceHigherOf(context),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.fact_check_outlined,
                  size: 20,
                  color: DefensysTokens.maroonTextOf(context),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _panelRubricName(team) ?? 'Panel rubric',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      team.targetType == 'team'
                          ? 'Team evaluation'
                          : team.targetType == 'individual'
                          ? 'Individual evaluation'
                          : 'Team & individual evaluation',
                      style: TextStyle(
                        fontSize: 12,
                        color: DefensysTokens.textSecondaryOf(context),
                      ),
                    ),
                  ],
                ),
              ),
              if (team.isPosted) ...[
                const SizedBox(width: 8),
                const ShadBadge.outline(
                  child: Text('Read only', style: TextStyle(fontSize: 10)),
                ),
              ],
            ],
          ),
          const SizedBox(height: 18),
          if (_criteria.isNotEmpty && hasStudents) ...[
            EvaluationTargetTabs(
              key: const ValueKey('evaluation-target-tabs'),
              individuals: showStudents,
              teamEntered: criteriaProgress(_criteria).entered,
              teamRequired: criteriaProgress(_criteria).required,
              unit: _criteria.any((c) => c.sectionScore != null)
                  ? 'sections'
                  : 'criteria',
              membersComplete: _studentCriteria.values
                  .where((cs) => cs.isNotEmpty && cs.every(criterionCovered))
                  .length,
              membersRequired: team.memberDetails.length,
              enabled:
                  !_isNavigatingEvaluation &&
                  !_isChoosingTeam &&
                  !_isReviewingGrades &&
                  !_isSubmittingGrades &&
                  !_isSubmittingVerdict,
              onChanged: (value) => _navigateEvaluation(
                team,
                () => _showIndividualCriteria = value,
              ),
            ),
            const SizedBox(height: 14),
          ],
          if (showStudents) ...[
            if (_criteria.isEmpty)
              Text(
                '${_studentCriteria.values.where((cs) => cs.isNotEmpty && cs.every(criterionCovered)).length} of ${team.memberDetails.length} members complete',
                style: TextStyle(
                  fontSize: 12,
                  color: DefensysTokens.textSecondaryOf(context),
                ),
              ),
            const SizedBox(height: 10),
            EvaluationMemberNavigator(
              key: ValueKey('evaluation-members-$_formGeneration'),
              members: team.memberDetails,
              criteria: _studentCriteria,
              selectedIndex: _selectedStudentIndex,
              enabled:
                  !_isNavigatingEvaluation &&
                  !_isChoosingTeam &&
                  !_isReviewingGrades &&
                  !_isSubmittingGrades &&
                  !_isSubmittingVerdict,
              onSelected: (index) => _navigateEvaluation(
                team,
                () => _selectedStudentIndex = index,
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (!hasSections) ...[
            Text(
              showStudents && member != null ? member.name : 'Team criteria',
              style: TextStyle(
                fontSize: showStudents ? 16 : 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              showStudents && member != null
                  ? '${member.isLeader ? 'Team leader' : 'Team member'} · $entered of ${progress.required} $unit scored'
                  : '$entered/${progress.required} scored${progress.complete ? ' · Scores complete' : ''}',
              style: TextStyle(
                fontSize: 12,
                color: DefensysTokens.textSecondaryOf(context),
              ),
            ),
          ] else ...[
            if (showStudents && member != null) ...[
              Text(
                member.name,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${member.isLeader ? 'Team leader' : 'Team member'} · $entered of ${progress.required} $unit scored · ${sectionGroups.length} ${sectionGroups.length == 1 ? 'section' : 'sections'}',
                style: TextStyle(
                  fontSize: 12,
                  color: DefensysTokens.textSecondaryOf(context),
                ),
              ),
            ] else ...[
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 4,
                children: [
                  Text(
                    'Team Evaluation',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: DefensysTokens.textPrimaryOf(context),
                    ),
                  ),
                  Text(
                    '${sectionGroups.length} ${sectionGroups.length == 1 ? 'section' : 'sections'} · $entered/${progress.required} scored${progress.complete ? ' · Complete' : ''}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: progress.complete
                          ? const Color(0xFF16A34A)
                          : DefensysTokens.textSecondaryOf(context),
                    ),
                  ),
                ],
              ),
            ],
          ],
          if (visible.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'No panel rubric criteria are configured. Ask the PIT lead or admin to configure this schedule.',
              ),
            ),
          if (hasSections)
            for (
              var groupIndex = 0;
              groupIndex < sectionGroups.length;
              groupIndex++
            ) ...[
              if (sectionGroups[groupIndex].sectionTitle.isNotEmpty)
                _buildSectionBlock(
                  sectionIndex: groupIndex,
                  sectionTitle: sectionGroups[groupIndex].sectionTitle,
                  sectionWeight: _sectionWeight(
                    visible,
                    sectionGroups[groupIndex].sectionTitle,
                  ),
                  sectionCriteria: sectionGroups[groupIndex].criteria,
                  locked: locked,
                  allVisibleCriteria: visible,
                )
              else
                for (
                  var index = 0;
                  index < sectionGroups[groupIndex].criteria.length;
                  index++
                )
                  _criterionRow(
                    sectionGroups[groupIndex].criteria[index],
                    locked,
                    next: () {
                      final globalIdx = visible.indexOf(
                        sectionGroups[groupIndex].criteria[index],
                      );
                      if (globalIdx >= 0 && globalIdx + 1 < visible.length) {
                        return visible[globalIdx + 1];
                      }
                      return null;
                    }(),
                  ),
            ]
          else
            for (var index = 0; index < visible.length; index++)
              _criterionRow(
                visible[index],
                locked,
                next: index + 1 < visible.length ? visible[index + 1] : null,
              ),
          if (visible.isNotEmpty)
            ExpansionTile(
              key: ValueKey(
                'evaluation-feedback-$_formGeneration-${showStudents ? member?.id : 'team'}',
              ),
              tilePadding: EdgeInsets.zero,
              title: const Text(
                'Optional feedback',
                style: TextStyle(fontSize: 13),
              ),
              children: [
                TextField(
                  key: ValueKey(
                    'remarks-$_formGeneration-${showStudents ? member?.id : 'team'}',
                  ),
                  controller: showStudents && member != null
                      ? _studentRemarksControllers[member.id]
                      : _teamRemarksController,
                  readOnly: locked || _isNavigatingEvaluation,
                  maxLines: 3,
                  onChanged: (_) => setState(_rememberDraft),
                  decoration: InputDecoration(
                    labelText: showStudents && member != null
                        ? 'Feedback for ${member.name}'
                        : 'Team remarks / feedback',
                  ),
                ),
              ],
            ),
          Text(
            'Blank means unanswered. Zero is a valid score.',
            style: TextStyle(
              fontSize: 12,
              color: DefensysTokens.textSecondaryOf(context),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmPost(TeamData team) async {
    if (_isReviewingGrades ||
        _isNavigatingEvaluation ||
        _isSubmittingGrades ||
        _isSubmittingVerdict ||
        _isChoosingTeam ||
        (!team.isPosted && (!team.gradingAvailable || !_isVerified(team)))) {
      return;
    }
    final identity = _identity(team);
    setState(() => _isReviewingGrades = true);
    try {
      if (!await _commitSectionInputs() || !_validateScoreInputs()) return;
      if (!team.isPosted && !await savePendingChanges()) return;
      if (!mounted || _lastTeam == null || _identity(_lastTeam!) != identity) {
        return;
      }
      final requiredKeys = team.assessmentConcepts.map((c) => c['key']).toSet();
      final submissions = _evaluationSubmissions(team)
          .where(
            (row) =>
                requiredKeys.isEmpty ||
                requiredKeys.contains(row['concept_key']),
          )
          .toList();
      final result = await Navigator.push<EvaluationReviewAction>(
        context,
        MaterialPageRoute(
          builder: (_) => EvaluationReviewScreen(
            team: team,
            teamCriteria: _criteria,
            studentCriteria: Map.of(_studentCriteria),
            complete: _isComplete(team),
            conceptSubmissions: team.assessmentConcepts.isEmpty
                ? const []
                : submissions,
          ),
        ),
      );
      if (!mounted ||
          result == null ||
          _lastTeam == null ||
          _identity(_lastTeam!) != identity) {
        return;
      }
      if (result.submit) {
        if (!team.hasValidScope || !_isComplete(team)) return;
        await _submitGrades(team, submissions);
      } else {
        setState(() {
          _showIndividualCriteria = result.studentId != null;
          if (result.studentId != null) {
            final index = team.memberDetails.indexWhere(
              (member) => member.id == result.studentId,
            );
            if (index >= 0) _selectedStudentIndex = index;
          }
        });
        _revealEvaluation();
      }
    } finally {
      if (mounted) setState(() => _isReviewingGrades = false);
    }
  }

  Future<void> _submitGrades(
    TeamData team,
    List<Map<String, dynamic>> submissions,
  ) async {
    if (!team.gradingAvailable || !_isComplete(team) || _isSubmittingGrades) {
      return;
    }
    setState(() {
      _isSubmittingGrades = true;
      _submissionError = null;
    });
    var confirmed = false;
    var error =
        'Submission could not be confirmed. Your scores are still here. Retry or refresh the status.';
    try {
      final isGuest = ref.read(authProvider).user?['role'] == 'guest_panelist';
      final path = isGuest ? 'guest-submit-grades/' : 'submit-grades/';
      final response = await ref
          .read(authenticatedHttpClientProvider)
          .post(
            Uri.parse('${ApiConfig.defenseSchedulesUrl}/$path'),
            body: json.encode({
              'team_id': int.tryParse(team.teamId) ?? team.teamId,
              'schedule_id': int.tryParse(team.scheduleId) ?? team.scheduleId,
              'evaluation_context': team.evaluationContext,
              'draft_version': _liveTeam(team).draftVersion ?? '',
              'section_scoring_version': 1,
              'submissions': submissions,
            }),
          )
          .timeout(submissionRequestTimeout);
      if (!mounted) return;
      if (response.statusCode == 201) {
        final evaluation = (json.decode(response.body) as Map)['evaluation'];
        if (evaluation is Map) {
          confirmed = _applySubmittedState(team, evaluation);
        }
      } else {
        error = friendlyHttpErrorMessage(response.statusCode, response.body);
      }
    } on SessionExpiredException {
      // Entered scores remain available if submission did not complete.
      return;
    } on TimeoutException {
      error =
          'Submission could not be confirmed after a timeout. Your scores are still here. Retry or refresh the status.';
    } catch (_) {
      // A connection can fail after the database committed the complete batch.
      // Recover by reading status; never automatically repeat a final POST.
    } finally {
      if (mounted && !confirmed) {
        try {
          final evaluation = await _readEvaluationState(team);
          if (mounted) confirmed = _applySubmittedState(team, evaluation);
        } catch (_) {
          // Keep the entered form available when status cannot be verified.
        }
      }
      if (mounted) setState(() => _isSubmittingGrades = false);
    }
    if (!mounted) return;
    if (confirmed) {
      widget.onEvaluationChanged?.call();
      widget.onGradesSubmitted?.call();
      showSuccessToast(context, 'Your grades are submitted and locked.');
    } else {
      setState(() => _submissionError = error);
      showErrorToast(context, error);
    }
  }

  List<_CriteriaSectionGroup> _groupCriteriaBySection(List<Criterion> list) {
    final map = <String, _CriteriaSectionGroup>{};
    final groups = <_CriteriaSectionGroup>[];
    for (final criterion in list) {
      final s = criterion.section.trim();
      if (!map.containsKey(s)) {
        final group = _CriteriaSectionGroup(s, [criterion]);
        map[s] = group;
        groups.add(group);
      } else {
        map[s]!.criteria.add(criterion);
      }
    }
    return groups;
  }

  double _sectionWeight(List<Criterion> list, String section) {
    return list
        .where((c) => c.section.trim() == section)
        .fold<double>(0, (sum, c) => sum + (c.weight ?? 0));
  }

  Widget _buildSectionBlock({
    required int sectionIndex,
    required String sectionTitle,
    required double sectionWeight,
    required List<Criterion> sectionCriteria,
    required bool locked,
    required List<Criterion> allVisibleCriteria,
  }) {
    final section = sectionCriteria.firstOrNull?.sectionScore;
    final overall = section?.usingOverall == true;
    final totalCount = sectionCriteria.length;
    final scoredCount = sectionCriteria.where((c) => c.isScored).length;
    final totalMax = sectionCriteria.fold<double>(
      0,
      (sum, c) => sum + c.maxScore,
    );
    final totalEarned = overall
        ? section!.score ?? 0
        : sectionCriteria.fold<double>(0, (sum, c) => sum + (c.score ?? 0));
    final isAllScored = sectionCriteria.every(criterionCovered);

    // Weights are rubric percentages. Renormalizing the visible target would
    // inflate mixed-rubric contributions beyond the displayed section weight.
    final contribution = overall
        ? totalEarned / totalMax * sectionWeight
        : sectionCriteria.fold<double>(
            0.0,
            (sum, c) =>
                sum +
                (c.maxScore > 0
                    ? ((c.score ?? 0) / c.maxScore) * (c.weight ?? 0)
                    : 0.0),
          );
    final rawPercentage = totalMax > 0 ? (totalEarned / totalMax * 100) : 0.0;

    return Container(
      margin: const EdgeInsets.only(top: 14, bottom: 8),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceOf(context),
        borderRadius: BorderRadius.circular(DefensysTokens.radiusMd),
        border: Border.all(color: DefensysTokens.borderOf(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: DefensysTokens.surfaceHigherOf(context),
              border: Border(
                left: BorderSide(
                  color: DefensysTokens.maroonOf(context),
                  width: 3.5,
                ),
                bottom: BorderSide(color: DefensysTokens.borderOf(context)),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: DefensysTokens.maroonOf(
                            context,
                          ).withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(
                            DefensysTokens.radiusSm,
                          ),
                          border: Border.all(
                            color: DefensysTokens.maroonOf(
                              context,
                            ).withValues(alpha: 0.25),
                            width: 1,
                          ),
                        ),
                        child: Text(
                          (sectionIndex + 1).toString().padLeft(2, '0'),
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: DefensysTokens.maroonOf(context),
                            fontFamily: DefensysTokens.fontFamilyInter,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          sectionTitle,
                          maxLines: 2,
                          style: DefensysTokens.tableCell.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.2,
                            color: DefensysTokens.textPrimaryOf(context),
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Flex(
                  direction: MediaQuery.sizeOf(context).width < 480
                      ? Axis.vertical
                      : Axis.horizontal,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (sectionWeight > 0) ...[
                      ShadBadge.secondary(
                        child: Text(
                          '${sectionWeight.toStringAsFixed(sectionWeight % 1 == 0 ? 0 : 1)}% weight',
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 11,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 6,
                        height: MediaQuery.sizeOf(context).width < 480 ? 6 : 0,
                      ),
                    ],
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: isAllScored
                            ? const Color(0xFF16A34A).withValues(alpha: 0.12)
                            : DefensysTokens.surfaceHigherOf(context),
                        borderRadius: BorderRadius.circular(
                          DefensysTokens.radiusSm,
                        ),
                        border: Border.all(
                          color: isAllScored
                              ? const Color(0xFF16A34A).withValues(alpha: 0.3)
                              : DefensysTokens.borderOf(context),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isAllScored) ...[
                            const Icon(
                              LucideIcons.check,
                              size: 11,
                              color: Color(0xFF16A34A),
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            overall
                                ? (isAllScored ? 'Scored' : 'Unscored')
                                : '$scoredCount/$totalCount',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: isAllScored
                                  ? const Color(0xFF16A34A)
                                  : DefensysTokens.textSecondaryOf(context),
                              fontFamily: DefensysTokens.fontFamilyInter,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              children: [
                if (overall)
                  for (final criterion in sectionCriteria)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              criterion.name,
                              style: DefensysTokens.body.copyWith(
                                color: DefensysTokens.textPrimaryOf(context),
                              ),
                            ),
                            if (criterion.description.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                criterion.description,
                                style: DefensysTokens.caption.copyWith(
                                  color: DefensysTokens.textSecondaryOf(
                                    context,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    )
                else
                  for (var i = 0; i < sectionCriteria.length; i++)
                    _criterionRow(
                      sectionCriteria[i],
                      locked,
                      showDivider: i < sectionCriteria.length - 1,
                      next: () {
                        final globalIdx = allVisibleCriteria.indexOf(
                          sectionCriteria[i],
                        );
                        if (globalIdx >= 0 &&
                            globalIdx + 1 < allVisibleCriteria.length) {
                          return allVisibleCriteria[globalIdx + 1];
                        }
                        return null;
                      }(),
                    ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: DefensysTokens.surfaceHigherOf(
                context,
              ).withValues(alpha: .4),
              border: Border(
                top: BorderSide(color: DefensysTokens.borderOf(context)),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (section != null)
                  EvaluationScoreInput(
                    key: _sectionInputKeys.putIfAbsent(
                      section,
                      GlobalKey<EvaluationScoreInputState>.new,
                    ),
                    label: 'Overall section score',
                    maximum: totalMax,
                    value: overall
                        ? section.score
                        : isAllScored
                        ? totalEarned
                        : null,
                    enabled: !locked,
                    onChanged: (_) {},
                    onCommitted: (value) =>
                        _replaceSectionScore(section, sectionCriteria, value),
                  )
                else
                  Wrap(
                    children: [
                      Text(
                        'Subtotal: ',
                        style: DefensysTokens.caption.copyWith(
                          color: DefensysTokens.textSecondaryOf(context),
                        ),
                      ),
                      Text(
                        '${formatEvaluationScore(totalEarned)} / ${formatEvaluationScore(totalMax)} pts (${rawPercentage.toStringAsFixed(1)}%)',
                        style: DefensysTokens.caption.copyWith(
                          color: DefensysTokens.textPrimaryOf(context),
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 6),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    if (overall)
                      Text(
                        'Overall score used',
                        style: DefensysTokens.caption.copyWith(
                          color: DefensysTokens.textSecondaryOf(context),
                        ),
                      ),
                    if (sectionWeight > 0)
                      Text(
                        'Contribution: ${contribution.toStringAsFixed(2)}% / ${sectionWeight.toStringAsFixed(1)}%',
                        style: DefensysTokens.caption.copyWith(
                          color: DefensysTokens.maroonTextOf(context),
                        ),
                      ),
                    if (overall && !locked)
                      ShadButton.ghost(
                        onPressed: () async {
                          if (await _commitSectionInputs()) {
                            await _replaceSectionScore(
                              section!,
                              sectionCriteria,
                              null,
                              byCriteria: true,
                            );
                          }
                        },
                        child: const Text('Score by criteria'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _criterionRow(
    Criterion criterion,
    bool locked, {
    Criterion? next,
    bool showDivider = true,
  }) {
    return Padding(
      key: _criterionKeys.putIfAbsent(criterion, GlobalKey.new),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_lastTeam!.isPosted) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        criterion.name,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${criterion.isScored ? formatEvaluationScore(criterion.score!) : '—'} / ${formatEvaluationScore(criterion.maxScore)}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            if (criterion.description.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  criterion.description,
                  style: TextStyle(
                    fontSize: 12,
                    color: DefensysTokens.textSecondaryOf(context),
                  ),
                ),
              ),
          ] else
            EvaluationScoreInput(
              key: _scoreInputKeys.putIfAbsent(
                criterion,
                () => GlobalKey<EvaluationScoreInputState>(),
              ),
              label: criterion.name,
              description: criterion.description,
              maximum: criterion.maxScore,
              value: criterion.score,
              enabled: !locked && !_isNavigatingEvaluation,
              onNext: next == null
                  ? null
                  : () => _scoreInputKeys[next]?.currentState
                        ?.requestScoreFocus(),
              onChanged: (score) {
                if (!mounted ||
                    _lastTeam == null ||
                    !_isVerified(_lastTeam!) ||
                    !_lastTeam!.gradingAvailable ||
                    _isNavigatingEvaluation ||
                    _isReviewingGrades ||
                    _isChoosingTeam) {
                  return;
                }
                setState(() {
                  criterion.score = score;
                  _rememberDraft();
                });
              },
            ),
          if (showDivider) const Divider(height: 20),
        ],
      ),
    );
  }

  Future<void> _viewDefenseMaterial(Map<String, dynamic> item) async {
    final sub = item['submission'] is Map ? item['submission'] as Map : null;
    final fileUrl = (item['file_url']?.toString().isNotEmpty == true)
        ? item['file_url']?.toString()
        : sub?['file_url']?.toString();
    final String fileName =
        (item['file_name']?.toString().isNotEmpty == true &&
            item['file_name'] != 'File')
        ? item['file_name']!.toString()
        : (sub?['file_name']?.toString() ??
              item['name']?.toString() ??
              item['label']?.toString() ??
              'Document');
    if (fileUrl == null || fileUrl.isEmpty) {
      showErrorToast(context, 'No file URL available for this material');
      return;
    }

    await viewFileInDialog(
      context: context,
      fileUrl: fileUrl,
      fileName: fileName,
    );
  }

  Widget _buildChairVerdictCard(TeamData team) {
    final hasVerdict = team.hasVerdict;
    final canEditVerdict = team.canIssueVerdict && !_isSubmittingVerdict;
    final unavailableReason = team.verdictUnavailableReason.isNotEmpty
        ? team.verdictUnavailableReason
        : team.gradingUnavailableReason.isNotEmpty
        ? team.gradingUnavailableReason
        : !team.isPosted
        ? 'Panel grading must be submitted before issuing a verdict.'
        : 'The official verdict is currently unavailable. Refresh this assignment for the latest status.';
    final outcomeRule = team.outcomeRule;
    bool allowed(String value) =>
        outcomeRule == null ||
        (outcomeRule['allowed_verdicts'] as List? ?? []).contains(value);
    final isForRedefense = _selectedVerdict == 'for_redefense';
    final isRevisions = _selectedVerdict == 'approved_with_revisions';

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: hasVerdict
              ? ([
                      'for_redefense',
                      'failed',
                      'project_rejected',
                    ].contains(team.verdict)
                    ? Colors.red.shade300
                    : team.isApprovedWithRevisions
                    ? Colors.amber.shade300
                    : Colors.green.shade300)
              : DefensysTokens.borderOf(context),
          width: 1.5,
        ),
      ),
      elevation: 3,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: RadioGroup<String>(
          groupValue: _selectedVerdict,
          onChanged: (value) {
            if (canEditVerdict) setState(() => _selectedVerdict = value);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: DefensysTokens.surfaceHigherOf(context),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.gavel_rounded,
                      size: 20,
                      color: DefensysTokens.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Panel Chair Official Verdict',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: DefensysTokens.maroon,
                          ),
                        ),
                        Text(
                          'Issue the official stage decision for ${team.name}.',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.grey,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (hasVerdict) _verdictStatusChip(team.verdict!),
                ],
              ),

              if (team.hasVerdict && team.workflowGrade != null) ...[
                const SizedBox(height: 12),
                DefenseWorkflowPanel(
                  grade: team.workflowGrade!,
                  onUpdated: widget.onGradesSubmitted,
                ),
              ],
              if (!team.canIssueVerdict) ...[
                const SizedBox(height: 12),
                Container(
                  key: const ValueKey('chair-verdict-unavailable'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: DefensysTokens.surfaceHigherOf(context),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.lock_outline,
                        size: 18,
                        color: DefensysTokens.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          unavailableReason,
                          style: const TextStyle(fontSize: 12, height: 1.4),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (team.isForRedefense) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.red.shade200),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: Colors.red,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Team marked for Re-defense (Attempt #${team.attemptCount}). The team is now eligible for Attempt #${team.attemptCount + 1} re-scheduling in the Defense Scheduler.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.red.shade900,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const Divider(height: 24),
              const Text(
                'OFFICIAL STAGE VERDICT',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                  color: Color(0xFF6B7280),
                ),
              ),
              const SizedBox(height: 8),

              if (outcomeRule != null) ...[
                Text(
                  'Panel qualifying score: ${outcomeRule['qualifying_score']}%. Outcome: ${outcomeRule['outcome'] == 'pending'
                      ? 'Awaiting complete panel assessments'
                      : outcomeRule['outcome'] == 'approved'
                      ? 'Qualifies for approval'
                      : 'Re-defense required'}.',
                ),
                const SizedBox(height: 12),
              ],
              // Radio Options
              if (_conceptDecisions.isNotEmpty) ...[
                if (_sectionProjectId != null)
                  TextButton.icon(
                    icon: const Icon(Icons.account_tree_outlined),
                    label: const Text('Open section system proposals'),
                    onPressed: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => SectionConceptWorkspace(
                            projectId: _sectionProjectId!,
                          ),
                        ),
                      );
                      await widget.onRefresh?.call();
                    },
                  ),
                ConceptVerdictFields(
                  concepts: _conceptDecisions,
                  enabled: canEditVerdict,
                  forRedefense: _selectedVerdict == 'for_redefense',
                  onChanged: (value) =>
                      setState(() => _conceptDecisions = value),
                ),
                const SizedBox(height: 14),
              ],
              _verdictRadioOption(
                enabled: canEditVerdict && allowed('approved'),
                value: 'approved',
                title: 'Approved',
                description:
                    'The team successfully passed with no mandatory re-defense.',
                icon: Icons.check_circle,
                color: const Color(0xFF10B981),
              ),
              const SizedBox(height: 8),
              _verdictRadioOption(
                enabled: canEditVerdict && allowed('approved_with_revisions'),
                value: 'approved_with_revisions',
                title: 'Approved with Revisions',
                description:
                    'Passed, but required manuscript or system changes must be submitted.',
                icon: Icons.edit_calendar,
                color: const Color(0xFFD97706),
              ),
              const SizedBox(height: 8),
              _verdictRadioOption(
                enabled: canEditVerdict && allowed('for_redefense'),
                value: 'for_redefense',
                title: 'For Re-defense',
                description:
                    'A new panel assessment is required. The configured assessment policy applies; required files need faculty review and endorsement.',
                icon: Icons.replay_rounded,
                color: const Color(0xFFEF4444),
              ),

              const SizedBox(height: 8),
              _verdictRadioOption(
                enabled: canEditVerdict && allowed('failed'),
                value: 'failed',
                title: 'Failed',
                description:
                    'No progression. Another attempt requires institution-authorized recovery recorded by the admin.',
                icon: Icons.cancel_outlined,
                color: const Color(0xFFEF4444),
              ),
              const SizedBox(height: 8),
              _verdictRadioOption(
                enabled: canEditVerdict && allowed('project_rejected'),
                value: 'project_rejected',
                title: 'Project Rejected',
                description: team.isCapstone
                    ? 'The concept must be replaced after an admin records authorization. Keep the team and adviser.'
                    : 'The project is rejected. Choose For Re-defense when replacement concepts may be submitted.',
                icon: Icons.block_outlined,
                color: const Color(0xFFEF4444),
              ),
              if (isForRedefense && outcomeRule == null)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    team.isCapstone
                        ? 'Require adviser verification of corrections'
                        : 'Require instructor review before re-defense',
                  ),
                  subtitle: Text(
                    _conceptDecisions.isNotEmpty
                        ? 'Require the current concept set to be reviewed and endorsed before the next hearing.'
                        : 'Optional correction check before scheduling. No new adviser endorsement.',
                  ),
                  value: _redefenseVerificationRequired,
                  onChanged: canEditVerdict
                      ? (value) => setState(
                          () => _redefenseVerificationRequired = value ?? false,
                        )
                      : null,
                ),

              if (isRevisions) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: DefensysTokens.surfaceHigherOf(context),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: DefensysTokens.borderOf(context)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.event,
                        size: 18,
                        color: DefensysTokens.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Revision Deadline (Optional)',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: DefensysTokens.textSecondary,
                              ),
                            ),
                            Text(
                              _revisionDeadline != null
                                  ? DateFormat(
                                      'MMMM d, yyyy',
                                    ).format(_revisionDeadline!)
                                  : 'No deadline set',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.grey.shade700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton.icon(
                        onPressed: !canEditVerdict
                            ? null
                            : () async {
                                final picked = await showDatePicker(
                                  context: context,
                                  initialDate:
                                      _revisionDeadline ??
                                      DateTime.now().add(
                                        const Duration(days: 14),
                                      ),
                                  firstDate: DateTime.now(),
                                  lastDate: DateTime.now().add(
                                    const Duration(days: 365),
                                  ),
                                );
                                if (picked != null) {
                                  setState(() => _revisionDeadline = picked);
                                }
                              },
                        icon: const Icon(Icons.calendar_today, size: 14),
                        label: Text(
                          _revisionDeadline != null ? 'Change' : 'Set Date',
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFF92400E),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 14),
              const Text(
                'PANEL INSTRUCTIONS & DIRECTIVES FOR TEAM',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                  color: Color(0xFF6B7280),
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _verdictRemarksController,
                readOnly: !canEditVerdict,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: isForRedefense
                      ? 'Enter reasons for re-defense and specific instructions for Attempt #${team.attemptCount + 1}...'
                      : 'Enter panel directives, recommendations, or required manuscript updates...',
                  hintStyle: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade500,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  contentPadding: const EdgeInsets.all(12),
                ),
              ),

              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: TactileButton.primary(
                  label: _isSubmittingVerdict
                      ? 'Submitting...'
                      : (hasVerdict ? 'Update Verdict' : 'Submit Verdict'),
                  onPressed:
                      _isSubmittingVerdict ||
                          _selectedVerdict == null ||
                          !team.canIssueVerdict
                      ? null
                      : () => _confirmSubmitVerdict(team),
                  icon: const Icon(
                    Icons.gavel_rounded,
                    size: 16,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _verdictRadioOption({
    required bool enabled,
    required String value,
    required String title,
    required String description,
    required IconData icon,
    required Color color,
  }) {
    final isSelected = _selectedVerdict == value;
    return InkWell(
      onTap: enabled ? () => setState(() => _selectedVerdict = value) : null,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? color.withValues(alpha: 0.08)
              : Colors.grey.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected ? color : Colors.grey.shade300,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Radio<String>(value: value, enabled: enabled, activeColor: color),
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: isSelected ? color : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    description,
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPanelistVerdictCard(TeamData team) {
    if (!team.hasVerdict) {
      return Card(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 1,
        color: Colors.grey.shade50,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(Icons.info_outline, size: 20, color: Colors.grey.shade600),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'The official defense stage verdict will be rendered by the Panel Chair.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: team.isForRedefense
              ? Colors.red.shade300
              : team.isApprovedWithRevisions
              ? Colors.amber.shade300
              : Colors.green.shade300,
          width: 1.5,
        ),
      ),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.gavel_rounded,
                      size: 18,
                      color: DefensysTokens.maroon,
                    ),
                    const SizedBox(width: 8),
                    const Flexible(
                      child: Text(
                        'Official Stage Verdict',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          color: DefensysTokens.maroon,
                        ),
                      ),
                    ),
                  ],
                ),
                _verdictStatusChip(team.verdict!),
              ],
            ),
            if (team.verdictByName != null &&
                team.verdictByName!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Issued by Panel Chair: ${team.verdictByName}',
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
            if (team.verdictRemarks != null &&
                team.verdictRemarks!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Panel Directives / Instructions:',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF374151),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      team.verdictRemarks!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF1F2937),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _verdictStatusChip(String verdict) {
    final isApproved = verdict == 'approved';
    final isRevisions = verdict == 'approved_with_revisions';
    final isForRedefense = [
      'for_redefense',
      'failed',
      'project_rejected',
    ].contains(verdict);

    final Color color = isApproved
        ? const Color(0xFF10B981)
        : isRevisions
        ? const Color(0xFFD97706)
        : isForRedefense
        ? const Color(0xFFEF4444)
        : Colors.grey;

    final String label = isRevisions
        ? 'APPROVED W/ REVISIONS'
        : defenseVerdictLabel(verdict).toUpperCase();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: color,
          letterSpacing: 0.4,
        ),
      ),
    );
  }

  Future<void> _confirmSubmitVerdict(TeamData team) async {
    if (!team.canIssueVerdict ||
        _selectedVerdict == null ||
        _isSubmittingVerdict) {
      return;
    }
    final conceptError = conceptDecisionError(
      _conceptDecisions,
      _selectedVerdict!,
      requirePlan: true,
    );
    if (conceptError != null) {
      showValidationToast(context, conceptError);
      return;
    }
    final directives = _verdictRemarksController.text.trim();
    if ([
          'for_redefense',
          'failed',
          'project_rejected',
        ].contains(_selectedVerdict) &&
        directives.isEmpty) {
      showValidationToast(
        context,
        'Record the reason and required action for this outcome.',
      );
      return;
    }

    if (_selectedVerdict == 'for_redefense') {
      final confirmed = await confirmDestructive(
        context,
        title: 'Issue Re-defense Verdict?',
        message: team.outcomeRule != null
            ? 'This records the hearing and prepares the next attempt. Submit the requested materials for faculty review and a fresh endorsement. Panel assessment is repeated; adviser and peer scores follow the stage policy.'
            : _conceptDecisions.isNotEmpty
            ? 'This records the current hearing and prepares the next concept attempt. Replacement papers follow the configured review policy.'
            : 'This attempt requires a new panel assessment. When the next attempt is scheduled, panel grades and the verdict reset; adviser and peer grades stay. ${_redefenseVerificationRequired ? 'The adviser must verify corrections before scheduling.' : 'No new adviser endorsement is required.'}',
        confirmLabel: 'Issue Re-defense',
      );
      if (!confirmed || !mounted) return;
    }

    if (_selectedVerdict != 'for_redefense') {
      final title = defenseVerdictLabel(_selectedVerdict);
      final confirmed = await confirmLock(
        context,
        title: 'Confirm Official Verdict',
        message:
            '${team.name}: $title.\n\nThis records the official stage decision.',
        confirmLabel: 'Submit Verdict',
      );
      if (!confirmed || !mounted) return;
    }

    await _submitVerdict(team);
  }

  Future<void> _submitVerdict(TeamData team) async {
    if (team.scheduleId.isEmpty) {
      showValidationToast(context, 'Schedule ID is missing for this team.');
      return;
    }

    final directives = _verdictRemarksController.text.trim();
    setState(() => _isSubmittingVerdict = true);
    showInfoToast(context, 'Submitting official defense verdict...');

    try {
      final httpClient = ref.read(authenticatedHttpClientProvider);
      final verdictUrl = Uri.parse(
        '${ApiConfig.defenseSchedulesUrl}/${team.scheduleId}/verdict/',
      );

      final payload = <String, dynamic>{
        'verdict': _selectedVerdict,
        'verdict_remarks': directives,
        'redefense_verification_required': _redefenseVerificationRequired,
        if (_conceptDecisions.isNotEmpty)
          'concept_decisions': conceptDecisionsForOutcome(
            _conceptDecisions,
            _selectedVerdict!,
          ),
        'replacement_concepts_required': false,
        if (_revisionDeadline != null &&
            _selectedVerdict == 'approved_with_revisions')
          'revision_deadline': DateFormat(
            'yyyy-MM-dd',
          ).format(_revisionDeadline!),
      };

      final response = await httpClient.patch(
        verdictUrl,
        body: json.encode(payload),
      );

      if (!mounted) return;
      dismissFeedbackToasts();
      setState(() => _isSubmittingVerdict = false);

      if (response.statusCode == 200) {
        setState(() {
          team.verdict = _selectedVerdict;
          team.verdictRemarks = directives;
          team.redefenseVerificationRequired = _redefenseVerificationRequired;
          if (_revisionDeadline != null &&
              _selectedVerdict == 'approved_with_revisions') {
            team.revisionDeadline = DateFormat(
              'yyyy-MM-dd',
            ).format(_revisionDeadline!);
          }
        });

        widget.onGradesSubmitted?.call();

        if (_selectedVerdict == 'for_redefense') {
          showSuccessToast(
            context,
            team.outcomeRule != null
                ? 'Re-defense recorded. Submit the requested materials for faculty review and a fresh endorsement.'
                : _conceptDecisions.isNotEmpty
                ? 'Concept hearing recorded. Complete the required papers and clearance before scheduling the next attempt.'
                : _redefenseVerificationRequired
                ? 'Re-defense recorded. Adviser verification is required before scheduling.'
                : 'Re-defense recorded. Ready to schedule the next panel attempt.',
          );
        } else if (_selectedVerdict == 'approved_with_revisions') {
          showSuccessToast(
            context,
            'Verdict recorded: Approved with Revisions.',
          );
        } else {
          showSuccessToast(
            context,
            'Verdict recorded: ${defenseVerdictLabel(_selectedVerdict)}.',
          );
        }
      } else {
        showErrorToast(
          context,
          friendlyHttpErrorMessage(response.statusCode, response.body),
        );
      }
    } on SessionExpiredException {
      if (mounted) setState(() => _isSubmittingVerdict = false);
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmittingVerdict = false);
        dismissFeedbackToasts();
        showErrorToast(context, 'Error submitting verdict: $e');
      }
    }
  }

  Widget _buildChairPitConceptCard(TeamData team) {
    final hasDecision = team.hasPitConceptDecision;
    final canRecord =
        team.canRecordPitConceptDecision && !_isSubmittingPitDecision;
    final unavailableReason = team.pitDecisionUnavailableReason.isNotEmpty
        ? team.pitDecisionUnavailableReason
        : team.gradingUnavailableReason.isNotEmpty
        ? team.gradingUnavailableReason
        : !team.isPosted
        ? 'Panel grading must be submitted before recording the concept decision.'
        : 'The concept decision is currently unavailable. Refresh this assignment for the latest status.';

    final bool isSharedSection = _sectionProjectId != null;
    final bool isSingleProject =
        !isSharedSection && _conceptDecisions.length == 1;
    final bool sectionSystemSelected = _conceptDecisions.any(
      (c) => c['section_selected'] == true,
    );

    Color cardBorderColor;
    if (hasDecision) {
      final d = team.pitConceptDecision;
      if (d == 'approved') {
        cardBorderColor = Colors.green.shade300;
      } else if (d == 'approved_with_revisions') {
        cardBorderColor = Colors.amber.shade300;
      } else {
        cardBorderColor = Colors.red.shade300;
      }
    } else {
      cardBorderColor = DefensysTokens.borderOf(context);
    }

    return Card(
      key: const ValueKey('chair-pit-concept-card'),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cardBorderColor, width: 1.5),
      ),
      elevation: 3,
      color: DefensysTokens.surfaceOf(context),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: DefensysTokens.surfaceHigherOf(context),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    isSingleProject
                        ? Icons.gavel_rounded
                        : Icons.lightbulb_rounded,
                    size: 20,
                    color: DefensysTokens.maroonOf(context),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isSingleProject
                            ? 'Panel Chair Project Verdict'
                            : 'Panel Chair Concept Selection',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                          color: DefensysTokens.maroonOf(context),
                        ),
                      ),
                      Text(
                        isSingleProject
                            ? 'Issue the defense verdict for ${team.name}.'
                            : (isSharedSection
                                  ? 'Record the linked module outcome for ${team.name}.'
                                  : 'Select the approved project concept for ${team.name}.'),
                        style: TextStyle(
                          fontSize: 12,
                          color: DefensysTokens.textSecondaryOf(context),
                        ),
                      ),
                    ],
                  ),
                ),
                if (hasDecision) _verdictStatusChip(team.pitConceptDecision!),
              ],
            ),

            if (hasDecision) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: DefensysTokens.surfaceHigherOf(context),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: DefensysTokens.borderOf(context)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (team.pitSelectedTitle?.isNotEmpty == true) ...[
                      Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline,
                            size: 16,
                            color: Colors.green.shade700,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              isSingleProject
                                  ? 'Project Proposal: ${team.pitSelectedTitle}'
                                  : 'Selected Project: ${team.pitSelectedTitle}',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: DefensysTokens.textPrimaryOf(context),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                    ],
                    if (team.conceptWorkflow?['decided_by_name']
                            ?.toString()
                            .isNotEmpty ==
                        true)
                      Text(
                        'Recorded by: ${team.conceptWorkflow!['decided_by_name']}',
                        style: TextStyle(
                          fontSize: 11,
                          color: DefensysTokens.textSecondaryOf(context),
                        ),
                      ),
                    if (team.conceptWorkflow?['decision_remarks']
                            ?.toString()
                            .isNotEmpty ==
                        true) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Feedback / Directives: ${team.conceptWorkflow!['decision_remarks']}',
                        style: TextStyle(
                          fontSize: 12,
                          color: DefensysTokens.textPrimaryOf(context),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],

            if (!hasDecision && !team.canRecordPitConceptDecision) ...[
              const SizedBox(height: 12),
              Container(
                key: const ValueKey('chair-pit-concept-unavailable'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: DefensysTokens.surfaceHigherOf(context),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: DefensysTokens.borderOf(context)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.lock_outline,
                      size: 18,
                      color: DefensysTokens.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            unavailableReason,
                            style: const TextStyle(fontSize: 12, height: 1.4),
                          ),
                          if (isSharedSection && !sectionSystemSelected) ...[
                            const SizedBox(height: 8),
                            TextButton.icon(
                              icon: const Icon(
                                Icons.account_tree_outlined,
                                size: 16,
                              ),
                              label: const Text(
                                'Open Section System Proposals',
                              ),
                              style: TextButton.styleFrom(
                                foregroundColor: DefensysTokens.maroonOf(
                                  context,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                              ),
                              onPressed: () async {
                                await Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => SectionConceptWorkspace(
                                      projectId: _sectionProjectId!,
                                    ),
                                  ),
                                );
                                await widget.onRefresh?.call();
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (!hasDecision && team.canRecordPitConceptDecision) ...[
              const SizedBox(height: 14),
              const Divider(height: 1),
              const SizedBox(height: 14),
              if (isSharedSection) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'SHARED SECTION PROJECT',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5,
                        color: DefensysTokens.textSecondaryOf(context),
                      ),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.open_in_new, size: 14),
                      label: const Text(
                        'Section Workspace',
                        style: TextStyle(fontSize: 12),
                      ),
                      style: TextButton.styleFrom(
                        foregroundColor: DefensysTokens.maroonOf(context),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                      ),
                      onPressed: () async {
                        await Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => SectionConceptWorkspace(
                              projectId: _sectionProjectId!,
                            ),
                          ),
                        );
                        await widget.onRefresh?.call();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              ConceptVerdictFields(
                concepts: _conceptDecisions,
                enabled: canRecord,
                pit: true,
                onChanged: (value) => setState(() => _conceptDecisions = value),
              ),
              const SizedBox(height: 14),
              Text(
                isSingleProject
                    ? 'PROJECT VERDICT FEEDBACK / REMARKS'
                    : 'CONCEPT DECISION FEEDBACK / REMARKS',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                  color: DefensysTokens.textSecondaryOf(context),
                ),
              ),
              TextField(
                key: const ValueKey('pit-concept-remarks-input'),
                controller: _pitDecisionRemarksController,
                readOnly: !canRecord,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: isSingleProject
                      ? 'Enter verdict feedback, directives, or required revisions for this project...'
                      : 'Enter feedback, directives, or required revisions for this decision...',
                  hintStyle: TextStyle(
                    fontSize: 12,
                    color: DefensysTokens.textSecondaryOf(context),
                  ),
                  filled: true,
                  fillColor: DefensysTokens.surfaceHigherOf(context),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                      color: DefensysTokens.borderOf(context),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                      color: DefensysTokens.borderOf(context),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                      color: DefensysTokens.maroonOf(context),
                      width: 1.5,
                    ),
                  ),
                  contentPadding: const EdgeInsets.all(12),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: TactileButton.primary(
                  key: const ValueKey('submit-pit-concept-decision-btn'),
                  label: _isSubmittingPitDecision
                      ? (isSingleProject
                            ? 'Submitting Verdict...'
                            : 'Submitting Decision...')
                      : (isSingleProject
                            ? 'Submit Project Verdict'
                            : 'Submit Concept Decision'),
                  isLoading: _isSubmittingPitDecision,
                  onPressed: _isSubmittingPitDecision || !canRecord
                      ? null
                      : () => _confirmSubmitPitConceptDecision(team),
                  icon: const Icon(
                    Icons.check_circle_outline,
                    size: 16,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPanelistPitConceptCard(TeamData team) {
    final bool isSharedSection = _sectionProjectId != null;
    final bool isSingleProject =
        !isSharedSection && _conceptDecisions.length == 1;

    if (!team.hasPitConceptDecision) {
      return Card(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 1,
        color: DefensysTokens.surfaceHigherOf(context),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(
                Icons.info_outline,
                size: 20,
                color: DefensysTokens.textSecondaryOf(context),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isSingleProject
                      ? 'The official project verdict will be submitted by the Panel Chair or PIT Lead.'
                      : 'The official concept decision will be selected by the Panel Chair or PIT Lead.',
                  style: TextStyle(
                    fontSize: 12,
                    color: DefensysTokens.textPrimaryOf(context),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final d = team.pitConceptDecision;
    Color color;
    if (d == 'approved') {
      color = Colors.green.shade300;
    } else if (d == 'approved_with_revisions') {
      color = Colors.amber.shade300;
    } else {
      color = Colors.red.shade300;
    }

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: color, width: 1.5),
      ),
      elevation: 2,
      color: DefensysTokens.surfaceOf(context),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isSingleProject
                      ? Icons.gavel_rounded
                      : Icons.lightbulb_rounded,
                  size: 18,
                  color: DefensysTokens.maroon,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isSingleProject
                        ? 'Official Project Verdict'
                        : 'Official Concept Decision',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: DefensysTokens.maroonOf(context),
                    ),
                  ),
                ),
                _verdictStatusChip(team.pitConceptDecision!),
              ],
            ),
            if (team.pitSelectedTitle?.isNotEmpty == true) ...[
              const SizedBox(height: 8),
              Text(
                isSingleProject
                    ? 'Project Proposal: ${team.pitSelectedTitle}'
                    : 'Selected Project: ${team.pitSelectedTitle}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: DefensysTokens.textPrimaryOf(context),
                ),
              ),
            ],
            if (team.conceptWorkflow?['decided_by_name']
                    ?.toString()
                    .isNotEmpty ==
                true) ...[
              const SizedBox(height: 4),
              Text(
                'Recorded by: ${team.conceptWorkflow!['decided_by_name']}',
                style: TextStyle(
                  fontSize: 11,
                  color: DefensysTokens.textSecondaryOf(context),
                ),
              ),
            ],
            if (team.conceptWorkflow?['decision_remarks']
                    ?.toString()
                    .isNotEmpty ==
                true) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: DefensysTokens.surfaceHigherOf(context),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: DefensysTokens.borderOf(context)),
                ),
                child: Text(
                  team.conceptWorkflow!['decision_remarks'].toString(),
                  style: TextStyle(
                    fontSize: 12,
                    color: DefensysTokens.textPrimaryOf(context),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _confirmSubmitPitConceptDecision(TeamData team) async {
    if (!team.canRecordPitConceptDecision || _isSubmittingPitDecision) return;

    final bool isSharedSection = _sectionProjectId != null;
    final bool isSingleProject =
        !isSharedSection && _conceptDecisions.length == 1;

    final selectedApproved = _conceptDecisions
        .where(
          (c) =>
              c['decision'] == 'approved' ||
              c['decision'] == 'approved_with_revisions',
        )
        .toList();
    if (!isSingleProject && selectedApproved.length > 1) {
      showValidationToast(context, 'Select only one approved concept.');
      return;
    }
    final allHandled =
        _conceptDecisions.isNotEmpty &&
        _conceptDecisions.every(
          (c) => (c['decision']?.toString().isNotEmpty ?? false),
        );
    if (!allHandled) {
      showValidationToast(
        context,
        isSingleProject
            ? 'Select a verdict for this project proposal.'
            : 'Record a decision for every concept proposal.',
      );
      return;
    }

    final outcome = selectedApproved.isNotEmpty
        ? selectedApproved.first['decision']
        : 'for_redefense';
    final planError = conceptDecisionError(
      _conceptDecisions,
      '$outcome',
      requirePlan: true,
    );
    if (planError != null) {
      showValidationToast(context, planError);
      return;
    }
    final remarks = _pitDecisionRemarksController.text.trim();
    if (outcome != 'approved' && remarks.isEmpty) {
      showValidationToast(
        context,
        isSingleProject
            ? 'Record the required changes or directives for this verdict.'
            : 'Record the required changes or reason for another concept review.',
      );
      return;
    }

    final confirmed = await confirmLock(
      context,
      title: isSingleProject
          ? 'Confirm Project Verdict'
          : 'Confirm Concept Decision',
      message: isSingleProject
          ? '${team.name}: Submit official defense verdict for this project proposal?\n\nThis records the panel evaluation.'
          : '${team.name}: Submit official concept decision?\n\nThis records the approved project concept.',
      confirmLabel: isSingleProject ? 'Submit Verdict' : 'Submit Decision',
    );
    if (!confirmed || !mounted) return;

    await _submitPitConceptDecision(team);
  }

  Future<void> _submitPitConceptDecision(TeamData team) async {
    final bool isSingleProject =
        _sectionProjectId == null && _conceptDecisions.length == 1;
    setState(() => _isSubmittingPitDecision = true);
    showInfoToast(
      context,
      isSingleProject
          ? 'Recording project verdict...'
          : 'Recording concept decision...',
    );

    try {
      final httpClient = ref.read(authenticatedHttpClientProvider);
      final reviewToken = team.pitDecisionReviewToken;
      final remarks = _pitDecisionRemarksController.text.trim();

      final url = Uri.parse(
        '${ApiConfig.baseUrl}/repository/deliverables/concepts/?response_mode=team',
      );
      final payload = <String, dynamic>{
        'team_id': int.tryParse(team.teamId) ?? 0,
        'stage_label': team.defenseStage,
        'action': 'pit_decision',
        'review_token': reviewToken,
        'reason': remarks,
        'concepts': conceptDecisionsForOutcome(
          _conceptDecisions,
          _conceptDecisions.any(
                (c) => [
                  'approved',
                  'approved_with_revisions',
                ].contains(c['decision']),
              )
              ? 'approved'
              : 'for_redefense',
        ),
      };

      final response = await httpClient.post(
        url,
        headers: {'Content-Type': 'application/json'},
        body: json.encode(payload),
      );

      if (!mounted) return;
      dismissFeedbackToasts();
      setState(() => _isSubmittingPitDecision = false);

      if (response.statusCode == 200) {
        if (widget.onRefresh != null) {
          await widget.onRefresh!();
        }
        widget.onGradesSubmitted?.call();
      } else {
        showErrorToast(
          context,
          friendlyHttpErrorMessage(response.statusCode, response.body),
        );
      }
    } on SessionExpiredException {
      if (mounted) setState(() => _isSubmittingPitDecision = false);
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmittingPitDecision = false);
        dismissFeedbackToasts();
        showErrorToast(context, 'Error submitting decision: $e');
      }
    }
  }
}

class _CriteriaSectionGroup {
  final String sectionTitle;
  final List<Criterion> criteria;

  _CriteriaSectionGroup(this.sectionTitle, this.criteria);
}
