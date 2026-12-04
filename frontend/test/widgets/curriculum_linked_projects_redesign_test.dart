// Project insights redesign (2026-12-04): top-6 colours, stable slots,
// trust methods, table view and the ongoing-year empty state.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:defensys/screens/web/admin/curriculum_analytics/widgets/curriculum_chart_palette.dart';
import 'package:defensys/screens/web/admin/curriculum_analytics/widgets/curriculum_linked_projects.dart';
import 'package:defensys/services/academic/curriculum_explorer_provider.dart';
import 'package:defensys/widgets/shadcn/defensys_shadcn_scope.dart';

Map<String, dynamic> _project(
  int id,
  String year,
  String area, {
  String status = 'estimated',
  String category = 'Information Systems',
  String? method = 'naive_bayes',
}) => {
  'id': '$id:1',
  'academic_year': year,
  'project_title': 'Project $id',
  'team_name': 'Team $id',
  'application_area': area,
  'application_area_status': status,
  'domain': 'Education',
  'category': category,
  'classification_status': category == 'Unclassified'
      ? 'unresolved'
      : 'estimated',
  'classification_method': category == 'Unclassified' ? null : method,
  'technologies': ['Flutter'],
};

/// Eight areas in 2025-2026, so two fold into Other; one unresolved project.
final _projects = [
  for (final (i, area) in [
    'Commerce',
    'Commerce',
    'Commerce',
    'Events',
    'Events',
    'Health',
    'Health',
    'Careers',
    'Library',
    'Tourism',
    'Finance',
    'Legal',
  ].indexed)
    _project(i + 1, '2025-2026', area),
  _project(
    20,
    '2025-2026',
    'Unresolved application area',
    status: 'unresolved',
    category: 'Unclassified',
  ),
  _project(21, '2025-2026', 'Commerce', method: 'concept_functions'),
];

class _Harness extends StatefulWidget {
  const _Harness({
    super.key,
    required this.data,
    this.status = 'completed',
    this.year = '',
    this.onYear,
    this.onStatus,
  });
  final Map<String, dynamic> data;
  final String status, year;
  final ValueChanged<String>? onYear, onStatus;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  String dimension = 'application_area';
  String? group;
  String field = 'application_area';
  List<Map<String, dynamic>> rows = const [];

  @override
  Widget build(BuildContext context) => CurriculumLinkedProjects(
    data: widget.data,
    query: CurriculumExplorerQuery(
      view: 'projects',
      year: widget.year,
      projectStatus: widget.status,
    ),
    dimension: dimension,
    group: group,
    groupField: field,
    onDimension: (v) => setState(() {
      dimension = v;
      group = null;
    }),
    onYear: widget.onYear ?? (_) {},
    onStatus: widget.onStatus ?? (_) {},
    onGroup: (f, v) => setState(() {
      field = f;
      group = v;
    }),
    onClear: () => setState(() => group = null),
    projectList: (r) {
      rows = r;
      return Text('rows:${r.length}');
    },
  );
}

Future<GlobalKey<_HarnessState>> _mount(
  WidgetTester tester, {
  Map<String, dynamic>? data,
  String status = 'completed',
  String year = '',
  ValueChanged<String>? onYear,
  ValueChanged<String>? onStatus,
  bool dark = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(1440, 2400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final key = GlobalKey<_HarnessState>();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        fontFamily: 'Inter',
        brightness: dark ? Brightness.dark : Brightness.light,
      ),
      home: Scaffold(
        body: DefensysShadcnScope(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: _Harness(
              key: key,
              data:
                  data ??
                  {
                    'project_collection': _projects,
                    'range_years': ['2025-2026', '2026-2027'],
                  },
              status: status,
              year: year,
              onYear: onYear,
              onStatus: onStatus,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return key;
}

void main() {
  test('label methods follow the selected grouping', () {
    final model = _project(1, '2025-2026', 'Commerce');
    final review = _project(
      2,
      '2025-2026',
      'Unresolved application area',
      status: 'unresolved',
      category: 'Unclassified',
    );
    expect(
      curriculumLabelMethod(model, 'category'),
      CurriculumLabelMethod.model,
    );
    expect(
      curriculumLabelMethod(model, 'application_area'),
      CurriculumLabelMethod.rule,
    );
    expect(
      curriculumLabelMethod({
        ...model,
        'classification_method': 'pit_default',
      }, 'category'),
      CurriculumLabelMethod.pitDefault,
    );
    expect(
      curriculumLabelMethod(review, 'category'),
      CurriculumLabelMethod.review,
    );
    expect(
      curriculumLabelMethod(review, 'application_area'),
      CurriculumLabelMethod.review,
    );
  });

  testWidgets(
    'defaults to the latest year with projects and folds groups into Other',
    (tester) async {
      final key = await _mount(tester);
      expect(find.text('2025-2026 · Application area'), findsOneWidget);
      expect(find.text('Other'), findsOneWidget);
      // Every group is still listed and selectable in the ranking.
      for (final area in [
        'Commerce',
        'Library',
        'Legal',
        'Unresolved application area',
      ]) {
        expect(
          find.byKey(ValueKey('project-group-application_area-$area')),
          findsOneWidget,
        );
      }
      expect(key.currentState!.rows, hasLength(14));
      expect(find.text('Needs review'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'selecting a group filters rows; the review tile selects unresolved',
    (tester) async {
      final key = await _mount(tester);
      await tester.tap(
        find.byKey(const ValueKey('project-group-application_area-Commerce')),
      );
      await tester.pumpAndSettle();
      expect(key.currentState!.rows, hasLength(4));
      await tester.tap(
        find.byKey(const ValueKey('clear-linked-project-group')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('linked-show-review')));
      await tester.pumpAndSettle();
      expect(key.currentState!.rows.single['id'], '20:1');
    },
  );

  testWidgets('table view lists the same groups and counts', (tester) async {
    await _mount(tester);
    await tester.tap(find.byKey(const ValueKey('linked-project-table-toggle')));
    await tester.pumpAndSettle();
    final table = find.byKey(const ValueKey('linked-project-table'));
    expect(table, findsOneWidget);
    expect(
      find.descendant(of: table, matching: find.text('Commerce')),
      findsOneWidget,
    );
    expect(find.descendant(of: table, matching: find.text('4')), findsWidgets);
  });

  testWidgets('computing focus shows how each label was determined', (
    tester,
  ) async {
    await _mount(tester);
    await tester.tap(find.byKey(const ValueKey('linked-mix-option-category')));
    await tester.pumpAndSettle();
    final strip = tester.getSemantics(
      find.byKey(const ValueKey('linked-label-methods')),
    );
    expect(strip.label, contains('12 Model evidence'));
    expect(strip.label, contains('1 Rule-based'));
    expect(strip.label, contains('1 Needs review'));
  });

  testWidgets('an ongoing year explains itself and offers the latest year', (
    tester,
  ) async {
    String? year, status;
    await _mount(
      tester,
      year: '2026-2027',
      onYear: (v) => year = v,
      onStatus: (v) => status = v,
    );
    expect(find.text('No completed projects in 2026-2027 yet'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('linked-view-latest-year')));
    expect(year, '2025-2026');
    await tester.tap(find.byKey(const ValueKey('linked-include-in-progress')));
    expect(status, 'all');
  });

  testWidgets('colour slots follow the whole range, not the selected year', (
    tester,
  ) async {
    // Commerce leads the range; the selected year only has Events.
    await _mount(
      tester,
      year: '2026-2027',
      data: {
        'project_collection': [
          for (var i = 0; i < 5; i++) _project(i, '2025-2026', 'Commerce'),
          _project(9, '2026-2027', 'Events'),
        ],
        'range_years': ['2025-2026', '2026-2027'],
      },
    );
    final context = tester.element(find.byType(CurriculumLinkedProjects));
    Color swatchOf(String label) {
      final box = tester.widget<Container>(
        find.byKey(ValueKey('project-swatch-$label')),
      );
      return (box.decoration! as BoxDecoration).color!;
    }

    expect(swatchOf('Events'), CurriculumChartPalette.series(context, 1));
  });

  for (final dark in [false, true]) {
    testWidgets('renders without overflow at 320px (dark: $dark)', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 3200));
      await _mount(tester, dark: dark);
      await tester.binding.setSurfaceSize(const Size(320, 3200));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
