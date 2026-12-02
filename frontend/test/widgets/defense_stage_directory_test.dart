import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:defensys/services/defense_stages_provider.dart';
import 'package:defensys/widgets/setup/setup_requirement_panels.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/theme/defensys_tokens.dart';
import 'package:defensys/screens/web/admin/defense_stages/widgets/defense_stage_directory.dart';
import 'package:defensys/screens/web/admin/defense_stages/widgets/stage_setup_confirmation.dart';
import '../helpers/capture_preview.dart';

const stages = <Map<String, dynamic>>[
  {
    'id': 1,
    'label': 'Concept Proposal',
    'code': 'concept-proposal',
    'is_active': true,
    'is_locked': true,
    'is_officially_complete': false,
    'lock_reason': 'This stage has scheduled defenses for the active semester.',
    'setup_readiness': {
      'ready': true,
      'issues': [],
      'required_rubric_roles': ['panel'],
    },
    'rubric_info': {'count': 1, 'panel_rubric_name': 'Concept evaluation'},
    'deliverables': [
      {
        'label': 'Proposal manuscript',
        'deliverable_type': 'pre',
        'required': true,
        'file_format': 'pdf',
      },
      {
        'label': 'Final revisions',
        'deliverable_type': 'post',
        'required': true,
        'verdict_condition': 'revisions_only',
      },
    ],
    'system_deliverables': [
      {
        'label': 'Signed Minutes - Concept Proposal',
        'required': true,
        'deliverable_type': 'system',
      },
    ],
  },
  {
    'id': 2,
    'label': 'Project Proposal',
    'code': 'project-proposal',
    'is_active': false,
    'is_locked': false,
    'previous_stage_label': 'Concept Proposal',
    'setup_readiness': {
      'ready': false,
      'issues': ['Attach a panel evaluation rubric.'],
      'required_rubric_roles': ['panel'],
    },
    'rubric_info': {'count': 0},
    'is_presentation_only': true,
  },
];

void main() {
  Future<void> pumpDirectory(
    WidgetTester tester, {
    double width = 1440,
    double height = 1500,
    bool dark = false,
    bool reduceMotion = false,
    double textScale = 1,
    DefenseStagesState state = const DefenseStagesState(stages: stages),
    ValueChanged<Map<String, dynamic>>? configure,
    Future<void> Function()? refresh,
    StageMutation? publish,
    StageMutation? delete,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: dark ? AppTheme.mistDarkTheme : AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduceMotion,
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: RepaintBoundary(
            key: const ValueKey('directory-preview'),
            child: ColoredBox(
              color: dark
                  ? DefensysTokens.mistBackground
                  : DefensysTokens.background,
              child: DefenseStageDirectory(
                state: state,
                onRefresh: refresh ?? () async {},
                onAdd: () async {},
                onConfigure: configure ?? (_) {},
                onPublish: publish ?? (_) async {},
                onDelete: delete ?? (_) async {},
                onMove: (_, _, _) async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('publication and readiness are independent of edit locks', () {
    expect(stagePublished(stages.first), isTrue);
    expect(stageSetupLocked(stages.first), isTrue);
    expect(stageSetupIssues(stages.first), isEmpty);
    expect(
      stageSetupIssues({'is_active': true, 'is_locked': true}),
      isNotEmpty,
    );
    expect(
      stagePublished({'is_active': false, 'status': 'published'}),
      isFalse,
    );
  });

  final reviewStages = <Map<String, dynamic>>[
    for (var i = 0; i < 3; i++)
      {
        ...stages.first,
        'id': 10 + i,
        'label': 'Recorded stage ${i + 1}',
        'is_officially_complete': true,
      },
    stages[1],
  ];

  for (final (width, dark, textScale) in [
    (320.0, false, 1.0),
    (390.0, true, 1.3),
    (1280.0, false, 1.0),
    (1920.0, true, 1.0),
  ]) {
    testWidgets('review issue reveals and briefly highlights its stage at '
        '$width dark=$dark scale=$textScale', (tester) async {
      await loadPreviewFonts(force: true);
      final state = DefenseStagesState(stages: reviewStages);
      await pumpDirectory(
        tester,
        width: width,
        height: 800,
        dark: dark,
        textScale: textScale,
        state: state,
      );
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      expect(scroll.position.pixels, 0);
      expect(find.text('Attach a panel evaluation rubric.'), findsNothing);
      await capturePreview(
        tester,
        find.byKey(const ValueKey('directory-preview')),
        'stage-attention-summary-${width.toInt()}-${dark ? 'dark' : 'light'}',
        viewport: true,
      );
      await tester.tap(find.text('Needs attention'));
      await tester.pumpAndSettle();
      final target = find.byKey(const ValueKey('stage-card-2'));
      expect(scroll.position.pixels, greaterThan(0));
      expect(tester.getTopLeft(target).dy, inInclusiveRange(0, 250));
      expect(
        tester.getBottomLeft(find.text('Attach a panel evaluation rubric.')).dy,
        lessThan(800),
      );
      expect(
        find.descendant(of: target, matching: find.text('Hide requirements')),
        findsOneWidget,
      );
      expect(find.text('Attach a panel evaluation rubric.'), findsOneWidget);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'Stage setup: Project Proposal',
      );
      expect(
        tester.widget<ShadCard>(target).backgroundColor,
        isNot(dark ? DefensysTokens.mistSurface : DefensysTokens.surface),
      );
      expect(tester.takeException(), isNull);
      await capturePreview(
        tester,
        find.byKey(const ValueKey('directory-preview')),
        'stage-attention-${width.toInt()}-${dark ? 'dark' : 'light'}',
        viewport: true,
      );
      final offset = scroll.position.pixels;
      await tester.pump(const Duration(seconds: 3));
      expect(
        tester.widget<ShadCard>(target).backgroundColor,
        dark ? DefensysTokens.mistSurface : DefensysTokens.surface,
      );
      expect(find.text('Setup incomplete'), findsOneWidget);
      expect(find.text('Attach a panel evaluation rubric.'), findsOneWidget);
      expect(scroll.position.pixels, offset);
      await pumpDirectory(
        tester,
        width: width,
        height: 800,
        dark: dark,
        textScale: textScale,
        state: state.copyWith(message: 'Refreshed'),
      );
      expect(scroll.position.pixels, offset);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('review issue supports keyboard navigation to configure', (
    tester,
  ) async {
    Map<String, dynamic>? configured;
    await pumpDirectory(
      tester,
      state: DefenseStagesState(stages: reviewStages),
      configure: (stage) => configured = stage,
    );
    final action = find.byKey(const ValueKey('stage-review-issues'));
    Focus.of(
      tester.element(
        find.descendant(of: action, matching: find.text('Needs attention')),
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'Stage setup: Project Proposal',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(configured?['id'], 2);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('next issue follows phase order and skips completed stages', (
    tester,
  ) async {
    final completed = {
      ...stages.first,
      'semester_id': 3,
      'history_read_only': true,
      'is_officially_complete': true,
      'setup_readiness': {
        'ready': false,
        'issues': ['Old requirement'],
      },
    };
    final firstIssue = {...stages[1], 'semester_id': 4};
    final nextIssue = {
      ...stages[1],
      'id': 3,
      'semester_id': 4,
      'label': 'Final Defense',
      'previous_stage_label': 'Project Proposal',
    };
    await pumpDirectory(
      tester,
      state: DefenseStagesState(
        stages: [completed, firstIssue, nextIssue],
        phaseGroups: [
          {
            'phase_label': 'Capstone 1',
            'display_semester': 'Previous semester',
            'read_only': true,
            'stages': [completed],
          },
          {
            'phase_label': 'Capstone 2',
            'display_semester': 'Current semester',
            'stages': [firstIssue, nextIssue],
          },
        ],
      ),
    );
    await tester.tap(find.byKey(const ValueKey('stage-review-issues')));
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'Stage setup: Project Proposal',
    );
    expect(find.text('Old requirement'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('stage-next-issue-2')));
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'Stage setup: Final Defense',
    );
    await tester.tap(find.byKey(const ValueKey('stage-next-issue-3')));
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'Stage setup: Project Proposal',
    );
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('reduced motion reveals the issue without a scroll animation', (
    tester,
  ) async {
    await pumpDirectory(
      tester,
      height: 800,
      reduceMotion: true,
      state: DefenseStagesState(stages: reviewStages),
    );
    await tester.tap(find.byKey(const ValueKey('stage-review-issues')));
    await tester.pump();
    await tester.pump();
    final target = find.byKey(const ValueKey('stage-card-2'));
    expect(tester.getTopLeft(target).dy, inInclusiveRange(0, 250));
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.isScrollingNotifier.value, isFalse);
    expect(find.text('Attach a panel evaluation rubric.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
    'resolving or removing an issue clears its review action safely',
    (tester) async {
      await pumpDirectory(tester);
      await tester.tap(find.byKey(const ValueKey('stage-review-issues')));
      await tester.pumpAndSettle();
      await pumpDirectory(
        tester,
        state: DefenseStagesState(
          stages: [
            stages.first,
            {
              ...stages[1],
              'is_active': true,
              'setup_readiness': {'ready': true, 'issues': []},
            },
          ],
        ),
      );
      expect(find.byKey(const ValueKey('stage-review-issues')), findsNothing);
      expect(find.text('All stage setups are ready'), findsOneWidget);
      await pumpDirectory(tester, state: const DefenseStagesState());
      await tester.pump(const Duration(seconds: 4));
      expect(tester.takeException(), isNull);
    },
  );

  for (final (width, dark) in [(320.0, false), (1440.0, false), (1440.0, true)]) {
    testWidgets(
      'phase containers keep the empty continuation and recorded term at $width dark=$dark',
      (tester) async {
        Map<String, dynamic>? opened;
        await loadPreviewFonts();
        await pumpDirectory(
          tester,
          width: width,
          dark: dark,
          state: DefenseStagesState(
            stages: [
              {...stages.first, 'semester_id': 3, 'history_read_only': true},
            ],
            historyScope: 'active',
            phaseGroups: [
              {
                'phase_label': 'Capstone 1',
                'display_semester': '2nd Semester, A.Y. 2025–2026',
                'read_only': true,
                'stages': [
                  {
                    ...stages.first,
                    'semester_id': 3,
                    'history_read_only': true,
                  },
                ],
              },
              {
                'phase_label': 'Capstone 2',
                'display_semester': '1st Semester, A.Y. 2026–2027',
                'read_only': false,
                'stages': <Map<String, dynamic>>[],
              },
            ],
          ),
          configure: (stage) => opened = stage,
        );
        expect(find.text('Capstone 1'), findsOneWidget);
        expect(find.text('Capstone 2'), findsOneWidget);
        expect(find.text('Read-only record'), findsOneWidget);
        expect(find.text('Current phase'), findsOneWidget);
        expect(find.text('Awaiting stage setup'), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const ValueKey('stage-configure-1')),
        );
        await tester.tap(find.byKey(const ValueKey('stage-configure-1')));
        expect(opened?['semester_id'], 3);
        expect(opened?['history_read_only'], isTrue);
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byKey(const ValueKey('directory-preview')),
          'capstone-phase-containers-${width.toInt()}-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
      },
    );
  }

  testWidgets('current term does not display historical sequence labels or years', (tester) async {
    await pumpDirectory(tester, state: DefenseStagesState(
      sequenceStages: stages,
      phaseGroups: [
        {
          'phase_label': 'Capstone 1',
          'display_semester': '2nd Semester, A.Y. 2026-2027',
          'read_only': false,
          'stages': <Map<String, dynamic>>[],
        },
      ],
    ));
    expect(find.text('Capstone 1'), findsOneWidget);
    expect(find.text('2nd Semester, A.Y. 2026-2027'), findsOneWidget);
    expect(find.text('No stages configured for this semester'), findsOneWidget);
    expect(find.text('Awaiting stage setup'), findsOneWidget);
    expect(find.text('Concept Proposal'), findsNothing);
    expect(find.text('Project Proposal'), findsNothing);
    expect(find.text('2nd Semester, A.Y. 2025-2026'), findsNothing);
    expect(find.text('0'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'scheduled stage remains Published with an explicit lock reason',
    (tester) async {
      Map<String, dynamic>? configured;
      await pumpDirectory(tester, configure: (stage) => configured = stage);
      expect(find.text('Completed'), findsNothing);
      expect(find.text('Completed Stages'), findsNothing);
      expect(find.text('Draft'), findsOneWidget);
      expect(find.text('Setup ready'), findsOneWidget);
      expect(find.textContaining('Configuration locked'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('stage-configure-1')));
      expect(configured?['id'], 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('structure lock displays its actual reason', (tester) async {
    const reason = 'Stage settings are protected because teams have recorded progress.';
    await pumpDirectory(
      tester,
      state: DefenseStagesState(stages: [
        {
          ...stages[1],
          'structure_locked': true,
          'structure_lock_reason': reason,
        },
      ]),
    );
    expect(find.text('Configuration locked · $reason'), findsOneWidget);
    expect(
      find.textContaining('This stage has scheduled defenses or recorded grades.'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'expanded requirements include rubric names and documenter minutes',
    (tester) async {
      await pumpDirectory(tester);
      expect(find.text('Proposal manuscript'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('stage-requirements-1')));
      await tester.pumpAndSettle();
      expect(find.text('Proposal manuscript'), findsOneWidget);
      expect(find.text('Concept evaluation'), findsOneWidget);
      expect(find.text('Signed Minutes - Concept Proposal'), findsOneWidget);
      expect(tester.widgetList<SetupRubricCard>(find.byType(SetupRubricCard))
        .map((card) => card.role), ['panel', 'adviser', 'peer'],);
      expect(find.byType(SetupRequirementGroup), findsNWidgets(3));
      await tester.tap(find.byKey(const ValueKey('stage-requirements-1')));
      await tester.pumpAndSettle();
      expect(find.text('Proposal manuscript'), findsNothing);
    },
  );

  for (final width in [320.0, 1440.0, 1920.0]) {
    for (final dark in [false, true]) {
      testWidgets(
        'stage actions stay compact and aligned at $width dark=$dark',
        (tester) async {
          await loadPreviewFonts();
          await pumpDirectory(
            tester,
            width: width,
            height: 1000,
            dark: dark,
            state: DefenseStagesState(
              stages: [{...stages[1], 'is_active': true}],
            ),
          );
          final trigger = find.byKey(const ValueKey('stage-menu-2'));
          await tester.ensureVisible(trigger);
          await tester.tap(trigger);
          await tester.pumpAndSettle();
          final menu = find.ancestor(
            of: find.text('Stage actions'),
            matching: find.byType(ShadDecorator),
          ).first;
          final bounds = tester.getRect(menu);
          expect(bounds.width, lessThanOrEqualTo(280));
          expect(bounds.left, greaterThanOrEqualTo(0));
          expect(bounds.right, lessThanOrEqualTo(width));
          if (tester.getRect(trigger).right >= bounds.width) {
            expect(bounds.right, closeTo(tester.getRect(trigger).right, 1));
          } else {
            expect(bounds.left, 0);
          }
          expect(bounds.top, greaterThanOrEqualTo(0));
          expect(bounds.bottom, lessThanOrEqualTo(1000));
          expect(
            bounds.top > tester.getRect(trigger).bottom ||
                bounds.bottom < tester.getRect(trigger).top,
            isTrue,
          );
          expect(find.text('Move earlier'), findsOneWidget);
          expect(find.text('Move later'), findsOneWidget);
          expect(find.text('Delete stage'), findsOneWidget);
          expect(find.text('Stage code: project-proposal'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await capturePreview(
            tester,
            find.byKey(const ValueKey('directory-preview')),
            'stage-actions-${width.toInt()}-${dark ? 'dark' : 'light'}',
            viewport: true,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('Stage actions'), findsNothing);
        },
      );
    }
  }

  testWidgets(
    'incomplete draft cannot publish or move across locked preceding stage',
    (tester) async {
      await pumpDirectory(tester);
      await tester.tap(find.byKey(const ValueKey('stage-menu-2')));
      await tester.pumpAndSettle();
      final publish = tester.widget<ShadButton>(
        find
            .ancestor(
              of: find.text('Publish stage'),
              matching: find.byType(ShadButton),
            )
            .first,
      );
      final earlier = tester.widget<ShadButton>(
        find
            .ancestor(
              of: find.text('Move earlier'),
              matching: find.byType(ShadButton),
            )
            .first,
      );
      expect(publish.enabled, isFalse);
      expect(earlier.enabled, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ready draft can publish and locked stage cannot delete', (
    tester,
  ) async {
    Map<String, dynamic>? published;
    final readyDraft = {
      ...stages[1],
      'setup_readiness': {'ready': true, 'issues': []},
    };
    await pumpDirectory(
      tester,
      state: DefenseStagesState(stages: [stages.first, readyDraft]),
      publish: (stage) async => published = stage,
    );
    expect(find.text('Ready to publish'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('stage-review-issues')));
    await tester.pumpAndSettle();
    expect(find.text('Draft stage: publish after completing setup.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('stage-menu-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Publish stage'));
    await tester.pumpAndSettle();
    expect(published?['id'], 2);
    await tester.tap(find.byKey(const ValueKey('stage-menu-1')));
    await tester.pumpAndSettle();
    final delete = tester.widget<ShadButton>(
      find
          .ancestor(
            of: find.text('Delete stage'),
            matching: find.byType(ShadButton),
          )
          .first,
    );
    expect(delete.enabled, isFalse);
  });

  testWidgets('unused weekly draft can be deleted beside a completed stage', (tester) async {
    Map<String, dynamic>? deleted;
    const weekly = {'enabled': true, 'period_id': 1, 'required_start': 1, 'required_end': 2};
    await pumpDirectory(
      tester,
      state: DefenseStagesState(stages: [
        {...stages.first, 'is_officially_complete': true, 'weekly_reporting': weekly},
        {...stages[1], 'can_delete': true, 'weekly_reporting': {...weekly, 'period_id': 2, 'required_end': 8}},
      ]),
      delete: (stage) async => deleted = stage,
    );
    await tester.tap(find.byKey(const ValueKey('stage-menu-2')));
    await tester.pumpAndSettle();
    final button = tester.widget<ShadButton>(find.ancestor(
      of: find.text('Delete stage'), matching: find.byType(ShadButton)).first);
    expect(button.enabled, isTrue);
    await tester.tap(find.text('Delete stage'));
    await tester.pumpAndSettle();
    expect(deleted?['id'], 2);
    expect(tester.takeException(), isNull);
  });

  for (final width in [420.0, 800.0, 1100.0, 1440.0]) {
    for (final dark in [false, true]) {
      testWidgets(
        'sequence fits width $width in ${dark ? 'dark' : 'light'} theme without view tabs',
        (tester) async {
          final longName = {
            ...stages.first,
            'label':
                'Concept Proposal and Research Methodology Review With an Extended Academic Stage Name',
          };
          await pumpDirectory(
            tester,
            width: width,
            dark: dark,
            state: DefenseStagesState(stages: [longName, stages[1]]),
          );
          expect(tester.takeException(), isNull);
          expect(find.text('Table'), findsNothing);
          expect(find.text('Sequence'), findsNothing);
          expect(find.byType(ShadTabs<String>), findsNothing);
          expect(find.byType(Table), findsNothing);
          expect(find.text('Stage sequence'), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('stage-requirements-1')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('empty, loading, failed load and retry are distinct', (
    tester,
  ) async {
    await pumpDirectory(tester, state: const DefenseStagesState());
    expect(find.text('Build your defense sequence'), findsOneWidget);
    final emptyState = find.byKey(const ValueKey('stage-directory-empty'));
    final emptyCenter = tester.getCenter(emptyState).dx;
    expect(
      tester
          .getCenter(find.descendant(of: emptyState, matching: find.byType(Icon)),)
          .dx,
      closeTo(emptyCenter, 1),
    );
    expect(
      tester.getCenter(find.text('Build your defense sequence')).dx,
      closeTo(emptyCenter, 1),
    );
    await pumpDirectory(
      tester,
      state: const DefenseStagesState(isLoading: true),
    );
    expect(find.text('Build your defense sequence'), findsNothing);
    var retried = false;
    await pumpDirectory(
      tester,
      state: const DefenseStagesState(error: 'Connection unavailable'),
      refresh: () async => retried = true,
    );
    expect(find.text('Build your defense sequence'), findsNothing);
    expect(find.text('Total stages'), findsNothing);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(retried, isTrue);
  });

  testWidgets('a failed reload pauses changes while the last list stays visible', (tester) async {
    var retried = false;
    await pumpDirectory(
      tester,
      state: const DefenseStagesState(
        stages: stages,
        error: 'Connection error: Failed to fetch',
        loadFailed: true,
      ),
      refresh: () async => retried = true,
    );
    expect(find.text('Showing the last loaded stages'), findsOneWidget);
    expect(find.text('Changes are paused until the list reloads.'), findsOneWidget);
    expect(find.text('Concept Proposal'), findsWidgets);
    ShadButton buttonWith(String label) => tester.widget<ShadButton>(
        find.ancestor(of: find.text(label), matching: find.byType(ShadButton)).first);
    expect(buttonWith('Add stage').enabled, isFalse);
    expect(buttonWith('Try again').enabled, isTrue);
    expect(buttonWith('Refresh').enabled, isTrue);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(retried, isTrue);
  });

  testWidgets('a rejected save leaves the current list editable', (tester) async {
    await pumpDirectory(
      tester,
      state: const DefenseStagesState(stages: stages, error: 'Label already used'),
    );
    expect(find.text('Stage request failed'), findsOneWidget);
    expect(find.text('Showing the last loaded stages'), findsNothing);
    final add = tester.widget<ShadButton>(
        find.ancestor(of: find.text('Add stage'), matching: find.byType(ShadButton)).first);
    expect(add.enabled, isTrue);
  });

  testWidgets('render preview of both themes', (tester) async {
    for (final dark in [false, true]) {
      final loader = FontLoader('Inter');
      loader.addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Inter-SemiBold.ttf'));
      await tester.runAsync(() async {
        await loader.load();
        final icons = FontLoader('packages/lucide_icons_flutter/Lucide');
        icons.addFont(
          rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
        );
        await icons.load();
      });
      await pumpDirectory(tester, dark: dark);
      if (find.text('Hide requirements').evaluate().isNotEmpty) {
        await tester.tap(find.byKey(const ValueKey('stage-requirements-1')));
        await tester.pumpAndSettle();
      }
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('directory-preview')),
        );
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('../.tmp/stage-redesign').create(recursive: true);
        await File(
          '../.tmp/stage-redesign/${dark ? 'dark' : 'light'}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await tester.tap(find.byKey(const ValueKey('stage-requirements-1')));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('directory-preview')),
        );
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '../.tmp/stage-redesign/${dark ? 'dark' : 'light'}_expanded.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
  });
  for (final width in [420.0, 1440.0]) {
    testWidgets(
      'confirmation allows cancellation and approval at width $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        bool? confirmed;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.mistDarkTheme,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async =>
                      confirmed = await showStageSetupConfirmation(
                        context,
                        title: 'Delete defense stage?',
                        description: 'Delete the selected stage?',
                        confirmLabel: 'Delete stage',
                        destructive: true,
                      ),
                  child: const Text('Open confirmation'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open confirmation'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(confirmed, isFalse);
        await tester.tap(find.text('Open confirmation'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete stage'));
        await tester.pumpAndSettle();
        expect(confirmed, isTrue);
      },
    );
  }
}
