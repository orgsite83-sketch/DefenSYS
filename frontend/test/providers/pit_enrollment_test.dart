import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:defensys/services/api_http.dart';
import 'package:defensys/services/academic/student_academic_records_provider.dart';
import 'package:defensys/services/user_management_provider.dart';
import 'package:defensys/services/pit_lead_cohort_provider.dart';

import '../helpers/auth_test_overrides.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(resetApiHttpClientForTesting);

  test(
    'PIT single enrollment and directory never use Admin endpoints or state',
    () async {
      final requests = <http.Request>[];
      setApiHttpClientForTesting(
        MockClient((request) async {
          requests.add(request);
          expect(
            request.url.path,
            startsWith('/api/users/pit-lead/academic-records'),
          );
          return http.Response(
            jsonEncode({
              'records': [],
              'students': [],
              'school_years': [],
              'active_semester': {'id': 10},
              'counts': {},
            }),
            request.method == 'POST' ? 201 : 200,
          );
        }),
      );
      final container = ProviderContainer(overrides: authTestOverrides());
      addTearDown(container.dispose);
      final notifier = container.read(
        pitLeadStudentAcademicRecordsProvider.notifier,
      );
      await notifier.fetchRecords();
      expect(
        await notifier.addRecord({
          'student_id': 1,
          'semester_id': 10,
          'year_level': '2nd Year',
        }),
        isTrue,
      );
      expect(requests.where((r) => r.method == 'POST'), hasLength(1));
      expect(
        container
            .read(pitLeadStudentAcademicRecordsProvider)
            .activeSemester?['id'],
        10,
      );
      expect(
        container.read(studentAcademicRecordsProvider).activeSemester,
        isNull,
      );
    },
  );

  test('PIT section preview and batch import use the scoped routes', () async {
    final paths = <String>[];
    setApiHttpClientForTesting(
      MockClient((request) async {
        paths.add(request.url.path);
        return http.Response(
          jsonEncode(
            request.url.path.endsWith('section-preview/')
                ? {
                    'sections': [
                      {'id_number': 'S1', 'section': 'BSIT-2A'},
                    ],
                  }
                : {
                    'created_count': 1,
                    'records_created_count': 1,
                    'error_count': 0,
                  },
          ),
          200,
        );
      }),
    );
    final container = ProviderContainer(overrides: authTestOverrides());
    addTearDown(container.dispose);
    final users = container.read(userManagementProvider.notifier);
    final rows = [
      {'id_number': 'S1', 'year_level': '2nd Year'},
    ];
    await users.previewEnrollmentSections(rows, 10, pitLead: true);
    expect(
      await users.pitLeadStudentImport(
        rows,
        studentContext: {'semester_id': 10},
      ),
      isTrue,
    );
    expect(paths, [
      '/api/users/pit-lead/academic-records/section-preview/',
      '/api/users/pit-lead/student-import/',
    ]);
  });

  test(
    'rollover sends the reviewed preview token and discards it after a failed refresh',
    () async {
      var previews = 0;
      final commits = <Map<String, dynamic>>[];
      setApiHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET') {
            previews++;
            return http.Response(
              jsonEncode(
                previews == 1
                    ? {'preview_token': 'reviewed-token'}
                    : {'detail': 'Term changed'},
              ),
              previews == 1 ? 200 : 403,
            );
          }
          commits.add(Map<String, dynamic>.from(jsonDecode(request.body)));
          return http.Response('{}', 200);
        }),
      );
      final container = ProviderContainer(overrides: authTestOverrides());
      addTearDown(container.dispose);
      final notifier = container.read(pitLeadCohortProvider.notifier);
      await notifier.fetchRolloverPreview();
      await notifier.confirmRollover();
      expect(commits.first['preview_token'], 'reviewed-token');
      expect(await notifier.fetchRolloverPreview(), isNull);
      await notifier.confirmRollover();
      expect(commits.last['preview_token'], isNull);
    },
  );
}
