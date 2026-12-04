import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:defensys/screens/web/admin/defense_stages/widgets/pipeline_position_selector.dart';

List<Map<String, dynamic>> _stages(int count, {Set<int> locked = const {}}) => [
  for (var i = 1; i <= count; i++)
    {'id': i, 'label': 'Milestone $i', 'display_order': i, 'is_locked': locked.contains(i)},
];

bool _locked(Map<String, dynamic> stage) => stage['is_locked'] == true;

void main() {
  Future<void> pumpPosition(
    WidgetTester tester,
    int count, {
    bool locked = false,
    int? selected,
    int minPosition = 1,
    bool editing = false,
    int? initialOrder,
    ValueChanged<int>? onChanged,
  }) => tester.pumpWidget(
    MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 320,
      child: PipelinePositionSelector(selectedPosition: selected ?? count, totalSlots: count,
        existingStages: _stages(count), minPosition: minPosition, editing: editing,
        initialOrder: initialOrder, currentStageName: 'Current milestone',
        onPositionChanged: onChanged ?? (_) {}, isLocked: locked,
        lockReason: locked ? 'This stage already has assessment records.' : null))))));

  ShadSelect<int> select(WidgetTester tester) =>
      tester.widget<ShadSelect<int>>(find.byType(ShadSelect<int>));

  testWidgets('adding more stages does not make stage details taller', (tester) async {
    await pumpPosition(tester, 1);
    final firstHeight = tester.getSize(find.byType(PipelinePositionSelector)).height;
    await pumpPosition(tester, 20);
    expect(tester.getSize(find.byType(PipelinePositionSelector)).height, firstHeight);
    expect(firstHeight, lessThan(100));
    expect(find.text('Position 20 of 20'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('locked stage cannot be moved and explains why', (tester) async {
    await pumpPosition(tester, 4, locked: true, selected: 2, editing: true, initialOrder: 2, minPosition: 2);
    expect(find.text('This stage already has assessment records.'), findsOneWidget);
    expect(select(tester).enabled, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new stage can only be placed after locked stages', (tester) async {
    int? picked;
    // Stages 1-2 are locked, so a new (4th) stage may go to position 3 or 4.
    await pumpPosition(tester, 4, minPosition: 3, onChanged: (v) => picked = v);
    expect(select(tester).enabled, isTrue);
    expect(find.text("Can't be placed before locked stages."), findsOneWidget);
    await tester.tap(find.byType(ShadSelect<int>));
    await tester.pumpAndSettle();
    expect(find.text('3 · After Milestone 2'), findsOneWidget);
    expect(find.text('4 · After Milestone 3'), findsOneWidget);
    expect(find.textContaining('1 ·'), findsNothing);
    expect(find.textContaining('2 ·'), findsNothing);
    await tester.tap(find.text('3 · After Milestone 2'));
    await tester.pumpAndSettle();
    expect(picked, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unlocked stage before a locked one may stay in place', (tester) async {
    // Editing stage 1 while stage 2 is locked: keep 1, or move after stage 2.
    await pumpPosition(tester, 3, selected: 1, editing: true, initialOrder: 1, minPosition: 2);
    await tester.tap(find.byType(ShadSelect<int>));
    await tester.pumpAndSettle();
    expect(find.text('1 · First stage'), findsOneWidget);
    expect(find.text('2 · After Milestone 2'), findsOneWidget);
    expect(find.text('3 · After Milestone 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('movable position matches the server ordering rule', () {
    // New stage after locked stages 1-2.
    expect(firstMovablePosition(_stages(3, locked: {1, 2}), isLocked: _locked), 3);
    // Unlocked stage 1 ahead of locked stage 2 can land right after it.
    expect(firstMovablePosition(_stages(3, locked: {2}), isLocked: _locked, currentStageId: 1), 2);
    // Unlocked stage 3 behind locked stage 2.
    expect(firstMovablePosition(_stages(3, locked: {2}), isLocked: _locked, currentStageId: 3), 3);
    expect(firstMovablePosition(_stages(3), isLocked: _locked), 1);
  });
}
