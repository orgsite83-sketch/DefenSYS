import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/repository/stage_next_step.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _stage = 'Final Defense';

Map<String, dynamic> _file(
  String id, {
  String? status,
  String type = 'pre',
  bool required = true,
  String feedback = '',
}) => {
  'id': id,
  'label': id,
  'type': type,
  'required': required,
  'uploaded': status != null,
  if (status != null)
    'submission': {
      'status': status,
      'file_name': '$id.pdf',
      if (feedback.isNotEmpty) 'feedback': feedback,
    },
};

StageNextStep _resolve({
  List<Map<String, dynamic>> pre = const [],
  List<Map<String, dynamic>> post = const [],
  Map<String, dynamic> stage = const {},
  bool isCapstone = true,
  bool noEndorsementNeeded = false,
  bool postUnlocked = false,
}) => StageNextStep.resolve(
  stage: stage,
  stageLabel: _stage,
  pre: pre,
  post: post,
  isCapstone: isCapstone,
  noEndorsementNeeded: noEndorsementNeeded,
  postUnlocked: postUnlocked,
);

void main() {
  group('StageNextStep.resolve', () {
    test('missing files ask for the first missing upload', () {
      final step = _resolve(
        pre: [
          _file('Chapter 1-5', status: 'accepted'),
          _file('Endorsement Form'),
          _file('Plagiarism Report'),
        ],
      );
      expect(step.kind, StageNextStepKind.missing);
      expect(step.headline, '2 files left to upload');
      expect(step.focus?['id'], 'Endorsement Form');
      expect(step.actionLabel, 'Upload Endorsement Form');
      expect(step.progressCaption, '1 of 3 required files accepted');
      expect(step.path.first.state, StagePathState.current);
      expect(step.path.first.caption, '1 of 3 done');
    });

    test('revisions outrank missing files and surface the remark', () {
      final step = _resolve(
        pre: [
          _file('Endorsement Form'),
          _file('Chapter 1-5', status: 'rejected', feedback: 'Fix the RRL.'),
        ],
      );
      expect(step.kind, StageNextStepKind.revision);
      expect(step.headline, 'Chapter 1-5 needs revision');
      expect(step.remark, 'Fix the RRL.');
      expect(step.body, isEmpty);
      expect(step.path.first.state, StagePathState.attention);
    });

    test('submitted Capstone files wait for review', () {
      final step = _resolve(pre: [_file('Chapter 1-5', status: 'pending')]);
      expect(step.kind, StageNextStepKind.review);
      expect(step.actionLabel, isNull);
      expect(step.path.first.caption, 'In review');
    });

    test('accepted files hand off to adviser endorsement', () {
      final step = _resolve(pre: [_file('Chapter 1-5', status: 'accepted')]);
      expect(step.kind, StageNextStepKind.awaitingEndorsement);
      expect(step.headline, 'All files accepted');
      expect(step.body, contains('endorses your team for $_stage'));
      expect(step.path.map((s) => s.state), [
        StagePathState.done,
        StagePathState.current,
        StagePathState.upcoming,
      ]);
    });

    test('endorsed teams wait for a schedule', () {
      final step = _resolve(
        pre: [_file('Chapter 1-5', status: 'accepted')],
        stage: {'endorsed': true},
      );
      expect(step.kind, StageNextStepKind.awaitingSchedule);
      expect(step.headline, 'Endorsed for $_stage');
      expect(step.path.last.state, StagePathState.current);
    });

    test('an active schedule shows Manila date, time and room', () {
      final step = _resolve(
        pre: [_file('Chapter 1-5', status: 'accepted')],
        stage: {
          'endorsed': true,
          'has_active_schedule': true,
          'schedule': {
            // 9:00 AM in Asia/Manila on Friday, 12 Dec 2025.
            'scheduled_at': '2025-12-12T09:00:00+08:00',
            'room': 'Room 301',
          },
        },
      );
      expect(step.kind, StageNextStepKind.scheduled);
      expect(step.monthLabel, 'DEC');
      expect(step.dayLabel, '12');
      expect(step.headline, 'Friday · 9:00 AM');
      expect(step.room, 'Room 301');
      expect(step.path.every((s) => s.state == StagePathState.done), isTrue);
    });

    test('PIT counts submitted files and can skip endorsement', () {
      final step = _resolve(
        isCapstone: false,
        noEndorsementNeeded: true,
        pre: [_file('Poster', status: 'pending')],
      );
      expect(step.kind, StageNextStepKind.awaitingSchedule);
      expect(step.headline, 'Ready for scheduling');
      expect(step.path.map((s) => s.label), ['Files', 'Schedule']);
      expect(step.path.first.caption, 'Submitted');
    });

    test('re-defense returns to preparation with the attempt number', () {
      final step = _resolve(
        pre: [_file('Chapter 1-5', status: 'rejected')],
        stage: {
          'has_done_schedule': true,
          'grade': {'verdict': 'for_redefense', 'attempt_count': 2},
        },
      );
      expect(step.kind, StageNextStepKind.revision);
      expect(step.overline, 'Re-defense · Attempt #2');
    });

    test('after defense, open post files become the next step', () {
      final post = [
        _file('Final Manuscript', type: 'post'),
        _file('Approval Sheet', type: 'post', status: 'accepted'),
      ];
      final due = _resolve(
        pre: [_file('Chapter 1-5', status: 'accepted')],
        post: post,
        stage: {'is_defense_done': true},
        postUnlocked: true,
      );
      expect(due.kind, StageNextStepKind.postDue);
      expect(due.headline, '1 post-defense file due');
      expect(due.focus?['id'], 'Final Manuscript');

      final waiting = _resolve(post: post, stage: {'is_defense_done': true});
      expect(waiting.kind, StageNextStepKind.awaitingPostDefense);
      expect(waiting.total, 0);
    });

    test('waived requirements never block progress', () {
      final step = _resolve(
        pre: [
          {..._file('Old Form'), 'is_waived': true},
          _file('Chapter 1-5', status: 'accepted'),
        ],
      );
      expect(step.kind, StageNextStepKind.awaitingEndorsement);
      expect(step.total, 1);
    });
  });

  for (final dark in [false, true]) {
    testWidgets('next-step card opens the focused requirement '
        '(${dark ? 'dark' : 'light'})', (tester) async {
      Map<String, dynamic>? opened;
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: StageNextStepCard(
                step: _resolve(pre: [_file('Chapter 1-5')]),
                onOpenRequirement: (item) => opened = item,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 file left to upload'), findsOneWidget);
      expect(find.text('Upload Chapter 1-5'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('stage-next-step-action')));
      expect(opened?['id'], 'Chapter 1-5');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('scheduled card links to the Defense tab', (tester) async {
    var viewed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        home: Scaffold(
          body: SingleChildScrollView(
            child: StageNextStepCard(
              step: _resolve(
                pre: [_file('Chapter 1-5', status: 'accepted')],
                stage: {
                  'endorsed': true,
                  'schedule': {'scheduled_at': '2025-12-12T09:00:00+08:00'},
                },
              ),
              onViewDefense: () => viewed = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('stage-next-step-defense')));
    expect(viewed, isTrue);
  });

  final scheduled = _resolve(
    pre: [_file('Chapter 1-5', status: 'accepted')],
    stage: {
      'endorsed': true,
      'schedule': {
        'scheduled_at': '2025-11-13T16:00:00+08:00',
        'room': 'Smart Room',
      },
    },
  );

  Future<void> pumpAt(
    WidgetTester tester,
    double width,
    Widget child, {
    double textScale = 1,
  }) async {
    await tester.binding.setSurfaceSize(Size(width, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.theme,
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 1000),
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: child,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final width in [300.0, 390.0, 768.0, 1280.0]) {
    testWidgets('scheduled card spacing adapts at $width', (tester) async {
      await pumpAt(
        tester,
        width,
        StageNextStepCard(step: scheduled, onViewDefense: () {}),
      );
      expect(tester.takeException(), isNull);
      final card = tester.getRect(
        find.byKey(const ValueKey('stage-next-step-card')),
      );
      final button = tester.getRect(
        find.byKey(const ValueKey('stage-next-step-defense')),
      );
      if (card.width >= 480) {
        // Wide cards keep the action beside the date instead of a full row.
        expect(find.text('View details'), findsOneWidget);
        expect(button.width, lessThan(card.width / 2));
        expect(button.top, lessThan(card.top + 100));
      } else {
        expect(find.text('View defense details'), findsOneWidget);
        expect(button.width, greaterThan(card.width * 0.8));
      }
      final labels = [
        'Files',
        'Endorsement',
        'Schedule',
      ].map((label) => tester.getCenter(find.text(label))).toList();
      if (width < 340) {
        // Too narrow for three columns: the tracker becomes a list.
        expect(labels[2].dy, greaterThan(labels[0].dy + 10));
      } else {
        // Centred steps: the first and last sit symmetrically in the card.
        expect(labels[1].dx - card.left, closeTo(card.right - labels[1].dx, 2));
        expect(labels[0].dx - card.left, closeTo(card.right - labels[2].dx, 2));
      }
    });
  }

  testWidgets('tracker stacks vertically on narrow, large-text layouts', (
    tester,
  ) async {
    await pumpAt(
      tester,
      320,
      StageNextStepCard(step: scheduled, onViewDefense: () {}),
      textScale: 1.6,
    );
    expect(tester.takeException(), isNull);
    final files = tester.getCenter(find.text('Files'));
    final schedule = tester.getCenter(find.text('Schedule'));
    expect(schedule.dy, greaterThan(files.dy + 10));
  });

  testWidgets('finalized minutes point students to the Defense tab', (
    tester,
  ) async {
    var viewed = false;
    await pumpAt(
      tester,
      390,
      StageNextStepCard(
        step: _resolve(
          pre: [_file('Chapter 1-5', status: 'accepted')],
          stage: {'is_defense_done': true},
        ),
        minutesReady: true,
        onViewDefense: () => viewed = true,
      ),
    );
    expect(find.text('Signed minutes are ready'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('stage-next-step-minutes')));
    expect(viewed, isTrue);
  });
}
