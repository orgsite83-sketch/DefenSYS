import 'package:defensys/models/documenter_assignment.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/minutes/documenter_assignment_tile.dart';
import 'package:defensys/widgets/repository/stage_next_step.dart';
import 'package:defensys/widgets/shadcn/defensys_shadcn_scope.dart';
import 'package:defensys/widgets/defense/defense_minutes_panel.dart';
import 'package:defensys/widgets/defense/system_defense_records.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget panel, {
  double width = 390,
  bool dark = false,
}) async {
  await tester.binding.setSurfaceSize(Size(width, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
      home: Scaffold(
        body: Padding(padding: const EdgeInsets.all(16), child: panel),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final (status, label, badge) in [
    (null, 'Not started', 'Pending'),
    ('draft', 'Draft in progress', 'Drafting'),
    ('submitted', 'Awaiting adviser signature', 'Signing'),
    (
      'adviser_signed',
      'Signed by adviser; awaiting final signature',
      'Signing',
    ),
    ('completed', 'Finalized', 'Complete'),
  ]) {
    testWidgets('minutes panel shows signing progress for $status', (
      tester,
    ) async {
      await _pump(
        tester,
        DefenseMinutesPanel(status: status, statusLabel: label),
      );
      expect(find.text('Defense minutes'), findsOneWidget);
      expect(find.text(label), findsOneWidget);
      expect(find.text(badge), findsOneWidget);
      expect(find.text('Adviser signs'), findsOneWidget);
      expect(find.text('Chair signs'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final dark in [false, true]) {
    for (final width in [320.0, 1024.0]) {
      testWidgets('finalized minutes offer the PDF '
          '(${dark ? 'dark' : 'light'}, $width)', (tester) async {
        var opened = false;
        await _pump(
          tester,
          DefenseMinutesPanel(
            status: 'completed',
            statusLabel: 'Finalized',
            actionLabel: 'View final minutes',
            onOpen: () => opened = true,
          ),
          width: width,
          dark: dark,
        );
        final button = find.byKey(const ValueKey('defense-minutes-open'));
        final panel = tester.getRect(
          find.byKey(const ValueKey('defense-minutes-panel')),
        );
        // Full-width tap target on phones, natural width on larger screens.
        if (width < 420) {
          expect(tester.getSize(button).width, greaterThan(panel.width - 40));
        } else {
          expect(tester.getSize(button).width, lessThan(panel.width / 2));
        }
        await tester.tap(find.text('View final minutes'));
        expect(opened, isTrue);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('minutes that are not required skip the signing tracker', (
    tester,
  ) async {
    await _pump(
      tester,
      const DefenseMinutesPanel(
        status: null,
        statusLabel: 'Not required for this defense',
        notRequired: true,
      ),
    );
    expect(find.text('Not required for this defense'), findsOneWidget);
    expect(find.text('Adviser signs'), findsNothing);
    expect(find.text('Pending'), findsNothing);
  });

  testWidgets('Defense tab history lists only earlier signed minutes', (
    tester,
  ) async {
    Widget history(List<Map<String, dynamic>> records) => ProviderScope(
      child: SystemDefenseRecords(
        historyOnly: true,
        items: [
          {
            'label': 'Signed Minutes - Final Defense',
            'schedule_id': 2,
            'completed': true,
            'status_label': 'Finalized',
            'records': records,
          },
        ],
      ),
    );

    await _pump(tester, history(const []));
    expect(find.text('Earlier minutes'), findsNothing);
    expect(find.text('Signed Minutes - Final Defense'), findsNothing);

    await _pump(
      tester,
      history([
        {'schedule_id': 1, 'completed': true, 'date': '2025-10-02'},
        {
          'schedule_id': 2,
          'completed': true,
          'retained_versions': [
            {'id': 5},
          ],
        },
      ]),
    );
    expect(find.text('Earlier minutes'), findsOneWidget);
    expect(find.text('View signed minutes · 2025-10-02'), findsOneWidget);
    expect(find.text('View retained signed version'), findsOneWidget);
    expect(find.text('View signed PDF'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('minutesSigningSteps', () {
    List<(String, StagePathState)> read(List<StagePathStep> steps) => [
      for (final step in steps) (step.caption, step.state),
    ];

    test('documenter drafting is the first signature in progress', () {
      expect(read(minutesSigningSteps('draft')), [
        ('In progress', StagePathState.current),
        ('To sign', StagePathState.upcoming),
        ('To sign', StagePathState.upcoming),
      ]);
    });

    test('submitted minutes wait on the named adviser', () {
      expect(
        read(
          minutesSigningSteps(
            'submitted',
            names: ['Ana Cruz', 'Prof. Santos', 'Administrator'],
          ),
        ),
        [
          ('Signed', StagePathState.done),
          ('Prof. Santos', StagePathState.current),
          ('Administrator', StagePathState.upcoming),
        ],
      );
    });

    test('the signer whose turn it is sees it', () {
      final steps = minutesSigningSteps('adviser_signed', yourTurn: true);
      expect(steps.last.caption, 'Your turn');
      expect(steps.last.state, StagePathState.current);
    });

    test('finalized minutes carry all three signatures', () {
      expect(
        minutesSigningSteps(
          'completed',
        ).every((step) => step.state == StagePathState.done),
        isTrue,
      );
    });
  });

  testWidgets('adviser signature is the primary action when it is their turn', (
    tester,
  ) async {
    var opened = false;
    await _pump(
      tester,
      DefenseMinutesPanel(
        status: 'submitted',
        statusLabel: 'Awaiting adviser signature',
        yourTurn: true,
        actionLabel: 'Review and sign minutes',
        onOpen: () => opened = true,
      ),
    );
    expect(find.text('Your turn'), findsOneWidget);
    expect(find.text('Review and sign minutes'), findsOneWidget);
    expect(find.byIcon(Icons.draw_outlined), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('defense-minutes-open')));
    expect(opened, isTrue);
  });

  Map<String, dynamic> session(String? minutes, {String status = 'done'}) => {
    'id': 4,
    'team_name': 'Team Alpha',
    'defense_stage_label': 'Final Defense',
    'scheduled_date': '2025-11-13',
    'start_time': '16:00:00',
    'room': '301',
    'status': status,
    'minutes_status': minutes,
  };

  for (final wide in [false, true]) {
    testWidgets('documenter rows show which signature is pending '
        '(${wide ? 'desktop' : 'phone'})', (tester) async {
      await _pump(
        tester,
        SingleChildScrollView(
          child: DefensysShadcnScope(
            child: DocumenterAssignmentTile(
              assignment: DocumenterAssignment(session('adviser_signed')),
              wide: wide,
              onOpen: () {},
              onPreview: () {},
            ),
          ),
        ),
        width: wide ? 1280 : 390,
      );
      expect(
        find.byKey(const ValueKey('documenter-minutes-tracker-4')),
        findsOneWidget,
      );
      expect(find.text('Documenter'), findsOneWidget);
      expect(find.text('Chair'), findsOneWidget);
      expect(find.text('Awaiting chairman signature'), findsOneWidget);
      // Dense rows keep captions out; the status line already explains.
      expect(find.text('Signed'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('cancelled sessions keep their plain status line', (
    tester,
  ) async {
    await _pump(
      tester,
      DefensysShadcnScope(
        child: DocumenterAssignmentTile(
          assignment: DocumenterAssignment(session(null, status: 'cancelled')),
          wide: false,
          onOpen: () {},
          onPreview: () {},
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('documenter-minutes-tracker-4')),
      findsNothing,
    );
  });
}
