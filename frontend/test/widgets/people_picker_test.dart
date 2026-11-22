import 'package:defensys/services/people/profile_photo_provider.dart';
import 'package:defensys/theme/app_theme.dart';
import 'package:defensys/widgets/pickers/people_picker.dart';
import 'package:defensys/widgets/pickers/person_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/pump_app.dart';
import '../helpers/capture_preview.dart';

const people = [
  {'id': 1, 'name': 'Ana Reyes', 'username': '2023-0142', 'section': 'BSIT-3A', 'email': 'ana@school.edu'},
  {'id': 2, 'name': 'Ana Reyes', 'username': '2023-0281', 'section': 'BSIT-3B'},
  {
    'id': 3,
    'name': 'Renato Villanueva',
    'username': '210',
    'capacity': {'active_count': 4, 'effective_limit': 4, 'can_assign': false},
  },
];

Future<void> picker(
  WidgetTester tester, {
  bool multiple = false,
  int? maxSelected,
  bool allowUnassigned = false,
  Set<int> initial = const {},
  bool Function(Map<String, dynamic>)? canSelect,
  ValueChanged<Set<int>>? changed,
  ThemeData? theme,
}) async {
  var selected = {...initial};
  await pumpDefensysWidget(
    tester,
    Padding(
      padding: const EdgeInsets.all(24),
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: 420,
          child: StatefulBuilder(
            builder: (context, update) => PeoplePicker(
              people: people,
              selected: selected,
              multiple: multiple,
              maxSelected: maxSelected,
              canSelect: canSelect,
              allowUnassigned: allowUnassigned,
              onChanged: (ids) {
                update(() => selected = ids);
                changed?.call(ids);
              },
            ),
          ),
        ),
      ),
    ),
    theme: theme,
  );
}

Future<void> open(WidgetTester tester) async {
  await tester.tap(find.byType(ShadSelect<int>));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => loadPreviewFonts(force: true));

  testWidgets('existing-student enrollment can still search by email', (tester) async {
    Set<int>? result;
    await picker(tester, changed: (ids) => result = ids);
    await open(tester);
    await tester.enterText(find.byType(EditableText), 'ana@school.edu');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ana Reyes'));
    await tester.pumpAndSettle();
    expect(result, {1});
  });

  testWidgets('keyboard users can search, focus an option, and assign it', (
    tester,
  ) async {
    Set<int>? result;
    await picker(tester, changed: (ids) => result = ids);
    await open(tester);
    await tester.enterText(find.byType(EditableText), '2023-0281');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(result, {2});
    expect(find.text('Ana Reyes'), findsOneWidget);
  });

  testWidgets(
    'student ID search distinguishes duplicate names and retains selected identity',
    (tester) async {
      Set<int>? result;
      await picker(tester, changed: (ids) => result = ids);
      await open(tester);
      await tester.enterText(find.byType(EditableText), '2023-0281');
      await tester.pumpAndSettle();
      expect(find.text('Ana Reyes'), findsOneWidget);
      expect(find.text('2023-0281 · BSIT-3B'), findsOneWidget);
      await tester.tap(find.text('Ana Reyes'));
      await tester.pumpAndSettle();
      expect(result, {2});
      expect(find.text('Ana Reyes'), findsOneWidget);
      expect(find.byType(PersonAvatar), findsOneWidget);
      await tester.tap(find.byTooltip('Remove Ana Reyes'));
      await tester.pumpAndSettle();
      expect(result, isEmpty);
    },
  );

  testWidgets(
    'capacity blocks new assignments while the current adviser can be retained or cleared',
    (tester) async {
      Set<int>? result;
      await picker(
        tester,
        allowUnassigned: true,
        canSelect: (p) => p['id'] != 3,
        changed: (ids) => result = ids,
      );
      await open(tester);
      await tester.enterText(find.byType(EditableText), '210');
      await tester.pumpAndSettle();
      expect(find.text('210 · 4/4 active teams'), findsOneWidget);
      final option = find.ancestor(
        of: find.text('Renato Villanueva'),
        matching: find.byType(ShadOption<int>),
      );
      expect(option, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await picker(
        tester,
        initial: {3},
        allowUnassigned: true,
        canSelect: (p) => p['id'] != 3,
        changed: (ids) => result = ids,
      );
      await open(tester);
      expect(
        find.ancestor(
          of: find.text('Renato Villanueva').last,
          matching: find.byType(ShadOption<int>),
        ),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Unassigned'),
        -80,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unassigned').last);
      await tester.pumpAndSettle();
      expect(result, isEmpty);
    },
  );

  testWidgets('multi selection enforces the limit and allows removal', (
    tester,
  ) async {
    Set<int>? result;
    await picker(
      tester,
      multiple: true,
      maxSelected: 1,
      changed: (ids) => result = ids,
    );
    await open(tester);
    await tester.tap(find.text('Ana Reyes').first);
    await tester.pumpAndSettle();
    expect(result, {1});
    await tester.tap(find.text('Renato Villanueva'));
    await tester.pumpAndSettle();
    expect(result, {1});
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove Ana Reyes'));
    await tester.pumpAndSettle();
    expect(result, isEmpty);
  });

  testWidgets('empty search and keyboard dismissal preserve selection', (
    tester,
  ) async {
    Set<int>? result;
    await picker(tester, initial: {1}, changed: (ids) => result = ids);
    await open(tester);
    await tester.enterText(find.byType(EditableText), 'no such person');
    await tester.pumpAndSettle();
    expect(find.text('No matching people.'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Ana Reyes'), findsOneWidget);
    expect(result, isNull);
  });

  testWidgets(
    'photo upload, replacement, and removal refresh directory snapshots without external ID collisions',
    (tester) async {
      await pumpDefensysWidget(
        tester,
        const SizedBox(
          width: 320,
          child: Column(
            children: [
              PersonRow(person: {'id': 1, 'name': 'Ana Reyes'}),
              PersonRow(
                person: {
                  'id': 1,
                  'name': 'External Expert',
                  'is_external': true,
                },
              ),
            ],
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PersonRow).first),
      );
      container.read(profilePhotoProvider.notifier).update({
        'id': 1,
        'avatar': '/media/avatars/new.png',
      });
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      final firstUrl =
          (tester.widget<Image>(find.byType(Image)).image as NetworkImage).url;
      expect(firstUrl, contains('/media/avatars/new.png?v='));
      expect(find.text('EE'), findsOneWidget);
      container.read(profilePhotoProvider.notifier).update({
        'id': 1,
        'avatar': '/media/avatars/replaced.png',
      });
      await tester.pumpAndSettle();
      final nextUrl =
          (tester.widget<Image>(find.byType(Image)).image as NetworkImage).url;
      expect(nextUrl, contains('/media/avatars/replaced.png?v='));
      container.read(profilePhotoProvider.notifier).update({
        'id': 1,
        'avatar': null,
      });
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(find.text('AR'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      'narrow people directory and selected rows fit ${dark ? 'dark' : 'light'} theme',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await picker(
          tester,
          multiple: true,
          initial: {1, 3},
          theme: dark ? AppTheme.mistDarkTheme : AppTheme.theme,
        );
        await open(tester);
        await capturePreview(
          tester,
          find.byType(PeoplePicker),
          'people-picker-${dark ? 'dark' : 'light'}',
          viewport: true,
        );
        expect(tester.takeException(), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      },
    );
  }
}
