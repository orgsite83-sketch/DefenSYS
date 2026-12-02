import 'dart:convert';
import 'template_configuration.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../config/api_config.dart';
import '../network/authenticated_client.dart';
import '../app/data_refresh_provider.dart';
import '../session/session_expired.dart';

final defenseStagesProvider =
    NotifierProvider<DefenseStagesNotifier, DefenseStagesState>(
      DefenseStagesNotifier.new,
    );

class DefenseStagesState {
  final bool isLoading;
  final bool isSaving;
  final List<Map<String, dynamic>> stages;
  final List<Map<String, dynamic>> activeStages;
  final List<Map<String, dynamic>> sequenceStages;
  List<Map<String, dynamic>> get pipelineStages =>
      sequenceStages.isEmpty
          ? stages.where((stage) => stage['history_read_only'] != true).toList()
          : sequenceStages;
  final Map<String, dynamic> counts;
  final List<Map<String, dynamic>> phaseGroups;
  final Map<String, dynamic> capstoneHistory;
  final String historyScope, historyIntake, historyPhase, historyStage;
  final String? error;
  final String? message;

  /// The last read of the list failed, so [stages] may be out of date. Other
  /// errors (a rejected save) leave the list current and do not set this.
  final bool loadFailed;
  bool get hasStaleData =>
      loadFailed && (stages.isNotEmpty || phaseGroups.isNotEmpty);

  const DefenseStagesState({
    this.isLoading = false,
    this.isSaving = false,
    this.stages = const [],
    this.activeStages = const [],
    this.sequenceStages = const [],
    this.counts = const {},
    this.phaseGroups = const [],
    this.capstoneHistory = const {},
    this.historyScope = 'active',
    this.historyIntake = '',
    this.historyPhase = '',
    this.historyStage = '',
    this.error,
    this.message,
    this.loadFailed = false,
  });

  DefenseStagesState copyWith({
    bool? isLoading,
    bool? isSaving,
    List<Map<String, dynamic>>? stages,
    List<Map<String, dynamic>>? activeStages,
    List<Map<String, dynamic>>? sequenceStages,
    Map<String, dynamic>? counts,
    List<Map<String, dynamic>>? phaseGroups,
    Map<String, dynamic>? capstoneHistory,
    String? historyScope,
    String? historyIntake,
    String? historyPhase,
    String? historyStage,
    String? error,
    String? message,
    bool? loadFailed,
    bool clearError = false,
    bool clearMessage = false,
  }) {
    return DefenseStagesState(
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      stages: stages ?? this.stages,
      activeStages: activeStages ?? this.activeStages,
      sequenceStages: sequenceStages ?? this.sequenceStages,
      counts: counts ?? this.counts,
      phaseGroups: phaseGroups ?? this.phaseGroups,
      capstoneHistory: capstoneHistory ?? this.capstoneHistory,
      historyScope: historyScope ?? this.historyScope,
      historyIntake: historyIntake ?? this.historyIntake,
      historyPhase: historyPhase ?? this.historyPhase,
      historyStage: historyStage ?? this.historyStage,
      error: clearError ? null : error ?? this.error,
      message: clearMessage ? null : message ?? this.message,
      loadFailed: loadFailed ?? this.loadFailed,
    );
  }
}

class DefenseStagesNotifier extends Notifier<DefenseStagesState> {
    static String get baseUrl => ApiConfig.defenseStagesUrl;
  int _fetchVersion = 0;

  /// Pause before the single retry of a read that failed to reach the server.
  static Duration retryDelay = const Duration(milliseconds: 800);

  @override
  DefenseStagesState build() {
    ref.onDispose(() => _fetchVersion++);
    return const DefenseStagesState();
  }

  Future<void> fetchStages({String? successMessage,
    String? scope,
    String? intake,
    String? phase,
    String? stage,}) async {
    final version = ++_fetchVersion;
    state = state.copyWith(
      historyScope: scope,
      historyIntake: intake,
      historyPhase: phase,
      historyStage: stage,
      isLoading: true,
      isSaving: false,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _getWithRetry(
        version,
        Uri.parse('$baseUrl/').replace(
          queryParameters: {
            'scope': state.historyScope,
            if (state.historyScope == 'history') ...{
              if (state.historyIntake.isNotEmpty)
                'intake_id': state.historyIntake,
              if (state.historyPhase.isNotEmpty) 'phase': state.historyPhase,
              if (state.historyStage.isNotEmpty)
                'stage_key': state.historyStage,
            },
          },
        ),
      );
      if (!ref.mounted ||version != _fetchVersion) return;

      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        _applyPayload(payload, successMessage: successMessage);
        return;
      }

      state = state.copyWith(
        isLoading: false,
        isSaving: false,
        error: _errorFromResponse(response),
        loadFailed: true,
      );
    } catch (e) {
      if (!ref.mounted || version != _fetchVersion) return;
      state = state.copyWith(
        isLoading: false,
        isSaving: false,
        error: 'Connection error: $e',
        loadFailed: true,
      );
    }
  }

  /// One retry, only for reads that never got a usable answer (the server was
  /// unreachable or briefly unavailable). Sessions and 4xx answers are final,
  /// and a read superseded by a newer fetch is not retried.
  Future<http.Response> _getWithRetry(int version, Uri uri) async {
    http.Response? first;
    Object? failure;
    try {
      first = await _client.get(uri);
      if (!_isTransient(first.statusCode)) return first;
    } on SessionExpiredException {
      rethrow;
    } on SessionRefreshUnavailableException {
      rethrow;
    } catch (e) {
      failure = e;
    }
    await Future<void>.delayed(retryDelay);
    if (!ref.mounted || version != _fetchVersion) {
      if (first != null) return first;
      throw failure!;
    }
    return _client.get(uri);
  }

  bool _isTransient(int statusCode) =>
      statusCode == 502 || statusCode == 503 || statusCode == 504;

  Future<int?> addStage(Map<String, dynamic> payload) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    final cleanedPayload = Map<String, dynamic>.from(payload);
    if (cleanedPayload['deliverables'] is List) {
      cleanedPayload['deliverables'] = (cleanedPayload['deliverables'] as List).map((d) {
        if (d is Map) {
          final copy = Map<String, dynamic>.from(d);
          copy.removeWhere((key, _) => key.startsWith('_'));
          return copy;
        }
        return d;
      }).toList();
    }

    try {
      final response = await saveTemplateConfiguration(_client, 'POST',
        Uri.parse('$baseUrl/'), {...cleanedPayload, '_templateDrafts': payload['_templateDrafts']});

      if (response.statusCode == 201) {
        final data = jsonDecode(response.body);
        final newId = data is Map ? _asInt(data['stage']?['id']) : null;
        _applyPayload(
          Map<String, dynamic>.from(jsonDecode(response.body)),
          successMessage: 'Defense stage added.',
        );
        _markDependentDataChanged();
        return newId;
      }

      state = state.copyWith(
        isSaving: false,
        error: _errorFromResponse(response),
      );
      return null;
    } on TemplateSelectionException catch (e) {
      state = state.copyWith(isSaving: false, error: e.message);
      return null;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return null;
    }
  }

  Future<bool> updateStage(int stageId, Map<String, dynamic> payload) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    final cleanedPayload = Map<String, dynamic>.from(payload);
    if (cleanedPayload['deliverables'] is List) {
      cleanedPayload['deliverables'] = (cleanedPayload['deliverables'] as List).map((d) {
        if (d is Map) {
          final copy = Map<String, dynamic>.from(d);
          copy.removeWhere((key, _) => key.startsWith('_'));
          return copy;
        }
        return d;
      }).toList();
    }

    try {
      final response = await saveTemplateConfiguration(_client, 'PATCH',
        Uri.parse('$baseUrl/$stageId/'), {...cleanedPayload, '_templateDrafts': payload['_templateDrafts']});

      if (response.statusCode == 200) {
        _applyPayload(
          Map<String, dynamic>.from(jsonDecode(response.body)),
          successMessage: 'Defense stage updated.',
        );
        _markDependentDataChanged();
        return true;
      }

      state = state.copyWith(
        isSaving: false,
        error: _errorFromResponse(response),
      );
      return false;
    } on TemplateSelectionException catch (e) {
      state = state.copyWith(isSaving: false, error: e.message);
      return false;
    } catch (e) {
      state = state.copyWith(isSaving: false, error: 'Connection error: $e');
      return false;
    }
  }

  Future<Map<String, dynamic>?> fetchStageDetail(
    int stageId, {
    int? semesterId,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/$stageId/').replace(
        queryParameters:
            semesterId != null ? {'semester_id': '$semesterId'} : null,
      );
      final response = await _client.get(uri);
      if (response.statusCode == 200) {
        return Map<String, dynamic>.from(jsonDecode(response.body));
      }
      state = state.copyWith(error: _errorFromResponse(response));
    } catch (e) {
      state = state.copyWith(error: 'Connection error: $e');
    }
    return null;
  }

  Future<bool> updateGradingConfig(
    int stageId,
    int semesterId,
    Map<String, dynamic> weights,
  ) async {
    state = state.copyWith(isSaving: true, clearError: true, clearMessage: true,);
    try {
      final response = await _client.patch(
        Uri.parse('$baseUrl/$stageId/grading-config/?semester_id=$semesterId'),
        
        body: jsonEncode(weights),
      );
      if (response.statusCode == 200) {
        state = state.copyWith(
          isSaving: false,
          message: 'Grade weights updated.',
        );
        _markDependentDataChanged();
        ref.read(dataRefreshProvider.notifier).markChanged(const [
          DataArea.defenseStages,
        ]);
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

  Future<bool> reorderStages(
    List<int> orderedStageIds, {
    String? endorsedTeamsAction,
    int? resetStageId,
  }) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final body = <String, dynamic>{'stage_ids': orderedStageIds};
      if (endorsedTeamsAction != null) {
        body['endorsed_teams_action'] = endorsedTeamsAction;
      }
      if (resetStageId != null) {
        body['reset_stage_id'] = resetStageId;
      }

      final response = await _client.post(
        Uri.parse('$baseUrl/reorder/'),
        body: jsonEncode(body),
      );

      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        _applyPayload(payload, successMessage: 'Stage order updated.');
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

  Future<bool> moveStage(
    int stageId,
    int delta, {
    String? endorsedTeamsAction,
  }) async {
    final list = List<Map<String, dynamic>>.from(state.pipelineStages);
    final currentIndex = list.indexWhere((s) => _asInt(s['id']) == stageId);
    if (currentIndex == -1) return false;

    final targetIndex = currentIndex + delta;
    if (targetIndex < 0 || targetIndex >= list.length) return false;

    final stage = list.removeAt(currentIndex);
    list.insert(targetIndex, stage);

    final orderedIds = list
        .map((s) => _asInt(s['id']))
        .whereType<int>()
        .toList();

    return reorderStages(
      orderedIds,
      endorsedTeamsAction: endorsedTeamsAction,
      resetStageId: endorsedTeamsAction == 'reset' ? stageId : null,
    );
  }

  Future<bool> deleteStage(int stageId) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _client.delete(
        Uri.parse('$baseUrl/$stageId/')
        
      );

      if (response.statusCode == 200) {
        _applyPayload(
          Map<String, dynamic>.from(jsonDecode(response.body)),
          successMessage: 'Defense stage deleted.',
        );
        _markDependentDataChanged();
        return true;
      }

      if (response.statusCode == 409) {
        final data = jsonDecode(response.body);
        final warning = data is Map ? data['warning']?.toString() : null;
        state = state.copyWith(
          isSaving: false,
          error: warning ?? 'This stage cannot be deleted.',
        );
        return false;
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
      DataArea.rubrics,
      DataArea.grades,
      DataArea.defenseBoard,
      DataArea.scheduler,
      DataArea.audit,
    ]);
  }

  AuthenticatedHttpClient get _client => ref.read(authenticatedHttpClientProvider);


  void _applyPayload(Map<String, dynamic> payload, {String? successMessage}) {
    state = state.copyWith(
      isLoading: false,
      isSaving: false,
      stages: _readMapList(payload['stages']),
      activeStages: _readMapList(payload['active_stages']),
      sequenceStages: _readMapList(payload['sequence_stages']),
      phaseGroups: _readMapList(payload['phase_groups']),
      capstoneHistory: payload['capstone_history'] is Map
          ? Map<String, dynamic>.from(payload['capstone_history'])
          : const {},
      historyIntake: payload['capstone_history'] is Map
          ? payload['capstone_history']['selected_intake_id']?.toString() ?? ''
          : state.historyIntake,
      loadFailed: false,
      counts: payload['counts'] is Map
          ? Map<String, dynamic>.from(payload['counts'])
          : state.counts,
      message: successMessage,
      clearError: true,
    );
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

  int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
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
