import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../config/api_config.dart';
import '../network/authenticated_client.dart';
import '../app/data_refresh_provider.dart';

final gradeCenterProvider =
    NotifierProvider<GradeCenterNotifier, GradeCenterState>(
      GradeCenterNotifier.new,
    );

class GradeGroupCompletionReadiness {
  const GradeGroupCompletionReadiness({
    required this.totalTeams,
    required this.readyTeams,
    required this.canComplete,
    this.isComplete = false,
    this.incompleteTeams = const [],
    this.redefenseTeams = const [],
    this.revisionTeams = const [],
    this.failingTeams = const [],
    this.cohortTeams = const [],
    this.panelCompleteCount,
    this.adviserCompleteCount,
    this.adviserEnabled,
    this.peerCompleteCount,
    this.peerEnabled,
    this.verdictCompleteCount,
    this.postDeliverablesCompleteCount,
    this.failureCandidates = const [],
    this.completionToken,
    this.completionBlocker,
    this.onApproved,
  });

  final int totalTeams;
  final int readyTeams;
  final bool canComplete, isComplete;
  final List<Map<String, dynamic>> incompleteTeams,
      redefenseTeams,
      revisionTeams,
      failingTeams,
      cohortTeams;
  final int? panelCompleteCount;
  final int? adviserCompleteCount;
  final bool? adviserEnabled;
  final int? peerCompleteCount;
  final bool? peerEnabled;
  final int? verdictCompleteCount;
  final int? postDeliverablesCompleteCount;
  final List<Map<String, dynamic>> failureCandidates;
  final String? completionToken;
  final String? completionBlocker;
  final void Function(Map<String, dynamic>)? onApproved;
}

class GradeCenterState {
  final bool isCheckingCompletion;
  final bool isLoading;
  final bool isSaving;
  final bool isRefreshingGrade;
  final List<Map<String, dynamic>> grades;
  final List<String> yearLevels;
  final List<String> statuses;
  final List<Map<String, dynamic>> scopes;
  final Map<String, dynamic> counts;
  final Map<String, dynamic>? activeSemester;
  final Map<String, Map<String, dynamic>> groupSettings;
  final List<Map<String, dynamic>> capstoneStages;
  final List<Map<String, dynamic>> pitEvents;
  final List<Map<String, dynamic>> historySemesters;
  final String historySemester;
  final Map<String, dynamic> capstoneWorkspace;
  final List<Map<String, dynamic>> capstonePhases;
  final Map<String, dynamic> phaseStatistics;
  final String search;
  final String yearLevel;
  final String status;
  final String scope;
  final String? error;
  final String? message;
  final List<Map<String, dynamic>> incompleteTeams;

  const GradeCenterState({
    this.isCheckingCompletion = false,
    this.isLoading = false,
    this.isSaving = false,
    this.isRefreshingGrade = false,
    this.grades = const [],
    this.yearLevels = const [],
    this.statuses = const [],
    this.scopes = const [],
    this.counts = const {},
    this.activeSemester,
    this.groupSettings = const {},
    this.capstoneStages = const [],
    this.pitEvents = const [],
    this.historySemesters = const [],
    this.historySemester = '',
    this.capstoneWorkspace = const {},
    this.capstonePhases = const [],
    this.phaseStatistics = const {},
    this.search = '',
    this.yearLevel = '',
    this.status = '',
    this.scope = '',
    this.error,
    this.message,
    this.incompleteTeams = const [],
  });

  GradeCenterState copyWith({
    bool? isCheckingCompletion,
    bool? isLoading,
    bool? isSaving,
    bool? isRefreshingGrade,
    List<Map<String, dynamic>>? grades,
    List<String>? yearLevels,
    List<String>? statuses,
    List<Map<String, dynamic>>? scopes,
    Map<String, dynamic>? counts,
    Map<String, dynamic>? activeSemester,
    Map<String, Map<String, dynamic>>? groupSettings,
    List<Map<String, dynamic>>? capstoneStages,
    List<Map<String, dynamic>>? pitEvents,
    List<Map<String, dynamic>>? historySemesters,
    String? historySemester,
    Map<String, dynamic>? capstoneWorkspace,
    List<Map<String, dynamic>>? capstonePhases,
    Map<String, dynamic>? phaseStatistics,
    String? search,
    String? yearLevel,
    String? status,
    String? scope,
    String? error,
    String? message,
    List<Map<String, dynamic>>? incompleteTeams,
    bool clearActiveSemester = false,
    bool clearError = false,
    bool clearMessage = false,
    bool clearIncompleteTeams = false,
  }) {
    return GradeCenterState(
      isCheckingCompletion: isCheckingCompletion ?? this.isCheckingCompletion,
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      isRefreshingGrade: isRefreshingGrade ?? this.isRefreshingGrade,
      grades: grades ?? this.grades,
      yearLevels: yearLevels ?? this.yearLevels,
      statuses: statuses ?? this.statuses,
      scopes: scopes ?? this.scopes,
      counts: counts ?? this.counts,
      activeSemester: clearActiveSemester
          ? null
          : activeSemester ?? this.activeSemester,
      groupSettings: groupSettings ?? this.groupSettings,
      capstoneStages: capstoneStages ?? this.capstoneStages,
      pitEvents: pitEvents ?? this.pitEvents,
      historySemesters: historySemesters ?? this.historySemesters,
      historySemester: historySemester ?? this.historySemester,
      capstoneWorkspace: capstoneWorkspace ?? this.capstoneWorkspace,
      capstonePhases: capstonePhases ?? this.capstonePhases,
      phaseStatistics: phaseStatistics ?? this.phaseStatistics,
      search: search ?? this.search,
      yearLevel: yearLevel ?? this.yearLevel,
      status: status ?? this.status,
      scope: scope ?? this.scope,
      error: clearError ? null : error ?? this.error,
      message: clearMessage ? null : message ?? this.message,
      incompleteTeams: clearIncompleteTeams
          ? const []
          : incompleteTeams ?? this.incompleteTeams,
    );
  }

  GradeCenterState forPhase(Map<String, dynamic> phase) {
    final payload = Map<String, dynamic>.from(phase['payload'] as Map);
    List<Map<String, dynamic>> rows(String key) => (payload[key] as List? ?? [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    final settings = payload['group_settings'] as Map? ?? {};
    final phaseSemester = Map<String, dynamic>.from(
      payload['active_semester'] as Map? ?? {},
    );
    // The selected phase's rows live at the top level; other phases carry
    // summary rows (completion flags and verdicts) for their stage cards.
    final current =
        payload['shared_with_top_level'] == true ||
        activeSemester?['id'] == phaseSemester['id'];
    return copyWith(
      grades: current ? grades : rows('grades'),
      capstoneStages: current ? capstoneStages : rows('capstone_stages'),
      capstonePhases: [],
      phaseStatistics: current
          ? phaseStatistics
          : Map<String, dynamic>.from(
              payload['phase_statistics'] as Map? ?? {},
            ),
      activeSemester: current ? activeSemester : phaseSemester,
      groupSettings: current
          ? groupSettings
          : {
              for (final entry in settings.entries)
                '${entry.key}': Map<String, dynamic>.from(entry.value as Map),
            },
      counts: current
          ? counts
          : Map<String, dynamic>.from(payload['counts'] as Map? ?? {}),
      capstoneWorkspace: {
        ...capstoneWorkspace,
        'phase_semester_id': phase['semester_id'],
        'read_only': phase['read_only'],
      },
    );
  }
}

class GradeCenterNotifier extends Notifier<GradeCenterState> {
  final _completionApprovals = <String, Map<String, dynamic>>{};
  int _fetchVersion = 0;
  static String get baseUrl => ApiConfig.gradeCenterUrl;

  Uri _managementUri(String path) => Uri.parse('$baseUrl/$path').replace(
    queryParameters: {
      'workspace': 'operations',
      if (state.activeSemester?['id'] != null)
        'semester_id': '${state.activeSemester!['id']}',
    },
  );

  Future<void> selectCapstoneWorkspace(
    String view,
    String batch,
    String semester,
  ) {
    _fetchVersion++;
    _completionApprovals.clear();
    state = state.copyWith(
      grades: [],
      capstoneStages: [],
      capstonePhases: [],
      groupSettings: {},
      historySemester: '',
      capstoneWorkspace: {
        ...state.capstoneWorkspace,
        'view': view,
        'batch_id': batch,
        'phase_semester_id': semester,
      },
    );
    return fetchGrades(scope: 'capstone', historySemester: '');
  }

  @override
  GradeCenterState build() {
    ref.onDispose(() => _fetchVersion++);
    return const GradeCenterState();
  }

  Future<void> fetchGrades({
    String? historySemester,
    String? search,
    String? yearLevel,
    String? status,
    String? scope,
    String? successMessage,
  }) async {
    final nextSearch = search ?? state.search;
    final nextYearLevel = yearLevel ?? state.yearLevel;
    final nextStatus = status ?? state.status;
    final nextScope = scope ?? state.scope;

    if (historySemester == null &&
        state.isLoading &&
        nextSearch == state.search &&
        nextYearLevel == state.yearLevel &&
        nextStatus == state.status &&
        nextScope == state.scope &&
        successMessage == null) {
      return;
    }
    final version = ++_fetchVersion;

    state = state.copyWith(
      isLoading: state.grades.isEmpty,
      isSaving: false,
      search: nextSearch,
      yearLevel: nextYearLevel,
      status: nextStatus,
      scope: nextScope,
      historySemester: historySemester,
      clearError: true,
      clearMessage: true,
    );

    try {
      final queryParameters = <String, String>{
        'workspace': 'operations',
        if (nextScope == 'capstone') ...{
          'include_phases': '1',
          'capstone_view': '${state.capstoneWorkspace['view'] ?? 'ongoing'}',
          if ('${state.capstoneWorkspace['batch_id'] ?? ''}'.isNotEmpty)
            'batch_id': '${state.capstoneWorkspace['batch_id']}',
        },
        if (state.historySemester.isNotEmpty)
          'semester_id': state.historySemester,
        if (nextSearch.trim().isNotEmpty) 'search': nextSearch.trim(),
        if (nextYearLevel.isNotEmpty) 'year_level': nextYearLevel,
        if (nextStatus.isNotEmpty) 'status': nextStatus,
      };
      if (nextScope.isNotEmpty) {
        queryParameters['scope'] = nextScope;
      }
      final uri = Uri.parse(baseUrl).replace(queryParameters: queryParameters);
      final response = await _client
          .get(uri)
          .timeout(const Duration(seconds: 30));
      if (!ref.mounted || version != _fetchVersion) return;

      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        _applyPayload(payload, successMessage: successMessage);
        return;
      }

      state = state.copyWith(
        isLoading: false,
        isSaving: false,
        error: _errorFromResponse(response),
      );
    } on TimeoutException {
      if (!ref.mounted || version != _fetchVersion) return;
      _client.discardPendingReads();
      state = state.copyWith(
        isLoading: false,
        isSaving: false,
        error:
            'The Grade Center took too long to refresh. Please try refreshing again.',
      );
    } catch (e) {
      if (!ref.mounted || version != _fetchVersion) return;
      state = state.copyWith(
        isLoading: false,
        isSaving: false,
        error: 'Connection error: $e',
      );
    }
  }

  /// Fetches one grade row (rebuilds peer aggregates on the server) and merges into state.
  Future<bool> refreshGrade(int gradeId) async {
    state = state.copyWith(isRefreshingGrade: true, clearError: true);

    try {
      final response = await _client.get(
        Uri.parse(
          '$baseUrl/$gradeId/',
        ).replace(queryParameters: {'workspace': 'operations'}),
      );

      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        final grade = payload['grade'];
        if (grade is Map) {
          final updated = Map<String, dynamic>.from(grade);
          state = state.copyWith(
            isRefreshingGrade: false,
            grades: _mergeGradeIntoList(state.grades, updated),
            clearError: true,
          );
          return true;
        }
        state = state.copyWith(isRefreshingGrade: false);
        return false;
      }

      state = state.copyWith(
        isRefreshingGrade: false,
        error: _errorFromResponse(response),
      );
      return false;
    } catch (e) {
      state = state.copyWith(
        isRefreshingGrade: false,
        error: 'Connection error: $e',
      );
      return false;
    }
  }

  Future<bool> syncGrades() async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _client.post(
        Uri.parse(
          '$baseUrl/sync/',
        ).replace(queryParameters: {'workspace': 'operations'}),
      );

      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        final sync = payload['sync'] is Map
            ? Map<String, dynamic>.from(payload['sync'])
            : const <String, dynamic>{};
        _applyPayload(
          payload,
          successMessage:
              'Grade rows synced. Created ${sync['created'] ?? 0}, updated ${sync['updated'] ?? 0}.',
        );
        return true;
      }

      state = state.copyWith(
        isSaving: false,
        error: _errorFromResponse(response),
      );
      return false;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return false;
    }
  }

  Future<bool> updateGrade(int gradeId, Map<String, dynamic> payload) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _client.patch(
        _managementUri('$gradeId/'),

        body: jsonEncode(payload),
      );

      if (response.statusCode == 200) {
        await fetchGrades(successMessage: 'Grade scores updated.');
        _markDependentDataChanged();
        return true;
      }

      state = state.copyWith(
        isSaving: false,
        error: _errorFromResponse(response),
      );
      return false;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return false;
    }
  }

  Future<Map<String, dynamic>> correctionDetails(int gradeId) async {
    final response = await _client.get(_managementUri('$gradeId/corrections/'));
    if (response.statusCode != 200) {
      throw Exception(_errorFromResponse(response));
    }
    return Map<String, dynamic>.from(jsonDecode(response.body));
  }

  Future<Map<String, dynamic>> correctGrade(
    int gradeId,
    Map<String, dynamic> payload,
  ) async {
    final response = await _client.post(
      _managementUri('$gradeId/corrections/'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(payload),
    );
    if (response.statusCode != 200) {
      throw Exception(_errorFromResponse(response));
    }
    final result = Map<String, dynamic>.from(jsonDecode(response.body));
    if (payload['preview'] != true) {
      await fetchGrades(
        successMessage: result['status'] == 'pending'
            ? 'Amendment requested. Review and approve it in correction history.'
            : 'Grade correction recorded.',
      );
      await refreshGrade(gradeId);
      _markDependentDataChanged();
    }
    return result;
  }

  Future<bool> publishGrade(int gradeId) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _client.post(_managementUri('$gradeId/publish/'));

      if (response.statusCode == 200) {
        await fetchGrades(
          successMessage: 'Grade published and team result updated.',
        );
        _markDependentDataChanged();
        return true;
      }

      state = state.copyWith(
        isSaving: false,
        error: _errorFromResponse(response),
      );
      return false;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return false;
    }
  }

  Future<GradeGroupCompletionReadiness> checkGroupCompletion({
    required String scope,
    required String stageLabel,
  }) async {
    final approvalKey = '$scope|${stageLabel.trim()}';
    _completionApprovals.remove(approvalKey);
    state = state.copyWith(isCheckingCompletion: true);
    try {
      final response = await _client
          .get(
            Uri.parse('$baseUrl/group-settings/').replace(
              queryParameters: {
                'workspace': 'operations',
                if (state.activeSemester?['id'] != null)
                  'semester_id': '${state.activeSemester!['id']}',
                'scope': scope,
                'stage_label': stageLabel,
              },
            ),
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        throw Exception(_errorFromResponse(response));
      }
      final payload = Map<String, dynamic>.from(jsonDecode(response.body));
      List<Map<String, dynamic>> teams(String key) => (payload[key] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      int? optInt(String key) =>
          payload[key] is num ? (payload[key] as num).toInt() : null;
      bool? optBool(String key) =>
          payload[key] is bool ? payload[key] as bool : null;

      return GradeGroupCompletionReadiness(
        totalTeams: (payload['grading_total_team_count'] as num).toInt(),
        readyTeams:
            ((payload['completion_ready_team_count'] ??
                        payload['grading_ready_team_count'])
                    as num)
                .toInt(),
        canComplete: payload['can_complete'] == true,
        isComplete: payload['is_officially_complete'] == true,
        incompleteTeams: teams('incomplete_teams'),
        redefenseTeams: teams('redefense_teams'),
        revisionTeams: payload.containsKey('revision_teams')
            ? teams('revision_teams')
            : const [],
        failingTeams: teams('failing_teams'),
        cohortTeams: payload.containsKey('cohort_teams')
            ? teams('cohort_teams')
            : const [],
        panelCompleteCount: optInt('panel_complete_count'),
        adviserCompleteCount: optInt('adviser_complete_count'),
        adviserEnabled: optBool('adviser_enabled'),
        peerCompleteCount: optInt('peer_complete_count'),
        peerEnabled: optBool('peer_enabled'),
        verdictCompleteCount: optInt('verdict_complete_count'),
        postDeliverablesCompleteCount: optInt(
          'post_deliverables_complete_count',
        ),
        failureCandidates: payload.containsKey('failure_candidates')
            ? teams('failure_candidates')
            : const [],
        completionToken: payload['completion_token']?.toString(),
        completionBlocker: payload['completion_blocker']?.toString(),
        onApproved: (approval) => _completionApprovals[approvalKey] = approval,
      );
    } on TimeoutException {
      _client.discardPendingReads();
      throw Exception('The grading check took too long. Please try again.');
    } finally {
      state = state.copyWith(isCheckingCompletion: false);
    }
  }

  Future<bool> updateGroupSettings({
    required String scope,
    required String stageLabel,
    bool? isOfficiallyComplete,
    bool? peerGradingEnabled,
  }) async {
    if (state.capstoneWorkspace['read_only'] == true ||
        state.activeSemester?['is_active'] == false) {
      state = state.copyWith(error: 'This phase is read-only.');
      return false;
    }
    if (isOfficiallyComplete == null && peerGradingEnabled == null) {
      return true;
    }
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
      clearIncompleteTeams: true,
    );
    try {
      final body = <String, dynamic>{'scope': scope, 'stage_label': stageLabel};
      if (isOfficiallyComplete != null) {
        body['is_officially_complete'] = isOfficiallyComplete;
        final approval = _completionApprovals.remove(
          '$scope|${stageLabel.trim()}',
        );
        if (isOfficiallyComplete && approval != null) body.addAll(approval);
      }
      if (peerGradingEnabled != null) {
        body['peer_grading_enabled'] = peerGradingEnabled;
      }
      final response = await _client
          .patch(_managementUri('group-settings/'), body: jsonEncode(body))
          .timeout(const Duration(seconds: 90));
      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        final merged = Map<String, Map<String, dynamic>>.from(
          state.groupSettings,
        );
        final updated = payload['group_settings'];
        if (updated is Map) {
          for (final entry in updated.entries) {
            if (entry.value is Map) {
              merged[entry.key.toString()] = Map<String, dynamic>.from(
                entry.value as Map,
              );
            }
          }
        }
        var message = 'Event settings updated.';
        final autoPublish = payload['auto_publish'] ?? payload['auto_finalize'];
        if (autoPublish is Map && isOfficiallyComplete == true) {
          final readyCount =
              autoPublish['ready_for_archive_count'] ??
              autoPublish['published_count'];
          if (readyCount is int && readyCount > 0) {
            message =
                'Event marked officially complete. $readyCount passed team(s) are ready to archive in Project Archive.';
          } else if (scope == 'pit' || scope == 'capstone') {
            message =
                'Stage marked officially complete. Passed teams with complete scores are ready to archive in Project Archive.';
          }
        }
        state = state.copyWith(
          isSaving: false,
          groupSettings: merged,
          message: message,
          clearError: true,
          clearIncompleteTeams: true,
        );
        if (isOfficiallyComplete == true &&
            (payload['auto_publish'] != null ||
                payload['auto_finalize'] != null)) {
          await fetchGrades(
            scope: state.scope.isNotEmpty ? state.scope : scope,
            successMessage: message,
          );
        }
        return true;
      }
      state = state.copyWith(
        isSaving: false,
        error: _errorFromResponse(response),
        incompleteTeams: _incompleteTeamsFromResponse(response),
      );
      return false;
    } on TimeoutException {
      state = state.copyWith(
        isSaving: false,
        error:
            'The server has not confirmed the update. Refresh the Grade Center to check its status before trying again.',
      );
      return false;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return false;
    }
  }

  List<Map<String, dynamic>> _incompleteTeamsFromResponse(
    http.Response response,
  ) {
    try {
      final data = jsonDecode(response.body);
      if (data is! Map) {
        return const [];
      }
      final raw = data['incomplete_teams'];
      if (raw is! List) {
        return const [];
      }
      return raw
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  void clearIncompleteTeams() {
    state = state.copyWith(clearIncompleteTeams: true);
  }

  /// Admin-only: toggles stored on the active semester (Capstone peer / adviser).
  Future<bool> updateCapstoneEvaluationSettings({
    bool? peerEvaluationEnabled,
    bool? adviserGradingEnabled,
  }) async {
    if (peerEvaluationEnabled == null && adviserGradingEnabled == null) {
      return true;
    }
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );
    try {
      final body = <String, dynamic>{};
      if (peerEvaluationEnabled != null) {
        body['capstone_peer_evaluation_enabled'] = peerEvaluationEnabled;
      }
      if (adviserGradingEnabled != null) {
        body['capstone_adviser_grading_enabled'] = adviserGradingEnabled;
      }
      final response = await _client.patch(
        _managementUri('evaluation-settings/'),

        body: jsonEncode(body),
      );
      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        final sem = payload['active_semester'];
        state = state.copyWith(
          isSaving: false,
          activeSemester: sem is Map
              ? Map<String, dynamic>.from(sem)
              : state.activeSemester,
          clearActiveSemester: sem == null,
          message: 'Capstone evaluation settings updated.',
          clearError: true,
        );
        return true;
      }
      state = state.copyWith(
        isSaving: false,
        error: _errorFromResponse(response),
      );
      return false;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return false;
    }
  }

  /// Submit the official outcome independently of numeric grading.
  Future<bool> submitVerdict(
    int gradeId, {
    required String verdict,
    String? remarks,
    String? revisionDeadline,
    bool redefenseVerificationRequired = false,
    List<Map<String, dynamic>>? conceptDecisions,
    bool replacementConceptsRequired = false,
  }) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );
    try {
      final body = <String, dynamic>{
        'verdict': verdict,
        'redefense_verification_required': redefenseVerificationRequired,
        if (conceptDecisions != null) 'concept_decisions': conceptDecisions,
        'replacement_concepts_required': replacementConceptsRequired,
        if (remarks != null) 'verdict_remarks': remarks,
        if (revisionDeadline != null) 'revision_deadline': revisionDeadline,
      };
      final response = await _client.patch(
        _managementUri('$gradeId/verdict/'),
        body: jsonEncode(body),
      );
      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        if (payload['grade'] is Map) {
          final updated = Map<String, dynamic>.from(payload['grade'] as Map);
          state = state.copyWith(
            isSaving: false,
            grades: _mergeGradeIntoList(state.grades, updated),
            message: 'Defense verdict submitted successfully.',
            clearError: true,
          );
        } else {
          _applyPayload(
            payload,
            successMessage: 'Defense verdict submitted successfully.',
          );
        }
        return true;
      }
      state = state.copyWith(
        isSaving: false,
        error: _errorFromResponse(response),
      );
      return false;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return false;
    }
  }

  void _markDependentDataChanged() {
    ref.read(dataRefreshProvider.notifier).markChanged(const [
      DataArea.dashboard,
      DataArea.analytics,
      DataArea.teams,
      DataArea.scheduler,
      DataArea.defenseBoard,
      DataArea.deliverables,
      DataArea.adviserGrades,
      DataArea.documenter,
      DataArea.audit,
    ]);
  }

  Future<bool> applyDefenseWorkflow(
    int gradeId,
    Map<String, dynamic> action,
  ) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );
    try {
      final response = await _client.post(
        _managementUri('$gradeId/workflow/'),
        body: jsonEncode(action),
      );
      if (response.statusCode != 200) {
        state = state.copyWith(
          isSaving: false,
          error: _errorFromResponse(response),
        );
        return false;
      }
      _applyPayload(
        Map<String, dynamic>.from(jsonDecode(response.body)),
        successMessage: 'Defense workflow updated.',
      );
      _markDependentDataChanged();
      return true;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return false;
    }
  }

  Future<Map<String, dynamic>?> readHistoricalGrade(int gradeId) async {
    try {
      final response = await _client.get(_managementUri('$gradeId/'));
      if (response.statusCode != 200) return null;
      final payload = Map<String, dynamic>.from(jsonDecode(response.body));
      return payload['grade'] is Map
          ? Map<String, dynamic>.from(payload['grade'])
          : null;
    } catch (_) {
      return null;
    }
  }

  AuthenticatedHttpClient get _client =>
      ref.read(authenticatedHttpClientProvider);

  void _applyPayload(Map<String, dynamic> payload, {String? successMessage}) {
    state = state.copyWith(
      isLoading: false,
      isSaving: false,
      grades: _readMapList(payload['grades']),
      capstoneWorkspace: payload['capstone_workspace'] is Map
          ? Map<String, dynamic>.from(payload['capstone_workspace'])
          : const {},
      yearLevels: _readStringList(payload['year_levels']),
      statuses: _readStringList(payload['statuses']),
      scopes: _readMapList(payload['scopes']),
      counts: payload['counts'] is Map
          ? Map<String, dynamic>.from(payload['counts'])
          : state.counts,
      activeSemester: payload['active_semester'] is Map
          ? Map<String, dynamic>.from(payload['active_semester'])
          : null,
      clearActiveSemester: payload['active_semester'] == null,
      groupSettings: _readGroupSettings(payload['group_settings']),
      capstoneStages: _readMapList(payload['capstone_stages']),
      capstonePhases: _readMapList(payload['capstone_phases']),
      phaseStatistics: payload['phase_statistics'] is Map
          ? Map<String, dynamic>.from(payload['phase_statistics'])
          : const {},
      pitEvents: _readMapList(payload['pit_events']),
      historySemesters: _readMapList(payload['history_semesters']),
      message: successMessage,
      clearError: true,
    );
  }

  Map<String, Map<String, dynamic>> _readGroupSettings(dynamic value) {
    if (value is! Map) {
      return {};
    }
    final result = <String, Map<String, dynamic>>{};
    for (final entry in value.entries) {
      if (entry.value is Map) {
        result[entry.key.toString()] = Map<String, dynamic>.from(
          entry.value as Map,
        );
      }
    }
    return result;
  }

  List<Map<String, dynamic>> _readMapList(dynamic value) {
    if (value is! List) {
      return [];
    }
    return value
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  List<String> _readStringList(dynamic value) {
    if (value is! List) {
      return [];
    }
    return value.map((item) => item.toString()).toList();
  }

  List<Map<String, dynamic>> _mergeGradeIntoList(
    List<Map<String, dynamic>> grades,
    Map<String, dynamic> updated,
  ) {
    final updatedId = updated['id'];
    var found = false;
    final merged = grades.map((grade) {
      if (grade['id'] == updatedId ||
          grade['id']?.toString() == updatedId?.toString()) {
        found = true;
        return updated;
      }
      return grade;
    }).toList();
    if (!found) {
      merged.add(updated);
    }
    return merged;
  }

  String _errorFromResponse(http.Response response) {
    try {
      final data = jsonDecode(response.body);
      if (data is Map) {
        if (data['detail'] != null) {
          return data['detail'].toString();
        }
        if (data.isNotEmpty) {
          final firstValue = data.values.first;
          if (firstValue is List && firstValue.isNotEmpty) {
            return firstValue.first.toString();
          }
          return firstValue.toString();
        }
      }
    } catch (_) {
      return 'Request failed. Status: ${response.statusCode}';
    }

    return 'Request failed. Status: ${response.statusCode}';
  }
}
