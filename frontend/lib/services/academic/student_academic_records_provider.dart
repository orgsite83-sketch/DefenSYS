import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../config/api_config.dart';
import '../network/authenticated_client.dart';
import '../app/data_refresh_provider.dart';
import '../auth/auth_provider.dart';

final studentAcademicRecordsProvider =
    NotifierProvider<
      StudentAcademicRecordsNotifier,
      StudentAcademicRecordsState
    >(StudentAcademicRecordsNotifier.new);

// Separate state prevents the PIT workspace from reusing an Admin directory.
final pitLeadStudentAcademicRecordsProvider =
    NotifierProvider<
      StudentAcademicRecordsNotifier,
      StudentAcademicRecordsState
    >(PitLeadStudentAcademicRecordsNotifier.new);

class PitLeadStudentAcademicRecordsNotifier
    extends StudentAcademicRecordsNotifier {
  @override
  StudentAcademicRecordsState build() {
    ref.watch(authProvider.select((auth) => auth.user?['id']));
    _requestRevision++;
    return const StudentAcademicRecordsState();
  }

  @override
  String get baseUrl => '${ApiConfig.usersUrl}/pit-lead/academic-records';
}

class StudentAcademicRecordsState {
  final bool isLoading;
  final bool isSaving;
  final List<Map<String, dynamic>> records;
  final List<Map<String, dynamic>> students;
  final List<Map<String, dynamic>> schoolYears;
  final List<Map<String, dynamic>> rolloverRows;
  final Map<String, dynamic> counts;
  final Map<String, dynamic>? activeSemester;
  final String search;
  final String schoolYear;
  final String semester;
  final String termContext;
  final String yearLevelFilter;
  final String sectionFilter;
  final String? error;
  final String? message;

  const StudentAcademicRecordsState({
    this.isLoading = false,
    this.isSaving = false,
    this.records = const [],
    this.students = const [],
    this.schoolYears = const [],
    this.rolloverRows = const [],
    this.counts = const {},
    this.activeSemester,
    this.search = '',
    this.schoolYear = '',
    this.semester = '',
    this.termContext = 'current',
    this.yearLevelFilter = 'ALL',
    this.sectionFilter = 'ALL',
    this.error,
    this.message,
  });

  StudentAcademicRecordsState copyWith({
    bool? isLoading,
    bool? isSaving,
    List<Map<String, dynamic>>? records,
    List<Map<String, dynamic>>? students,
    List<Map<String, dynamic>>? schoolYears,
    List<Map<String, dynamic>>? rolloverRows,
    Map<String, dynamic>? counts,
    Map<String, dynamic>? activeSemester,
    String? search,
    String? schoolYear,
    String? semester,
    String? termContext,
    String? yearLevelFilter,
    String? sectionFilter,
    String? error,
    String? message,
    bool clearError = false,
    bool clearMessage = false,
    bool clearActiveSemester = false,
  }) {
    return StudentAcademicRecordsState(
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      records: records ?? this.records,
      students: students ?? this.students,
      schoolYears: schoolYears ?? this.schoolYears,
      rolloverRows: rolloverRows ?? this.rolloverRows,
      counts: counts ?? this.counts,
      activeSemester: clearActiveSemester
          ? null
          : activeSemester ?? this.activeSemester,
      search: search ?? this.search,
      schoolYear: schoolYear ?? this.schoolYear,
      semester: semester ?? this.semester,
      termContext: termContext ?? this.termContext,
      yearLevelFilter: yearLevelFilter ?? this.yearLevelFilter,
      sectionFilter: sectionFilter ?? this.sectionFilter,
      error: clearError ? null : error ?? this.error,
      message: clearMessage ? null : message ?? this.message,
    );
  }
}

class StudentAcademicRecordsNotifier
    extends Notifier<StudentAcademicRecordsState> {
  int _requestRevision = 0;
  String get baseUrl => ApiConfig.studentRecordsUrl;

  @override
  StudentAcademicRecordsState build() {
    return const StudentAcademicRecordsState();
  }

  Future<void> fetchRecords({
    String? search,
    String? schoolYear,
    String? semester,
    String? successMessage,
  }) async {
    final revision = ++_requestRevision;
    final nextSearch = search ?? state.search;
    final nextSchoolYear = schoolYear ?? state.schoolYear;
    final nextSemester = semester ?? state.semester;

    state = state.copyWith(
      isLoading: state.records.isEmpty,
      isSaving: false,
      search: nextSearch,
      schoolYear: nextSchoolYear,
      semester: nextSemester,
      clearError: true,
      clearMessage: true,
    );

    try {
      final uri = Uri.parse(baseUrl).replace(
        queryParameters: {
          'term_context': state.termContext,
          if (nextSearch.trim().isNotEmpty) 'search': nextSearch.trim(),
          if (nextSchoolYear.isNotEmpty) 'school_year': nextSchoolYear,
          if (nextSemester.isNotEmpty) 'semester': nextSemester,
        },
      );
      final response = await _client.get(uri);
      if (!ref.mounted || revision != _requestRevision) return;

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
    } catch (e) {
      if (!ref.mounted || revision != _requestRevision) return;
      state = state.copyWith(
        isLoading: false,
        isSaving: false,
        error: 'Connection error: $e',
      );
    }
  }

  Future<void> selectTermContext(String context) async {
    state = state.copyWith(
      termContext: context == 'history' ? 'history' : 'current',
      yearLevelFilter: 'ALL',
      sectionFilter: 'ALL',
      schoolYear: '',
      semester: '',
      records: [],
      isLoading: true,
    );
    await fetchRecords();
  }

  void setListFilters({String? yearLevel, String? section}) {
    state = state.copyWith(yearLevelFilter: yearLevel, sectionFilter: section);
  }

  Future<List<Map<String, dynamic>>> fetchStudentHistory(
    String username,
  ) async {
    try {
      final uri = Uri.parse(
        baseUrl,
      ).replace(queryParameters: {'search': username});
      final response = await _client.get(uri);
      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        return _readMapList(payload['records']);
      }
    } catch (_) {}
    return [];
  }

  Future<bool> addRecord(Map<String, dynamic> payload) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _client.post(
        Uri.parse('$baseUrl/'),

        body: jsonEncode(payload),
      );

      if (response.statusCode == 201) {
        await fetchRecords(successMessage: 'Academic record created.');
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

  Future<bool> updateRecord(int recordId, Map<String, dynamic> payload) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _client.patch(
        Uri.parse('$baseUrl/$recordId/'),

        body: jsonEncode(payload),
      );

      if (response.statusCode == 200) {
        await fetchRecords(successMessage: 'Academic record updated.');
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

  Future<bool> deleteRecord(int recordId) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _client.delete(Uri.parse('$baseUrl/$recordId/'));

      if (response.statusCode == 200) {
        await fetchRecords(successMessage: 'Academic record deleted.');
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

  Future<bool> fetchRolloverPreview({
    List<Map<String, dynamic>>? students,
  }) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final http.Response response;
      if (students != null) {
        response = await _client.post(
          Uri.parse('$baseUrl/rollover-preview/'),
          body: jsonEncode({'students': students}),
        );
      } else {
        response = await _client.get(Uri.parse('$baseUrl/rollover-preview/'));
      }

      if (response.statusCode == 200) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        state = state.copyWith(
          isSaving: false,
          rolloverRows: _readMapList(payload['rows']),
          activeSemester: payload['active_semester'] is Map
              ? Map<String, dynamic>.from(payload['active_semester'])
              : state.activeSemester,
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

  Future<bool> confirmRollover(List<Map<String, dynamic>> actions) async {
    state = state.copyWith(
      isSaving: true,
      clearError: true,
      clearMessage: true,
    );

    try {
      final response = await _client.post(
        Uri.parse('$baseUrl/rollover/'),

        body: jsonEncode({'actions': actions}),
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        final payload = Map<String, dynamic>.from(jsonDecode(response.body));
        final created = payload['created_count'] ?? 0;
        final skipped = payload['skipped_count'] ?? 0;

        await fetchRecords(
          successMessage:
              'Rollover complete. $created created, $skipped skipped.',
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

  AuthenticatedHttpClient get _client =>
      ref.read(authenticatedHttpClientProvider);

  void _markDependentDataChanged() {
    ref.read(dataRefreshProvider.notifier).markChanged(const [
      DataArea.scheduler,
      DataArea.teams,
      DataArea.users,
      DataArea.academicRecords,
      DataArea.dashboard,
      DataArea.audit,
    ]);
  }

  void _applyPayload(Map<String, dynamic> payload, {String? successMessage}) {
    state = state.copyWith(
      isLoading: false,
      isSaving: false,
      records: _readMapList(payload['records']),
      students: _readMapList(payload['students']),
      schoolYears: _readMapList(payload['school_years']),
      counts: payload['counts'] is Map
          ? Map<String, dynamic>.from(payload['counts'])
          : state.counts,
      activeSemester: payload['active_semester'] is Map
          ? Map<String, dynamic>.from(payload['active_semester'])
          : null,
      clearActiveSemester: payload['active_semester'] == null,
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
