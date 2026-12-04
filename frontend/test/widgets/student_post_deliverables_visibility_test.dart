import 'package:defensys/screens/app/student/student_deliverables_tab.dart';
import 'package:defensys/screens/app/student/student_events_tab.dart';
import 'package:defensys/services/capstone_deliverables_provider.dart';
import 'package:defensys/services/defense/team_defense_provider.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/theme/defensys_tokens.dart';
import 'package:defensys/widgets/repository/stage_next_step.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/capture_preview.dart';
import '../helpers/pump_app.dart';

const _stageLabel = 'System Concept Pitching';
const _postLabel = 'Approved Concept Paper';
const _lockedMessage = 'Opens after your $_stageLabel.';

Map<String, dynamic> _stage({
  String? unlockFlag,
  bool forRedefense = false,
  String postType = 'post',
}) => {
  'stage_label': _stageLabel,
  'endorsed': true,
  'deliverables_configured': true,
  'has_done_schedule': false,
  'vault_unlocked': false,
  'archive_unlocked': false,
  'post_unlocked': false,
  if (unlockFlag != null) unlockFlag: true,
  if (forRedefense) 'grade': {'verdict': 'for_redefense', 'attempt_count': 2},
  'deliverables': [
    {
      'id': 'CONCEPT',
      'label': 'Concept Paper',
      'type': 'pre',
      'required': true,
      'uploaded': true,
      'can_upload': false,
      'submission': {'status': 'accepted', 'file_name': 'concept.pdf'},
    },
    {
      'id': 'APPROVED',
      'label': _postLabel,
      'type': postType,
      'required': true,
      'uploaded': false,
      'can_upload': unlockFlag != null,
      'locked': unlockFlag == null,
    },
  ],
};

class _PostDeliverablesNotifier extends CapstoneDeliverablesNotifier {
  _PostDeliverablesNotifier(this.initialStage);

  final Map<String, dynamic> initialStage;

  CapstoneDeliverablesState _stateFor(Map<String, dynamic> stage) =>
      CapstoneDeliverablesState(
        selectedStage: _stageLabel,
        stageOptions: const [_stageLabel],
        teams: [
          {'id': 7, 'name': 'Team SafeCity', 'selected_stage': stage},
        ],
      );

  @override
  CapstoneDeliverablesState build() => _stateFor(initialStage);

  void updateStage(Map<String, dynamic> stage) => state = _stateFor(stage);

  @override
  Future<void> fetchDeliverables({
    String? workspace,
    String? search,
    String? selectedStage,
    String? status,
    String? scope,
    String? yearLevel,
    String? section,
    String? successMessage,
  }) async {}
}

class _Defenses extends TeamDefenseNotifier {
  @override
  Future<void> fetch({String? workspace}) async {}
}

Future<void> _pumpDeliverables(
  WidgetTester tester,
  _PostDeliverablesNotifier notifier, {
  bool isCapstone = false,
  bool dark = false,
}) async {
  tester.view.physicalSize = const Size(440, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await loadPreviewFonts(force: true);
  await pumpDefensysWidget(
    tester,
    RepaintBoundary(
      key: const ValueKey('post-deliverables-preview'),
      child: StudentDeliverablesTab(
        isCapstone: isCapstone,
        studentData: null,
        hideHeader: true,
      ),
    ),
    overrides: [capstoneDeliverablesProvider.overrideWith(() => notifier)],
    theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
  );
}

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      'embedded deliverables follow the ${dark ? 'dark' : 'light'} theme',
      (tester) async {
        tester.view.physicalSize = const Size(440, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final subTab = ValueNotifier(1);
        addTearDown(subTab.dispose);
        final stage = _stage();
        await loadPreviewFonts(force: true);
        await pumpDefensysWidget(
          tester,
          RepaintBoundary(
            key: const ValueKey('embedded-deliverables-preview'),
            child: StudentEventsTab(
              isCapstone: true,
              subTabNotifier: subTab,
              studentData: {
                'team': {'id': 7, 'currentStage': _stageLabel},
                'stage_options': [_stageLabel],
                'stages': [stage],
              },
            ),
          ),
          overrides: [
            capstoneDeliverablesProvider.overrideWith(
              () => _PostDeliverablesNotifier(stage),
            ),
            teamDefenseProvider.overrideWith(_Defenses.new),
          ],
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
        );
        final context = tester.element(find.byType(StudentEventsTab));
        final page = tester.widget<Scaffold>(
          find.descendant(
            of: find.byType(StudentEventsTab),
            matching: find.byType(Scaffold),
          ),
        );
        expect(page.backgroundColor, DefensysTokens.backgroundOf(context));
        final tabSurface = tester
            .widgetList<Container>(
              find.ancestor(
                of: find.byType(TabBar),
                matching: find.byType(Container),
              ),
            )
            .firstWhere((widget) => widget.decoration is BoxDecoration);
        expect(
          (tabSurface.decoration as BoxDecoration).color,
          DefensysTokens.surfaceHigherOf(context),
        );
        final lockCard = tester.widget<Container>(
          find.byKey(const ValueKey('post-defense-locked')),
        );
        expect(
          (lockCard.decoration as BoxDecoration).color,
          DefensysTokens.surfaceHigherOf(context),
        );
        expect(
          tester.widget<Text>(find.text(_lockedMessage)).style?.color,
          DefensysTokens.textSecondaryOf(context),
        );
        // Accepted files and endorsement lead to the schedule step.
        expect(find.byType(StageNextStepCard), findsOneWidget);
        expect(find.text('Endorsed for $_stageLabel'), findsOneWidget);
        if (dark) {
          expect(
            tester.widget<Text>(find.text('Accepted').first).style?.color,
            const Color(0xFF6EE7B7),
          );
        }
        expect(tester.takeException(), isNull);
        await capturePreview(
          tester,
          find.byKey(const ValueKey('embedded-deliverables-preview')),
          'embedded-deliverables-${dark ? 'dark' : 'light'}',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final isCapstone in [false, true]) {
    for (final shared in [false, true]) {
      testWidgets(
        '${isCapstone ? 'Capstone' : 'PIT'} deliverables omit duplicate ${shared ? 'module' : 'concept'} titles and recommendations',
        (tester) async {
          final notifier = _PostDeliverablesNotifier({
            ..._stage(),
            'grade': {
              'verdict': 'for_redefense',
              'verdict_remarks': 'We will meet again',
            },
            'concept_workflow': {
              'enabled': true,
              'can_edit': true,
              'can_edit_titles': true,
              'status': 'concepts_needed',
              'round': 2,
              if (shared) 'section_project_id': 9,
              'concepts': [
                {
                  'key': 'c1',
                  'title': 'Imported soil sensor',
                  'panel_feedback': 'Clarify water usage.',
                  'requested_action': 'revise',
                },
                {'key': 'c2', 'title': ''},
                {'key': 'c3', 'title': ''},
              ],
              'history': [
                {'round': 1, 'verdict': 'for_redefense', 'concepts': []},
              ],
            },
          });
          await _pumpDeliverables(tester, notifier, isCapstone: isCapstone);

          expect(find.text('Concept hearing'), findsNothing);
          expect(find.text('Team module concepts'), findsNothing);
          expect(find.text('Save concept titles'), findsNothing);
          expect(find.byType(EditableText), findsNothing);
          expect(find.text('Concept Paper'), findsOneWidget);
          expect(find.text('Clarify water usage.'), findsNothing);
          expect(find.text('We will meet again'), findsNothing);
          expect(find.textContaining('Revise ·'), findsNothing);
          expect(find.textContaining('Panel Directives'), findsNothing);
          expect(find.textContaining('Attempt 1'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final isCapstone in [false, true]) {
    for (final dark in [false, true]) {
      testWidgets(
        'locked ${isCapstone ? 'Capstone' : 'PIT'} post files stay hidden in ${dark ? 'dark' : 'light'} mode',
        (tester) async {
          final notifier = _PostDeliverablesNotifier(_stage());
          await _pumpDeliverables(
            tester,
            notifier,
            isCapstone: isCapstone,
            dark: dark,
          );

          expect(find.text('Concept Paper'), findsOneWidget);
          expect(find.text('After defense'), findsOneWidget);
          expect(find.text(_lockedMessage), findsOneWidget);
          expect(find.text(_postLabel), findsNothing);
          expect(find.text('Action Required'), findsNothing);
          expect(find.text('Awaiting team upload'), findsNothing);
          expect(notifier.state.hasPendingPostDeliverables, isFalse);
          expect(tester.takeException(), isNull);
          await capturePreview(
            tester,
            find.byKey(const ValueKey('post-deliverables-preview')),
            'locked-post-${isCapstone ? 'capstone' : 'pit'}-${dark ? 'dark' : 'light'}',
          );
        },
      );
    }
  }

  for (final unlockFlag in [
    'vault_unlocked',
    'archive_unlocked',
    'post_unlocked',
  ]) {
    testWidgets('post files appear when $unlockFlag grants access', (
      tester,
    ) async {
      final notifier = _PostDeliverablesNotifier(
        _stage(
          unlockFlag: unlockFlag,
          postType: unlockFlag == 'vault_unlocked' ? 'vault' : 'post',
        ),
      );
      await _pumpDeliverables(tester, notifier);

      expect(find.text(_lockedMessage), findsNothing);
      expect(find.text(_postLabel), findsOneWidget);
      expect(find.text('Upload $_postLabel'), findsNothing);
      final card = find.byKey(const ValueKey('student-requirement-APPROVED'));
      await tester.ensureVisible(card);
      await tester.tap(
        find.descendant(of: card, matching: find.byType(InkWell)).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Upload $_postLabel'), findsOneWidget);
      expect(find.text('0/1 Uploaded'), findsWidgets);
      expect(notifier.state.hasPendingPostDeliverables, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('locking an open stage hides its post files immediately', (
    tester,
  ) async {
    final notifier = _PostDeliverablesNotifier(
      _stage(unlockFlag: 'archive_unlocked'),
    );
    await _pumpDeliverables(tester, notifier);
    expect(find.text(_postLabel), findsOneWidget);

    notifier.updateStage(_stage());
    await tester.pumpAndSettle();

    expect(find.text(_lockedMessage), findsOneWidget);
    expect(find.text(_postLabel), findsNothing);
    expect(find.text('Action Required'), findsNothing);
    expect(notifier.state.hasPendingPostDeliverables, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('re-defense keeps post files behind the lock notice', (
    tester,
  ) async {
    await _pumpDeliverables(
      tester,
      _PostDeliverablesNotifier(_stage(forRedefense: true)),
      isCapstone: true,
    );

    final lock = find.byKey(const ValueKey('post-defense-locked'));
    expect(
      find.descendant(of: lock, matching: find.text('Locked until re-defense')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: lock, matching: find.textContaining('Attempt #2')),
      findsOneWidget,
    );
    expect(find.text('Re-defense · Attempt #2'), findsOneWidget);
    expect(find.text(_postLabel), findsNothing);
    expect(find.text('Action Required'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
