import 'package:defensys/screens/web/admin/rubric_engine/rubric_read_only_summary.dart';
import 'package:defensys/widgets/shadcn/defensys_shadcn_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _criterion(
  String section,
  String name,
  int points,
  num weight,
  int order, {
  String target = 'team',
}) => {
  'section': section,
  'name': name,
  'max_score': points,
  'weight': weight,
  'display_order': order,
  'target_type': target,
};

Future<void> _pump(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: DefensysShadcnScope(
          child: SingleChildScrollView(
            child: RubricReadOnlySummary(
              rubric: {
                'name': 'Final Defense — Panel Rubric',
                'scale': 'Points-Based (Sections)',
                'target_type': 'both',
                'status': 'published',
                'criteria': [
                  _criterion(
                    'Oral defense',
                    'Mastery',
                    15,
                    15,
                    2,
                    target: 'individual',
                  ),
                  _criterion('System', 'Functionality', 20, 35, 0),
                  _criterion('System', 'Code quality', 20, 35, 1),
                  _criterion(
                    'Oral defense',
                    'Responses',
                    15,
                    15,
                    3,
                    target: 'individual',
                  ),
                ],
              },
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  for (final width in [360.0, 1200.0]) {
    testWidgets('weighted sections group criteria with totals at $width', (
      tester,
    ) async {
      await _pump(tester, width);
      expect(tester.takeException(), isNull);
      expect(find.text('Weighted sections'), findsOneWidget);
      expect(find.text('Team + individual'), findsOneWidget);
      expect(find.text('4 criteria'), findsOneWidget);
      expect(find.text('100% total weight'), findsOneWidget);
      // Sections follow display order, not the order criteria arrived in.
      final system = tester.getTopLeft(find.text('System')).dy;
      final oral = tester.getTopLeft(find.text('Oral defense')).dy;
      expect(system, lessThan(oral));
      if (width < 480) {
        expect(find.text('Team · 40 pts · 70%'), findsOneWidget);
        expect(find.text('Individual · 30 pts · 30%'), findsOneWidget);
      } else {
        expect(find.text('70%'), findsOneWidget);
        expect(find.text('40'), findsOneWidget);
      }
    });
  }
}
