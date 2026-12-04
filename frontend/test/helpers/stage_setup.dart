import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

bool stagePublishEnabled(WidgetTester tester) {
  if (find.text('Publish stage').evaluate().isEmpty) return false;
  return tester
          .widget<ShadButton>(
            find
                .ancestor(
                  of: find.text('Publish stage'),
                  matching: find.byType(ShadButton),
                )
                .first,
          )
          .onPressed !=
      null;
}

/// The publish switch sits beside the save action on the final step.
Future<void> chooseStagePublication(WidgetTester tester, bool published) async {
  final finalStep = find.byKey(const ValueKey('stage-setup-step-2'));
  if (find.byKey(const ValueKey('stage-publication-switch')).evaluate().isEmpty) {
    await tester.ensureVisible(finalStep);
    await tester.tap(finalStep);
    await tester.pumpAndSettle();
  }
  final toggle = find.byKey(const ValueKey('stage-publication-switch'));
  if (tester.widget<ShadSwitch>(toggle).value != published) {
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
  }
}

Future<void> chooseStageMinutes(WidgetTester tester, bool required) async {
  final toggle = find.byKey(const ValueKey('stage-minutes-switch'));
  if (tester.widget<ShadSwitch>(toggle).value != required) {
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
  }
}

Future<void> chooseStageRubrics(WidgetTester tester) async {
  for (final role in ['panel', 'adviser', 'peer']) {
    final picker = find.byKey(ValueKey('$role-rubric-0'));
    if (picker.evaluate().isEmpty) continue;
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test $role rubric').last);
    await tester.pumpAndSettle();
  }
}
