import 'package:defensys/screens/web/admin/defense_board/components/schedule_manager_dialog.dart';
import 'dart:convert';
import 'package:defensys/services/authenticated_client.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:defensys/screens/web/admin/defense_board/components/schedule_group_actions.dart';
import 'package:defensys/services/defense_board_provider.dart';
import 'package:defensys/services/app/data_refresh_provider.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/shadcn/defensys_workflow_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../helpers/capture_preview.dart';

class _Client extends Mock implements AuthenticatedHttpClient {}

Map<String, dynamic> entry(
  int id, {
  bool protected = false,
  bool recorded = false,
  String scope = 'capstone',
}) => {
  'id': id,
  'scope': scope,
  'team_name': id == 1 ? 'Team SkyLedger' : 'Team BioPulse',
  'stage_label': 'Concept Proposal',
  'defense_stage_id': 1,
  'session_id': id == 1 ? 'morning' : 'afternoon',
  'section': id == 1 ? 'A' : 'B',
  'year_level': '4th Year',
  'date': '2026-10-20',
  'start_time': id == 1 ? '08:00:00' : '09:00:00',
  'room': 'Room 301',
  'status': 'scheduled',
  'can_edit': true,
  'can_reschedule': !recorded,
  'revision': id,
  'can_delete': !protected,
  'blockers': protected ? ['Panel evaluations submitted.'] : [],
  'panelist_ids': id == 1 ? [101, 102] : [101],
  'panelist_names': id == 1
      ? ['Maricel Suarez', 'Jonathan Beltran']
      : ['Maricel Suarez'],
  'chair_panelist_id': 101,
  'external_evaluator_ids': [],
  'submitted_panelist_ids': recorded ? [101] : [],
};

class Board extends DefenseBoardNotifier {
  Board({this.recorded = false, this.failSave = false});
  final bool recorded, failSave;
  final List<Map<String, dynamic>> calls = [];
  @override
  DefenseBoardState build() => const DefenseBoardState();
  @override
  Future<Map<String, dynamic>> managementContext() async => {
    'entries': [entry(1), entry(2, protected: true, recorded: recorded)],
    'expected_revisions': {'1': 1, '2': 2},
    'active_semester': {'display_name': '1st Semester, A.Y. 2026–2027'},
    'panelists': people,
    'faculty': people,
    'external_evaluators': [],
  };
  static const people = [
    {'id': 101, 'name': 'Maricel Suarez'},
    {'id': 102, 'name': 'Jonathan Beltran'},
    {'id': 103, 'name': 'Elena Reyes'},
  ];
  @override
  Future<Map<String, dynamic>> operation(Map<String, dynamic> data) async {
    calls.add(data);
    if (data['action'] == 'preview_update') {
      return {
        'updated': (data['schedule_ids'] as List).length,
        'unchanged': 0,
        'entries': [
          for (final id in data['schedule_ids'])
            {
              'id': id,
              'team_name': id == 1 ? 'Team SkyLedger' : 'Team BioPulse',
              'will_change': true,
              'changes': [
                {
                  'label': 'Faculty panel',
                  'before': 'Maricel Suarez',
                  'after': 'Maricel Suarez, Elena Reyes',
                },
                if ((data['changes'] as Map).containsKey('room'))
                  {
                    'label': 'Room',
                    'before': 'Room 301',
                    'after': data['changes']['room'],
                  },
              ],
            },
        ],
      };
    }
    if (failSave) {
      throw Exception(
        'These records changed. Refresh and review the selection before saving.',
      );
    }
    return {
      'updated': (data['schedule_ids'] as List).length,
      'unchanged': 0,
      'deleted': 1,
      'protected': 1,
    };
  }

  @override
  Future<List<Map<String, dynamic>>> scheduleHistory(
    int id, {
    bool session = false,
  }) async => [
    {
      'team_name': 'Team SkyLedger',
      'summary': 'Faculty panel updated',
      'actor': 'Admin Reyes',
      'created_at': '2026-10-04T13:00:00+08:00',
      'reason': 'Emergency replacement confirmed',
      'changes': [
        {
          'label': 'Faculty panel',
          'before': 'Maricel Suarez',
          'after': 'Maricel Suarez, Elena Reyes',
        },
      ],
    },
  ];
}

Future<void> pump(
  WidgetTester tester,
  Widget dialog,
  Board board, {
  double width = 1100,
  bool dark = false,
  bool choose = true,
  double height = 1050,
  AuthenticatedHttpClient? client,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        defenseBoardProvider.overrideWith(() => board),
        if (client != null)
          authenticatedHttpClientProvider.overrideWithValue(client),
      ],
      child: RepaintBoundary(
        key: const ValueKey('manager-preview'),
        child: MaterialApp(
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showDialog<void>(context: context, builder: (_) => dialog),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  if (choose &&
      find.byKey(const ValueKey('manager-continue')).evaluate().isNotEmpty) {
    await tester.tap(find.byKey(const ValueKey('manager-continue')));
    await tester.pumpAndSettle();
  }
}

Future<void> tap(WidgetTester t, String text) async {
  final f = find.text(text).last;
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> input(WidgetTester t, String key, String value) async {
  final f = find.descendant(
    of: find.byKey(ValueKey(key)),
    matching: find.byType(EditableText),
  );
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.enterText(f, value);
  await t.pumpAndSettle();
}

Future<void> select(WidgetTester t, String label, String option) async {
  final field = find.byWidgetPredicate(
    (w) => w is WorkflowSelect && w.label == label,
  );
  final f = find.descendant(
    of: field,
    matching: find.byType(ShadSelect<String>),
  );
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
  await t.tap(find.widgetWithText(ShadOption<String>, option).last);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() => registerFallbackValue(Uri()));
  setUpAll(() => loadPreviewFonts(force: true));
  testWidgets(
    'the shared schedule manager updates a re-demo through its typed operation',
    (t) async {
      final board = Board();
      final client = _Client();
      final item = {
        'id': 7,
        're_demo_id': 7,
        'activity_type': 're_demo',
        'team_name': 'Team EcoSort',
        'scope': 'capstone',
        'scheduled_date': '2026-11-20',
        'start_time': '10:00',
        'slot_duration': 20,
        'room': 'Room 301',
        'chair_id': 101,
        'documenter_id': 103,
        'panelists': [
          {'id': 101, 'name': 'Maricel Suarez'},
          {'id': 102, 'name': 'Jonathan Beltran'},
        ],
        'status': 'scheduled',
        'revision': 3,
        'semester_starts_on': '2026-11-01',
        'semester_ends_on': '2027-03-31',
      };
      when(() => client.get(any())).thenAnswer(
        (_) async => http.Response(jsonEncode({'appointment': item}), 200),
      );
      Map? sent;
      when(
        () => client.post(
          any(),
          headers: any(named: 'headers'),
          body: any(named: 'body'),
        ),
      ).thenAnswer((call) async {
        sent = jsonDecode(call.namedArguments[#body] as String) as Map;
        return http.Response(jsonEncode({'appointment': item}), 200);
      });
      await pump(
        t,
        ScheduleManagerDialog(
          schedule: {...entry(1), ...item, 'id': 'redemo:7'},
          initialScope: 'schedule',
          initialTab: 'room',
        ),
        board,
        client: client,
      );
      await input(t, 'manager-room', 'Room 302');
      await input(
        t,
        'manager-reason',
        'Room reassigned for the demonstration.',
      );
      await tap(t, 'Review changes');
      expect(find.text('Room 302'), findsWidgets);
      await tap(t, 'Save changes');
      expect(sent?['action'], 'reschedule');
      expect(sent?['room'], 'Room 302');
      expect(sent?['revision'], 3);
      expect(sent?['panelist_ids'], [101, 102]);
      expect(sent?['documenter_id'], 103);
      expect(board.calls, isEmpty);
      expect(find.text('Changes saved'), findsOneWidget);
      final container = ProviderScope.containerOf(
        t.element(find.byType(ScheduleManagerDialog)),
      );
      expect(container.read(dataRefreshProvider)[DataArea.dashboard], 1);
      expect(container.read(dataRefreshProvider)[DataArea.scheduler], 1);
      expect(t.takeException(), isNull);
    },
  );
  for (final size in const [Size(320, 760), Size(390, 844), Size(1100, 768)]) {
    for (final dark in [false, true]) {
      testWidgets(
        'guided manager fits $size dark=$dark and starts with one session',
        (t) async {
          final board = Board();
          await pump(
            t,
            const ScheduleManagerDialog(),
            board,
            choose: false,
            width: size.width,
            height: size.height,
            dark: dark,
          );
          expect(find.text('A session'), findsOneWidget);
          expect(find.text('Team SkyLedger'), findsOneWidget);
          expect(find.text('Team BioPulse'), findsNothing);
          expect(find.text('What would you like to do?'), findsNothing);
          expect(board.calls, isEmpty);
          await capturePreview(
            t,
            find.byKey(const ValueKey('manager-preview')),
            'manager-guided-selection-${size.width.toInt()}-$dark',
          );
          await tap(t, 'Continue');
          expect(
            find.byKey(const ValueKey('manager-selection-summary')),
            findsOneWidget,
          );
          expect(find.text('1 defense selected'), findsOneWidget);
          expect(find.text('What would you like to do?'), findsOneWidget);
          expect(find.text('Make a change above to continue.'), findsOneWidget);
          expect(
            find.text('Apply these people changes to this and future stages'),
            findsNothing,
          );
          await capturePreview(
            t,
            find.byKey(const ValueKey('manager-preview')),
            'manager-guided-edit-${size.width.toInt()}-$dark',
          );
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'custom selection starts empty and searches without changing unselected defenses',
    (t) async {
      final board = Board();
      await pump(t, const ScheduleManagerDialog(), board, choose: false);
      await select(t, 'Apply to', 'Selected defenses');
      expect(
        t
            .widget<ShadButton>(find.byKey(const ValueKey('manager-continue')))
            .enabled,
        false,
      );
      await input(t, 'manager-selection-search', 'No matching team');
      expect(find.text('No teams match your search.'), findsOneWidget);
      await input(t, 'manager-selection-search', 'BioPulse');
      expect(find.textContaining('Team SkyLedger'), findsNothing);
      await tap(t, 'Team BioPulse · Concept Proposal · 2026-10-20 09:00');
      expect(board.calls, isEmpty);
      await tap(t, 'Continue');
      await select(t, 'Add panelist', 'Elena Reyes');
      await input(
        t,
        'manager-reason',
        'Additional evaluator for the selected team.',
      );
      await tap(t, 'Review changes');
      expect(board.calls.single['schedule_ids'], [2]);
      expect(board.calls.single['action'], 'preview_update');
      await tap(t, 'Back');
      expect(find.text('Added'), findsOneWidget);
      expect(board.calls.length, 1);
    },
  );

  testWidgets(
    'changing the session preserves drafts and reviews the new selection only',
    (t) async {
      final board = Board();
      await pump(t, const ScheduleManagerDialog(), board);
      await select(t, 'Add panelist', 'Elena Reyes');
      await input(
        t,
        'manager-reason',
        'Extra panelist for the selected session.',
      );
      await t.tap(find.byKey(const ValueKey('manager-change-selection')));
      await t.pumpAndSettle();
      await select(
        t,
        'Session',
        'Concept Proposal · 20 Oct 2026 · 09:00 · Room 301',
      );
      await tap(t, 'Continue');
      expect(find.text('Added'), findsOneWidget);
      await tap(t, 'Review changes');
      expect(board.calls.single['schedule_ids'], [2]);
      expect(
        board.calls.single['reason'],
        'Extra panelist for the selected session.',
      );
    },
  );
  testWidgets(
    'stage status uses the central workflow and can return to edit tabs',
    (t) async {
      final b = Board();
      await pump(
        t,
        const ScheduleManagerDialog(
          initialScope: 'stage',
          initialAction: 'status',
          initialTab: 'status',
        ),
        b,
      );
      await select(t, 'New status', 'Postponed');
      await select(t, 'What would you like to do?', 'Edit schedules');
      expect(
        find.byWidgetPredicate(
          (w) => w is WorkflowSelect && w.label == 'Add panelist',
        ),
        findsOneWidget,
      );
      await select(t, 'What would you like to do?', 'Change status');
      await input(
        t,
        'manager-reason',
        'The stage is postponed because the campus is closed.',
      );
      await tap(t, 'Review changes');
      expect(b.calls.single['schedule_ids'], [1, 2]);
      expect(b.calls.single['changes'], {'operation_state': 'postponed'});
    },
  );
  testWidgets(
    'central manager preserves panel drafts across tabs and reviews all changes',
    (t) async {
      final b = Board();
      await pump(t, const ScheduleManagerDialog(initialScope: 'semester'), b);
      expect(find.text('Manage schedules'), findsOneWidget);
      await select(t, 'Add panelist', 'Elena Reyes');
      expect(find.text('Added'), findsOneWidget);
      await tap(t, 'Room');
      await input(t, 'manager-room', 'Room 302');
      await tap(t, 'Panel');
      expect(find.text('Elena Reyes'), findsOneWidget);
      expect(find.text('Added'), findsOneWidget);
      await input(
        t,
        'manager-reason',
        'Additional panelist and replacement room confirmed.',
      );
      await capturePreview(
        t,
        find.byKey(const ValueKey('manager-preview')),
        'manager-pending-desktop',
      );
      await tap(t, 'Review changes');
      expect(b.calls.single['action'], 'preview_update');
      final changes = b.calls.single['changes'] as Map;
      expect(changes['panel_change'], {
        'action': 'add',
        'panelist_ids': [103],
      });
      expect(changes['room'], 'Room 302');
      expect(b.calls.single['target'], 'management_selected');
      expect(b.calls.single['expected_revisions'], {'1': 1, '2': 2});
      expect(find.text('Room 302'), findsNWidgets(2));
      await capturePreview(
        t,
        find.byKey(const ValueKey('manager-preview')),
        'manager-review-desktop',
      );
      await tap(t, 'Save changes');
      expect(b.calls.last['action'], 'update');
      expect(find.text('Changes saved'), findsOneWidget);
    },
  );
  testWidgets('section scope selects only that year and section', (t) async {
    final b = Board();
    await pump(t, const ScheduleManagerDialog(), b, choose: false);
    await select(t, 'Apply to', 'An academic section');
    await select(t, 'Section', '4th Year · B');
    await tap(t, 'Continue');
    await select(t, 'Add panelist', 'Elena Reyes');
    await input(t, 'manager-reason', 'Panelist added for this section.');
    await tap(t, 'Review changes');
    expect(b.calls.single['schedule_ids'], [2]);
    expect(b.calls.single['expected_revisions'], {'2': 2});
  });
  testWidgets(
    'room changes require explicit exclusion and do not drop other tab drafts',
    (t) async {
      final b = Board(recorded: true);
      await pump(t, const ScheduleManagerDialog(initialScope: 'semester'), b);
      await select(t, 'Add panelist', 'Elena Reyes');
      await tap(t, 'Room');
      await input(t, 'manager-room', 'Room 302');
      await input(
        t,
        'manager-reason',
        'Additional room and panelist confirmed.',
      );
      expect(
        t
            .widget<ShadButton>(
              find.widgetWithText(ShadButton, 'Review changes'),
            )
            .enabled,
        false,
      );
      await tap(t, 'Exclude defenses with recorded evaluations');
      await tap(t, 'Review changes');
      expect(b.calls.single['schedule_ids'], [1]);
      expect(
        (b.calls.single['changes'] as Map).keys,
        containsAll(['panel_change', 'room']),
      );
    },
  );
  testWidgets(
    'removal has an undo indicator and protects submitted evaluators',
    (t) async {
      final b = Board(recorded: true);
      await pump(t, const ScheduleManagerDialog(initialScope: 'semester'), b);
      await select(t, 'Panel change', 'Remove panelist');
      await select(t, 'Panelist to remove', 'Jonathan Beltran');
      expect(find.text('Will be removed'), findsOneWidget);
      await tap(t, 'Undo');
      expect(find.text('Will be removed'), findsNothing);
      expect(
        find.textContaining('Submitted evaluators stay assigned'),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'deletion explains recorded activity and requires eligible-only acknowledgement',
    (t) async {
      final b = Board();
      await pump(t, const ScheduleManagerDialog(initialScope: 'semester'), b);
      await select(t, 'What would you like to do?', 'Delete schedules');
      expect(find.text('1 can be deleted'), findsOneWidget);
      expect(find.text('1 will be kept'), findsOneWidget);
      await tap(t, 'What counts as recorded activity?');
      expect(find.textContaining('Scores (including 0)'), findsOneWidget);
      await input(
        t,
        'manager-reason',
        'Duplicate schedule created during import.',
      );
      expect(
        t
            .widget<ShadButton>(
              find.widgetWithText(ShadButton, 'Review deletion'),
            )
            .enabled,
        false,
      );
      await tap(
        t,
        'Delete eligible schedules only. Keep 1 protected schedules.',
      );
      await tap(t, 'Review deletion');
      expect(find.text('Delete 1 schedule'), findsOneWidget);
      await tap(t, 'Delete 1 schedule');
      expect(b.calls.single['empty_only'], true);
      expect(b.calls.single['schedule_ids'], [1, 2]);
    },
  );
  testWidgets('stale save preserves drafts and provides refresh', (t) async {
    final b = Board(failSave: true);
    await pump(t, const ScheduleManagerDialog(), b);
    await select(t, 'Add panelist', 'Elena Reyes');
    await input(t, 'manager-reason', 'An additional panelist is needed.');
    await tap(t, 'Review changes');
    await tap(t, 'Save changes');
    expect(find.text('Refresh records'), findsOneWidget);
    expect(find.text('Added'), findsOneWidget);
    await tap(t, 'Refresh records');
    expect(find.text('Added'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'session shortcut opens the same manager with a session preselected',
    (t) async {
      final b = Board();
      await pump(
        t,
        ScheduleGroupActions(
          schedule: {
            'id': 1,
            'scope': 'capstone',
            'stage_label': 'Concept Proposal',
          },
        ),
        b,
      );
      await t.tap(find.byIcon(LucideIcons.ellipsis));
      await t.pumpAndSettle();
      await tap(t, 'Edit session');
      expect(find.text('Manage schedules'), findsOneWidget);
      expect(find.text('Session · Concept Proposal'), findsOneWidget);
      await select(t, 'Add panelist', 'Elena Reyes');
      await input(
        t,
        'manager-reason',
        'Additional panelist for the morning session.',
      );
      await tap(t, 'Review changes');
      expect(b.calls.single['schedule_ids'], [1]);
    },
  );
  testWidgets('history includes author time reason and before-after values', (
    t,
  ) async {
    await pump(
      t,
      const ScheduleHistoryDialog(scheduleId: 1, session: true),
      Board(),
    );
    expect(
      find.text('Reason: Emergency replacement confirmed'),
      findsOneWidget,
    );
    expect(find.textContaining('Admin Reyes'), findsOneWidget);
    expect(find.text('Maricel Suarez, Elena Reyes'), findsOneWidget);
  });
  testWidgets('dark narrow manager fits and PIT omits documenter', (t) async {
    final b = Board();
    await pump(t, const ScheduleManagerDialog(), b, width: 390, dark: true);
    await select(t, 'Add panelist', 'Elena Reyes');
    await capturePreview(
      t,
      find.byKey(const ValueKey('manager-preview')),
      'manager-pending-mobile-dark',
    );
    expect(t.takeException(), isNull);
    await t.ensureVisible(
      find.byKey(const ValueKey('manager-change-selection')),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('manager-change-selection')));
    await t.pumpAndSettle();
    await select(t, 'Defense type', 'PIT');
    expect(find.text('Documenter'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
