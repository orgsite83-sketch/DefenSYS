import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:defensys/services/api_http.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/academic/section_name_field.dart';
import '../helpers/auth_test_overrides.dart';
import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

Map<String, dynamic> _data({
  String pattern = 'BSIT-{year}{section}',
  bool canEdit = true,
}) => {
  'year_level': '1st Year',
  'semester_id': 1,
  'pattern': pattern,
  'school_pattern': 'BSIT-{year}{section}',
  'override_pattern': null,
  'can_edit': canEdit,
  'can_edit_school': false,
  'existing_sections': ['Official Evening'],
  'generated_sections': [
    for (final letter in ['A', 'B', 'C'])
      pattern.replaceAll('{year}', '1').replaceAll('{section}', letter),
  ],
  'assigned_sections': ['Official Evening'],
  'default_section': pattern
      .replaceAll('{year}', '1')
      .replaceAll('{section}', 'A'),
};

void main() {
  tearDown(resetApiHttpClientForTesting);

  testWidgets('assignment refresh suggests the next free section', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    var revision = 0;
    late StateSetter updateParent;
    setApiHttpClientForTesting(
      MockClient((_) async {
        final data = _data();
        if (revision > 0) {
          data['assigned_sections'] = ['Official Evening', 'BSIT-1A'];
          data['existing_sections'] = ['Official Evening', 'BSIT-1A'];
          data['generated_sections'] = ['BSIT-1B', 'BSIT-1C'];
          data['default_section'] = 'BSIT-1B';
        }
        return http.Response(jsonEncode(data), 200);
      }),
    );
    await pumpDefensysWidget(
      tester,
      StatefulBuilder(
        builder: (_, setState) {
          updateParent = setState;
          return SectionNameField(
            controller: controller,
            yearLevel: '1st Year',
            excludeAssigned: true,
            optionsRevision: revision,
          );
        },
      ),
      overrides: authTestOverrides(),
    );
    expect(controller.text, 'BSIT-1A');
    controller.clear();
    updateParent(() => revision++);
    await tester.pumpAndSettle();
    expect(controller.text, 'BSIT-1B');
  });

  testWidgets(
    'empty cohort defaults to A and selection never creates a section',
    (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final requests = <http.Request>[];
      setApiHttpClientForTesting(
        MockClient((request) async {
          requests.add(request);
          return http.Response(jsonEncode(_data()), 200);
        }),
      );
      await pumpDefensysWidget(
        tester,
        Center(
          child: SizedBox(
            width: 400,
            child: SectionNameField(
              controller: controller,
              yearLevel: '1st Year',
              excludeAssigned: true,
            ),
          ),
        ),
        overrides: authTestOverrides(),
      );
      expect(controller.text, 'BSIT-1A');
      expect(requests.single.method, 'GET');
      await tester.tap(find.byType(ShadSelect<String>));
      await tester.pumpAndSettle();
      expect(find.text('Official Evening'), findsNothing);
      await tester.tap(find.text('BSIT-1C'));
      await tester.pumpAndSettle();
      expect(controller.text, 'BSIT-1C');
      expect(requests, hasLength(1));
    },
  );

  testWidgets('pattern editor previews then saves one scoped pattern', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    var data = _data();
    Map<String, dynamic>? saved;
    setApiHttpClientForTesting(
      MockClient((request) async {
        if (request.method == 'PATCH') {
          saved = jsonDecode(request.body) as Map<String, dynamic>;
          data = _data(pattern: '${saved!['pattern']}');
        }
        return http.Response(jsonEncode(data), 200);
      }),
    );
    await pumpDefensysWidget(
      tester,
      Center(
        child: SizedBox(
          width: 400,
          child: SectionNameField(
            controller: controller,
            yearLevel: '1st Year',
            excludeAssigned: true,
          ),
        ),
      ),
      overrides: authTestOverrides(),
    );
    await tester.tap(find.text('Section naming'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('section-program-code')), 'IT');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('section-format-compact-IT')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('IT-1-A'));
    await tester.pumpAndSettle();
    expect(find.text('IT-1-A, IT-1-B, IT-1-C'), findsOneWidget);
    expect(find.textContaining('{year}'), findsNothing);
    await tester.tap(find.text('Save naming'));
    await tester.pumpAndSettle();
    expect(saved, containsPair('scope', 'year'));
    expect(saved, containsPair('semester_id', 1));
    expect(saved, containsPair('expected_pattern', null));
    expect(controller.text, 'IT-1-A');
  });

  testWidgets(
    'assigned section stays fixed without loading or editing naming',
    (tester) async {
      final controller = TextEditingController(text: 'Official Evening');
      addTearDown(controller.dispose);
      var requests = 0;
      setApiHttpClientForTesting(
        MockClient((_) async {
          requests++;
          return http.Response('{}', 500);
        }),
      );
      await pumpDefensysWidget(
        tester,
        SectionNameField(
          controller: controller,
          yearLevel: '1st Year',
          fixed: true,
        ),
        overrides: authTestOverrides(),
      );
      expect(find.text('Official Evening'), findsOneWidget);
      expect(find.byType(ShadSelect<String>), findsNothing);
      expect(find.text('Section naming'), findsNothing);
      expect(requests, 0);
    },
  );

  testWidgets('failed load keeps the field empty and offers retry', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    setApiHttpClientForTesting(
      MockClient(
        (_) async => http.Response('{"detail":"Sections unavailable"}', 503),
      ),
    );
    await pumpDefensysWidget(
      tester,
      SectionNameField(controller: controller, yearLevel: '1st Year'),
      overrides: authTestOverrides(),
    );
    expect(controller.text, isEmpty);
    expect(find.text('Sections unavailable'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  for (final dark in [false, true]) {
    testWidgets(
      'naming controls fit a small viewport in ${dark ? 'dark' : 'light'} theme',
      (tester) async {
        tester.view.physicalSize = const Size(390, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = TextEditingController();
        addTearDown(controller.dispose);
        setApiHttpClientForTesting(
          MockClient((_) async => http.Response(jsonEncode(_data()), 200)),
        );
        await loadPreviewFonts();
        await pumpDefensysWidget(
          tester,
          Padding(
            padding: const EdgeInsets.all(20),
            child: SectionNameField(
              controller: controller,
              yearLevel: '1st Year',
            ),
          ),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
          overrides: authTestOverrides(),
        );
        await tester.tap(find.text('Section naming'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byType(ShadDialog),
          'section-naming-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
      },
    );
  }
}
