import 'dart:convert';

import 'package:defensys/screens/app/panelist/overall_results_tab.dart';
import 'package:defensys/services/authenticated_client.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/defense/re_demo_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/capture_preview.dart';
import '../helpers/pump_app.dart';
import '../helpers/auth_test_overrides.dart';

class _Client extends Mock implements AuthenticatedHttpClient {}

Map<String, dynamic> _result({bool recorded = true}) => {
  'teamName': 'Team EcoSort',
  'projectTitle': 'Smart Waste Sorting',
  'scope': 'capstone',
  'schedule_id': 10,
  'percentage': 82.0,
  'total': 8.2,
  'max': 10.0,
  'teamStatus': 'Pending',
  'criteria': [],
  'memberGrades': [],
  'verdict': recorded ? 'approved_with_revisions' : '',
  'verdict_by_name': '',
  'documenter_outcome': {
    'decision': recorded
        ? {
            'schedule_id': 10,
            'verdict': 'approved_with_revisions',
            'selected_title': 'Smart Waste Sorting',
            'revision_entries': [
              {'label': 'Manuscript', 'severity': 'major', 'instructions': ''},
            ],
            're_demo_required': true,
            'demo_requirements': [
              {'text': 'Demonstrate the corrected report exports.'},
            ],
            'recording_method': 'documenter_minutes',
            'recorded_by_name': 'Prof. Rivera',
          }
        : null,
  },
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(() async {
    registerFallbackValue(Uri.parse('https://example.test'));
    await loadPreviewFonts(force: true);
  });

  testWidgets('Results waits for recorded minutes without showing a decision', (
    tester,
  ) async {
    await pumpDefensysWidget(
      tester,
      OverallResultsTab(results: [_result(recorded: false)]),
    );
    expect(
      find.text('Awaiting the documenter’s recorded panel outcome.'),
      findsOneWidget,
    );
    expect(find.text('Approved with Revisions'), findsNothing);
    expect(find.text('Re-demo requirements & schedule'), findsNothing);
  });

  for (final dark in [false, true]) {
    for (final width in [320.0, 1200.0]) {
      testWidgets('recorded outcome is readable at $width dark=$dark', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await pumpDefensysWidget(
          tester,
          OverallResultsTab(results: [_result()], initiallyExpanded: false),
          theme: dark ? AppTheme.mistDarkTheme : null,
        );
        expect(find.text('Approved with Revisions'), findsOneWidget);
        expect(find.text('Major revision'), findsOneWidget);
        expect(find.textContaining('corrected report exports'), findsOneWidget);
        expect(
          find.text('Panel decision recorded by Prof. Rivera'),
          findsOneWidget,
        );
        expect(find.text('Confirm panel decision'), findsNothing);
        expect(find.byType(ShadSelect<String>), findsNothing);
        await capturePreview(
          tester,
          find.byType(OverallResultsTab),
          'documenter-results-${width.toInt()}-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'closed failure remains visible beside the recorded panel outcome',
    (tester) async {
      final result = _result()
        ..['verdict'] = 'failed'
        ..['outcome_metadata'] = {
          'closure': {'failed': true},
        };
      final decision = result['documenter_outcome']['decision'] as Map;
      decision['verdict'] = 'for_redefense';
      decision['revision_entries'] = [];
      decision['re_demo_required'] = false;
      decision['demo_requirements'] = [];
      await pumpDefensysWidget(
        tester,
        OverallResultsTab(results: [result], initiallyExpanded: false),
      );
      expect(find.text('For Re-defense'), findsOneWidget);
      expect(find.textContaining('VERDICT: FAILED'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'completed re-demo results open the exact verification activity',
    (tester) async {
      final client = _Client();
      when(() => client.get(any())).thenAnswer(
        (_) async => http.Response(
          jsonEncode({
            'appointment': {
              'id': 7,
              'source_schedule_id': 10,
              'team_name': 'Team AgriPulse',
              'stage_label': 'Concept Proposal',
              'scheduled_date': '2026-11-20',
              'start_time': '10:00',
              'room': '301',
              'chair_name': 'Panel Chair',
              'status': 'done',
              'can_verify': false,
              'verification_result': 'verified',
              'requirements': [
                {'id': 'demo', 'text': 'Demonstrate the corrected OCR.'},
              ],
              'results': [
                {'requirement_id': 'demo', 'status': 'satisfied'},
              ],
            },
          }),
          200,
        ),
      );
      await pumpDefensysWidget(
        tester,
        OverallResultsTab(
          results: [
            {
              'activity_type': 're_demo',
              're_demo_id': 7,
              'schedule_id': 'redemo:7',
              'source_schedule_id': 10,
              'teamName': 'Team AgriPulse',
              'projectTitle': 'OCR',
              're_demo': {'verification_result': 'verified'},
            },
          ],
          initiallyExpanded: false,
        ),
        overrides: [
          ...authTestOverrides(),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      await tester.ensureVisible(find.text('View verification record'));
      await tester.tap(find.text('View verification record'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ReDemoSession>(find.byType(ReDemoSession)).appointmentId,
        7,
      );
      final uri = verify(() => client.get(captureAny())).captured.single as Uri;
      expect(uri.path, endsWith('/re-demos/7/'));
      verifyNever(() => client.post(any(), body: any(named: 'body')));
      expect(tester.takeException(), isNull);
    },
  );
}
