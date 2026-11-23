import 'dart:convert';
import 'package:defensys/services/authenticated_client.dart';
import 'package:defensys/services/auth_provider.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/screens/web/faculty/documenter/minutes_form_screen.dart';
import 'package:defensys/widgets/minutes/re_demo_decision_fields.dart';
import 'package:defensys/widgets/minutes/documenter_decision_fields.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

class _Client extends Mock implements AuthenticatedHttpClient {}

class _Auth extends AuthNotifier {
  _Auth(this.documenter);
  final bool documenter;
  @override
  AuthState build() => AuthState(
    isRestoring: false,
    user: {
      'id': documenter ? 7 : 3,
      'role': 'faculty',
      'is_documenter': documenter,
      'e_signature': 'signature.png',
    },
  );
}

Map<String, dynamic> detail() => {
  'id': 1,
  'team_name': 'Team EcoSort',
  'project_title': 'Waste classification system',
  'status': 'draft',
  'defense_stage_label': 'Re-demo \u00b7 Concept Proposal',
  'defense_date': '2026-11-21',
  'defense_time': '09:00',
  'room': 'Lab 1',
  'documenter_name': 'Assigned Documenter',
  'adviser_name': 'Project Adviser',
  'outcome_required': false,
  'official_outcome': null,
  'decision_context': null,
  're_demo_context': {
    'appointment_id': 10,
    'source_schedule_id': 5,
    'draft': {'appointment_token': 'booking-token'},
    'recorded': {},
    'draft_ready': false,
    'requirements': [
      {'id': 'ocr', 'text': 'Demonstrate corrected OCR.'},
    ],
  },
  'schedule': {
    'id': 10,
    'activity_type': 're_demo',
    'documenter': 7,
    'team_adviser_id': 8,
    'status': 'scheduled',
  },
  'panelist_comments': [
    {
      'id': 20,
      'panelist_name_snapshot': 'Assigned Chair',
      'panelist_role_snapshot': 'Chair',
      'comments': 'Review the corrected OCR.',
    },
  ],
};
void main() {
  setUpAll(() async {
    registerFallbackValue(Uri());
    await loadPreviewFonts(force: true);
  });
  testWidgets(
    're-demo autosaves decisions with ordinary panelist minutes using its typed endpoint',
    (tester) async {
      final client = _Client();
      final data = detail();
      Map? saved;
      Uri? savedUri;
      when(
        () => client.get(any()),
      ).thenAnswer((_) async => http.Response(jsonEncode(data), 200));
      when(
        () => client.patch(
          any(),
          headers: any(named: 'headers'),
          body: any(named: 'body'),
        ),
      ).thenAnswer((call) async {
        savedUri = call.positionalArguments.first as Uri;
        saved = jsonDecode(call.namedArguments[#body] as String) as Map;
        (data['re_demo_context'] as Map)['draft'] = saved?['decision_draft'];
        return http.Response(jsonEncode(data), 200);
      });
      await pumpDefensysWidget(
        tester,
        MinutesFormScreen(scheduleId: 10, isReDemo: true, onBack: () {}),
        overrides: [
          authProvider.overrideWith(() => _Auth(true)),
          authenticatedHttpClientProvider.overrideWithValue(client),
        ],
      );
      expect(find.byType(ReDemoDecisionFields), findsOneWidget);
      expect(find.byType(DocumenterDecisionFields), findsNothing);
      expect(find.text('Record panel results'), findsNothing);
      await tester.ensureVisible(find.text('Record panel decision'));
      await tester.tap(find.text('Record panel decision'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Needs further demonstration').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('Panel remarks'), findsNothing);
      expect(find.text('Panelist comments'), findsOneWidget);
      expect(find.text('1 of 1 panelist sections recorded'), findsOneWidget);
      expect(find.text('Minutes notes (optional)'), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(savedUri?.path, endsWith('/minutes/re-demos/10/'));
      expect(
        (saved?['decision_draft'] as Map)['appointment_token'],
        'booking-token',
      );
      expect((saved?['decision_draft'] as Map)['results'], [
        {'requirement_id': 'ocr', 'status': 'needs_work'},
      ]);
      expect(
        (saved?['comments'] as List).single,
        containsPair('comments', 'Review the corrected OCR.'),
      );
      verifyNever(
        () => client.post(
          any(),
          headers: any(named: 'headers'),
          body: any(named: 'body'),
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('closing an embedded editor preserves notes when saving fails', (
    tester,
  ) async {
    final client = _Client();
    final data = detail();
    when(
      () => client.get(any()),
    ).thenAnswer((_) async => http.Response(jsonEncode(data), 200));
    when(
      () => client.patch(
        any(),
        headers: any(named: 'headers'),
        body: any(named: 'body'),
      ),
    ).thenAnswer(
      (_) async => http.Response('{"detail":"Save unavailable"}', 500),
    );
    await pumpDefensysWidget(
      tester,
      Builder(
        builder: (context) => TextButton(
          child: const Text('Open minutes'),
          onPressed: () => showDialog<void>(
            context: context,
            builder: (dialogContext) => Dialog(
              child: Column(
                children: [
                  TextButton(
                    onPressed: () => Navigator.maybePop(dialogContext),
                    child: const Text('Close record'),
                  ),
                  Expanded(
                    child: MinutesFormScreen(
                      scheduleId: 10,
                      isReDemo: true,
                      embedded: true,
                      onBack: () => Navigator.pop(dialogContext),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      overrides: [
        authProvider.overrideWith(() => _Auth(true)),
        authenticatedHttpClientProvider.overrideWithValue(client),
      ],
    );
    await tester.tap(find.text('Open minutes'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Record panel decision'));
    await tester.tap(find.text('Record panel decision'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Satisfied').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close record'));
    await tester.pumpAndSettle();
    expect(find.byType(MinutesFormScreen), findsOneWidget);
    expect(find.text('Satisfied'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final dark in [false, true]) {
    for (final size in [const Size(390, 844), const Size(1400, 960)]) {
      testWidgets(
        'panel reviews the same minutes without edit controls at $size, dark=$dark',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final client = _Client();
          final data = detail();
          (data['re_demo_context'] as Map)['draft'] = {
            'appointment_token': 'booking-token',
            'results': [
              {'requirement_id': 'ocr', 'status': 'needs_work'},
            ],
            'remarks': 'Improve accuracy.',
          };
          when(
            () => client.get(any()),
          ).thenAnswer((_) async => http.Response(jsonEncode(data), 200));
          await pumpDefensysWidget(
            tester,
            MinutesFormScreen(scheduleId: 10, isReDemo: true, onBack: () {}),
            theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
            overrides: [
              authProvider.overrideWith(() => _Auth(false)),
              authenticatedHttpClientProvider.overrideWithValue(client),
            ],
          );
          expect(find.byType(ShadSelect<String>), findsNothing);
          expect(find.text('Needs further demonstration'), findsOneWidget);
          expect(find.text('Review the corrected OCR.'), findsOneWidget);
          expect(find.text('Review and sign'), findsNothing);
          expect(find.text('Submit grades'), findsNothing);
          expect(tester.takeException(), isNull);
          await capturePreview(
            tester,
            find.byType(MinutesFormScreen),
            're-demo-minutes-panel-${size.width.toInt()}${dark ? '-dark' : ''}',
            viewport: true,
          );
        },
      );
    }
  }
}
