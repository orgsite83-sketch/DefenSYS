import 'package:defensys/screens/app/student/team/next_defense_card.dart';
import 'package:defensys/screens/app/student/team_tab.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/capture_preview.dart';
import '../helpers/pump_app.dart';

/// Mirrors the real Site Avengers screen: registrar ALL-CAPS names, a 24-hour
/// start time, three configured stages, and peer evaluation open with one of
/// three teammates already reviewed.
Map<String, dynamic> _pendingPeerData() => {
  'student': {'id': 2, 'username': 'vclaveria'},
  'team': {
    'id': 5,
    'name': 'Site Avengers',
    'projectTitle': 'DefenSYS: A Cross-Platform Capstone and PIT Management System',
    'isCapstone': true,
    'currentStage': 'Final Defense',
    'section': 'BSIT-4A',
    'semester': '1st Semester',
    'schoolYear': '2026-2027',
    'adviserName': 'HANES ONGOS',
  },
  'current_stage': 'Final Defense',
  'stage_options': ['Proposal', 'Pre-Final', 'Final Defense'],
  'members': [
    {'id': 1, 'name': 'JAZH TENE D ORALE', 'isLeader': true},
    {'id': 2, 'name': 'VINCE REY L CLAVERIA', 'username': 'vclaveria'},
    {'id': 3, 'name': 'ALYSSA MAE C RODRIGUEZ'},
    {'id': 4, 'name': 'ALWINA D BACALING'},
  ],
  'stages': [
    {'stage_label': 'Proposal', 'is_officially_complete': true},
    {'stage_label': 'Pre-Final', 'is_officially_complete': true},
    {
      'stage_label': 'Final Defense',
      'peer_eval_allowed': true,
      'my_peer_submissions': [
        {'evaluatee_id': 3},
      ],
      'schedule': {
        'date': '2026-11-13',
        'start_time': '16:00:00',
        'room': 'Smart Room',
      },
    },
  ],
};

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      'open peer evaluation is asked for once with progress (${dark ? 'dark' : 'light'})',
      (tester) async {
        tester.view.physicalSize = const Size(390, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await loadPreviewFonts();
        int? tab;
        int? subTab;
        await pumpDefensysWidget(
          tester,
          RepaintBoundary(
            key: const ValueKey('team-redesign'),
            child: TeamTab(
              studentData: _pendingPeerData(),
              onSelectTab: (index, {subTabIndex}) {
                tab = index;
                subTab = subTabIndex;
              },
            ),
          ),
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
        );
        await capturePreview(
          tester,
          find.byKey(const ValueKey('team-redesign')),
          'student-team-redesign-${dark ? 'dark' : 'light'}',
        );

        // Readable names, adviser and time.
        expect(find.text('Jazh Tene D. Orale'), findsOneWidget);
        expect(find.text('Vince Rey L. Claveria'), findsOneWidget);
        expect(find.text('JAZH TENE D ORALE'), findsNothing);
        expect(find.text('Adviser · Hanes Ongos'), findsOneWidget);
        expect(find.text('4:00 PM'), findsOneWidget);
        expect(find.text('16:00:00'), findsNothing);
        expect(find.text('Smart Room'), findsOneWidget);
        expect(find.text('NOV'), findsOneWidget);

        // Full title is no longer truncated to one line.
        expect(
          find.text('DefenSYS: A Cross-Platform Capstone and PIT Management System'),
          findsOneWidget,
        );

        // Stage tracker lists the pipeline; the active stage is also the title.
        expect(find.text('Proposal'), findsOneWidget);
        expect(find.text('Pre-Final'), findsOneWidget);
        expect(find.text('Final Defense'), findsNWidgets(2));

        // One peer-evaluation call to action with live progress. Progress
        // counts all four members because self-evaluation is required too.
        expect(find.text('1 / 4'), findsOneWidget);
        expect(find.text('3 evaluations left'), findsOneWidget);
        expect(find.text('Review pending'), findsNWidgets(2));
        expect(find.text('Self-evaluation pending'), findsOneWidget);
        expect(find.text('Reviewed'), findsOneWidget);
        expect(find.text('You'), findsOneWidget);
        expect(find.text('Leader'), findsOneWidget);
        expect(find.text('Reviews Pending'), findsNothing);
        expect(find.text('Evaluate'), findsNothing);

        await tester.ensureVisible(find.text('Continue evaluations'));
        await tester.tap(find.text('Continue evaluations'));
        expect(tab, 1);
        expect(subTab, 2);

        tab = null;
        subTab = null;
        await tester.ensureVisible(find.text('Alwina D. Bacaling'));
        await tester.tap(find.text('Alwina D. Bacaling'));
        expect(tab, 1);
        expect(subTab, 2);

        // Your own row opens the self-evaluation.
        tab = null;
        await tester.ensureVisible(find.text('Vince Rey L. Claveria'));
        await tester.tap(find.text('Vince Rey L. Claveria'));
        expect(tab, 1);

        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('finished peer evaluation collapses to one confirmation line', (
    tester,
  ) async {
    final data = _pendingPeerData()..['myPeerEvalComplete'] = true;
    (data['stages'] as List).last['my_peer_submissions'] = [
      {'evaluatee_id': 1},
      {'evaluatee_id': 2},
      {'evaluatee_id': 3},
      {'evaluatee_id': 4},
    ];
    int? tab;
    await pumpDefensysWidget(
      tester,
      TeamTab(
        studentData: data,
        onSelectTab: (index, {subTabIndex}) => tab = index,
      ),
    );

    expect(find.text('Peer reviews submitted'), findsOneWidget);
    expect(find.text('4 / 4'), findsOneWidget);
    expect(find.text('Reviewed'), findsNWidgets(3));
    expect(find.text('Self-evaluated'), findsOneWidget);
    expect(find.text('Start evaluations'), findsNothing);
    expect(find.text('Review pending'), findsNothing);
    await tester.ensureVisible(find.text('Peer reviews submitted'));
    await tester.tap(find.text('Peer reviews submitted'));
    expect(tab, 1);
  });

  testWidgets('roster shows roles, not review status, when peer eval is closed', (
    tester,
  ) async {
    final data = _pendingPeerData();
    (data['stages'] as List).last['peer_eval_allowed'] = false;
    await pumpDefensysWidget(tester, TeamTab(studentData: data));

    expect(find.text('Start evaluations'), findsNothing);
    expect(find.text('Continue evaluations'), findsNothing);
    expect(find.text('Peer evaluation'), findsNothing);
    expect(find.text('Review pending'), findsNothing);
    expect(find.text('Team leader'), findsOneWidget);
    expect(find.text('Member'), findsNWidgets(3));
  });

  group('NextDefenseCard', () {
    Future<void> pumpCard(
      WidgetTester tester, {
      required Map<String, dynamic> schedule,
      required DateTime now,
      List<String> stages = const ['Proposal', 'Final Defense'],
      Map<String, dynamic>? grades,
    }) async {
      await pumpDefensysWidget(
        tester,
        SizedBox(
          width: 358,
          child: NextDefenseCard(
            activeStageName: 'Final Defense',
            isCapstone: true,
            stageOptions: stages,
            schedule: schedule,
            grades: grades,
            now: now,
          ),
        ),
      );
    }

    testWidgets('shows a calendar-day countdown', (tester) async {
      await pumpCard(
        tester,
        schedule: {'date': '2026-11-13', 'start_time': '16:00:00'},
        now: DateTime(2026, 11, 7, 22),
      );
      expect(find.text('In 6 days'), findsOneWidget);
      expect(find.text('FRI'), findsOneWidget);
      expect(find.text('13'), findsOneWidget);
    });

    testWidgets('says Today on the defense day', (tester) async {
      await pumpCard(
        tester,
        schedule: {'date': '2026-11-13', 'start_time': '16:00:00'},
        now: DateTime(2026, 11, 13, 8),
      );
      expect(find.text('Today'), findsOneWidget);
    });

    testWidgets('a past, ungraded defense shows results pending', (tester) async {
      await pumpCard(
        tester,
        schedule: {'date': '2026-11-13', 'start_time': '16:00:00'},
        now: DateTime(2026, 11, 20),
      );
      expect(find.text('Results pending'), findsOneWidget);
      expect(find.textContaining('In '), findsNothing);
    });

    testWidgets('absolute scheduled_at renders in Manila time', (tester) async {
      await pumpCard(
        // 08:00 UTC is 4:00 PM in Asia/Manila.
        schedule: {'scheduled_at': '2026-11-13T08:00:00Z', 'room': 'Smart Room'},
        now: DateTime(2026, 11, 12, 9),
        tester,
      );
      expect(find.text('4:00 PM'), findsOneWidget);
      expect(find.text('NOV'), findsOneWidget);
      expect(find.text('Tomorrow'), findsOneWidget);
    });

    for (final dark in [false, true]) {
      testWidgets(
        'five long stage names fit a phone without overflow (${dark ? 'dark' : 'light'})',
        (tester) async {
          await pumpDefensysWidget(
            tester,
            SizedBox(
              width: 358,
              child: NextDefenseCard(
                activeStageName: 'Colloquium',
                isCapstone: true,
                stageOptions: const [
                  'Concept Proposal',
                  'Project Proposal',
                  'Colloquium',
                  'Pre-Final Defense',
                  'Final Defense',
                ],
                schedule: const {'date': '2026-11-13', 'start_time': '08:30:00'},
                now: DateTime(2026, 11, 1),
              ),
            ),
            theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
          );
          expect(find.text('Pre-Final Defense'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
