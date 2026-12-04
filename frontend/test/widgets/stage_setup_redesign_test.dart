import 'package:defensys/screens/web/admin/defense_stages/widgets/stage_code_field.dart';
import 'package:defensys/screens/web/admin/defense_stages/widgets/stage_setup_navigation.dart';
import 'package:defensys/screens/web/admin/defense_stages/widgets/stage_setup_validation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

StageSetupValidation _blankStage() => StageSetupValidation(
  name: '',
  semesterId: 3,
  semester: const {},
  qualifyingScore: '75',
  weights: const {'panel_weight': 100, 'adviser_weight': 0, 'peer_weight': 0},
  conceptSelection: true,
  rubricIds: const {'panel': 1},
  rubrics: const [],
  deliverables: const [],
  weekly: const {},
  weeklyTemplate: const {},
  minutesRequired: false,
  minutesNumber: '',
);

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: SizedBox(width: 900, child: child))),
);

void main() {
  test('stage code preview follows the server slug rules', () {
    expect(stageCodeFromName('Final Defense'), 'final-defense');
    expect(stageCodeFromName('  Concept   Proposal! '), 'concept-proposal');
    expect(stageCodeFromName('Colloquium 2 – Part B'), 'colloquium-2-part-b');
    expect(stageCodeFromName('***'), '');
  });

  testWidgets('code is generated from the name until edited', (tester) async {
    final code = TextEditingController();
    addTearDown(code.dispose);
    await tester.pumpWidget(
      _host(StageCodeField(controller: code, stageName: 'Final Defense')),
    );
    final preview = find.byKey(const ValueKey('stage-code-preview'));
    expect(tester.widget<Text>(preview).data, 'final-defense');

    await tester.tap(find.byKey(const ValueKey('stage-code-edit')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('stage-code-input')),
      'fd-2026',
    );
    await tester.tap(find.byKey(const ValueKey('stage-code-done')));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(preview).data, 'fd-2026');
    expect(code.text, 'fd-2026');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a blank stage shows no issues until a step is flagged', (
    tester,
  ) async {
    final review = _blankStage();
    expect(review.issues[0], isNotEmpty);

    Future<void> pump(Set<int> flagged) => tester.pumpWidget(
      _host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            StageSetupSteps(
              activeTab: 0,
              review: review,
              startedSteps: const {0},
              flaggedSteps: flagged,
              onSelected: (_) {},
            ),
            StageSetupIssueAction(
              review: review,
              flaggedSteps: flagged,
              onReview: (_) {},
            ),
          ],
        ),
      ),
    );

    String status(int step) => tester
        .widget<Text>(find.byKey(ValueKey('stage-setup-step-status-$step')))
        .data!;

    await pump(const {});
    expect(status(0), 'In progress');
    expect(status(2), 'Not started');
    expect(
      find.byKey(const ValueKey('stage-setup-review-issues')),
      findsNothing,
    );

    await pump(const {0});
    expect(status(0), '1 issue');
    expect(find.text('Review 1 issue'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
