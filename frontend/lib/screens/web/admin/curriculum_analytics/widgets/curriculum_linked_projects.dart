import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../../../../../services/academic/curriculum_explorer_provider.dart';
import '../../../../../theme/defensys_tokens.dart';
import 'curriculum_chart_palette.dart';
import 'curriculum_linked_panels.dart';

/// Project insights (redesign 2026-12-04, directive §16): summary tiles, a years
/// chart limited to six coloured groups plus Other and Unresolved, a ranked list
/// of every group for the selected year, and how each label was determined.
const curriculumProjectDimensions = {
  'application_area': 'Application area',
  'category': 'Computing focus',
  'domain': 'Domain',
};
const _unresolvedLabels = {
  'application_area': 'Unresolved application area',
  'category': 'Unclassified',
  'domain': 'Unresolved domain',
};

/// The group a project belongs to for one dimension (unresolved included).
String curriculumProjectGroup(Map<String, dynamic> p, String dimension) =>
    '${p[dimension] ?? _unresolvedLabels[dimension] ?? 'Unclassified'}';

/// How a project's label for [dimension] was determined.
enum CurriculumLabelMethod { model, rule, pitDefault, review }

CurriculumLabelMethod curriculumLabelMethod(
  Map<String, dynamic> p,
  String dimension,
) {
  if (dimension == 'application_area') {
    return p['application_area_status'] == 'estimated'
        ? CurriculumLabelMethod.rule
        : CurriculumLabelMethod.review;
  }
  if (dimension == 'domain') {
    return CurriculumChartPalette.isUnresolved(
          curriculumProjectGroup(p, dimension),
        )
        ? CurriculumLabelMethod.review
        : CurriculumLabelMethod.rule;
  }
  if (p['classification_status'] != 'estimated') {
    return CurriculumLabelMethod.review;
  }
  return switch ('${p['classification_method'] ?? 'naive_bayes'}') {
    'naive_bayes' => CurriculumLabelMethod.model,
    'pit_default' => CurriculumLabelMethod.pitDefault,
    _ => CurriculumLabelMethod.rule,
  };
}

String curriculumLabelMethodName(CurriculumLabelMethod method) =>
    switch (method) {
      CurriculumLabelMethod.model => 'Model evidence',
      CurriculumLabelMethod.rule => 'Rule-based',
      CurriculumLabelMethod.pitDefault => 'PIT default',
      CurriculumLabelMethod.review => 'Needs review',
    };

class CurriculumLinkedProjects extends StatefulWidget {
  const CurriculumLinkedProjects({
    super.key,
    required this.data,
    required this.query,
    required this.dimension,
    required this.onDimension,
    required this.onYear,
    required this.onStatus,
    required this.onGroup,
    required this.onClear,
    required this.projectList,
    this.group,
    this.groupField = 'domain',
  });
  final Map<String, dynamic> data;
  final CurriculumExplorerQuery query;
  final String dimension, groupField;
  final String? group;
  final ValueChanged<String> onDimension, onYear, onStatus;
  final void Function(String, String) onGroup;
  final VoidCallback onClear;

  /// Builds the contributing-project list for the selected year's filtered rows.
  final Widget Function(List<Map<String, dynamic>> rows) projectList;

  @override
  State<CurriculumLinkedProjects> createState() =>
      _CurriculumLinkedProjectsState();
}

class _Piece {
  const _Piece(this.label, this.count, this.color, {this.hatched = false});
  final String label;
  final int count;
  final Color color;
  final bool hatched;
}

class _CurriculumLinkedProjectsState extends State<CurriculumLinkedProjects> {
  bool _table = false;

  TextStyle get _caption => TextStyle(
    fontFamily: DefensysTokens.fontFamilyInter,
    fontSize: 12,
    color: DefensysTokens.textSecondaryOf(context),
  );
  TextStyle get _title => TextStyle(
    fontFamily: DefensysTokens.fontFamilyInter,
    fontSize: 15,
    fontWeight: FontWeight.w600,
    color: DefensysTokens.textPrimaryOf(context),
  );

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final dimension = w.dimension;
    final unresolved = _unresolvedLabels[dimension] ?? 'Unclassified';
    final all = explorerRows(
      w.data['project_collection'] ?? w.data['projects'],
    );
    final years =
        (w.data['range_years'] as List? ??
                all
                    .map((p) => p['academic_year'])
                    .whereType<String>()
                    .toSet()
                    .toList())
            .map((y) => '$y')
            .toList()
          ..sort();
    final totals = {
      for (final y in years)
        y: all.where((p) => p['academic_year'] == y).length,
    };
    final latestWithProjects = years.lastWhere(
      (y) => (totals[y] ?? 0) > 0,
      orElse: () => years.lastOrNull ?? '',
    );
    final year = w.query.year.isNotEmpty ? w.query.year : latestWithProjects;
    final projects = all.where((p) => p['academic_year'] == year).toList();
    String name(Map<String, dynamic> p) => curriculumProjectGroup(p, dimension);

    // Colour slots follow each group's total across the whole range, so a
    // group keeps its colour in every year and when the selected year changes.
    final rangeTotals = <String, int>{};
    for (final p in all) {
      final label = name(p);
      if (!CurriculumChartPalette.isUnresolved(label)) {
        rangeTotals.update(label, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final slotOrder = rangeTotals.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount == 0 ? a.key.compareTo(b.key) : byCount;
      });
    final slots = {
      for (final (i, e)
          in slotOrder.take(CurriculumChartPalette.categorySlots).indexed)
        e.key: i,
    };
    Color colorOf(String label) => CurriculumChartPalette.isUnresolved(label)
        ? CurriculumChartPalette.unresolved(context)
        : slots.containsKey(label)
        ? CurriculumChartPalette.series(context, slots[label]!)
        : CurriculumChartPalette.other(context);

    List<_Piece> piecesFor(String y) {
      final counts = <String, int>{};
      for (final p in all.where((p) => p['academic_year'] == y)) {
        counts.update(name(p), (n) => n + 1, ifAbsent: () => 1);
      }
      var other = 0, missing = 0;
      final colored = <_Piece>[];
      counts.forEach((label, count) {
        if (CurriculumChartPalette.isUnresolved(label)) {
          missing += count;
        } else if (slots.containsKey(label)) {
          colored.add(_Piece(label, count, colorOf(label)));
        } else {
          other += count;
        }
      });
      colored.sort((a, b) => slots[a.label]!.compareTo(slots[b.label]!));
      return [
        ...colored,
        if (other > 0)
          _Piece('Other', other, CurriculumChartPalette.other(context)),
        if (missing > 0)
          _Piece(
            unresolved,
            missing,
            CurriculumChartPalette.unresolved(context),
            hatched: true,
          ),
      ];
    }

    final yearCounts = <String, int>{};
    for (final p in projects) {
      yearCounts.update(name(p), (n) => n + 1, ifAbsent: () => 1);
    }
    final ranked = yearCounts.entries.toList()
      ..sort((a, b) {
        final ua = CurriculumChartPalette.isUnresolved(a.key);
        final ub = CurriculumChartPalette.isUnresolved(b.key);
        if (ua != ub) return ua ? 1 : -1;
        final byCount = b.value.compareTo(a.value);
        return byCount == 0 ? a.key.compareTo(b.key) : byCount;
      });
    final activeGroup = w.groupField == dimension && w.group != '__all__'
        ? w.group
        : null;
    bool inGroup(Map<String, dynamic> p) =>
        w.group == null ||
        w.group == '__all__' ||
        (w.groupField == 'technology'
            ? (p['technologies'] as List? ?? []).contains(w.group)
            : w.groupField == dimension
            ? name(p) == w.group
            : '${p[w.groupField]}' == w.group);
    final rows = projects.where(inGroup).toList();
    final methods = <CurriculumLabelMethod, int>{};
    for (final p in projects) {
      methods.update(
        curriculumLabelMethod(p, dimension),
        (n) => n + 1,
        ifAbsent: () => 1,
      );
    }
    final review = methods[CurriculumLabelMethod.review] ?? 0;
    final top = ranked
        .where((e) => !CurriculumChartPalette.isUnresolved(e.key))
        .firstOrNull;

    final header = Wrap(
      spacing: 16,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Group projects by',
              style: _caption.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Semantics(
              key: ValueKey('linked-mix-$dimension'),
              container: true,
              label: 'Group projects by',
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final e in curriculumProjectDimensions.entries)
                    e.key == dimension
                        ? ShadButton(
                            key: ValueKey('linked-mix-option-${e.key}'),
                            size: ShadButtonSize.sm,
                            onPressed: () {},
                            child: Text(e.value),
                          )
                        : ShadButton.outline(
                            key: ValueKey('linked-mix-option-${e.key}'),
                            size: ShadButtonSize.sm,
                            onPressed: () => w.onDimension(e.key),
                            child: Text(e.value),
                          ),
                ],
              ),
            ),
          ],
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Projects',
              style: _caption.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            ShadSelect<String>(
              key: ValueKey('linked-status-${w.query.projectStatus}'),
              initialValue: w.query.projectStatus,
              options: const [
                ShadOption(
                  value: 'completed',
                  child: Text('Completed projects'),
                ),
                ShadOption(value: 'all', child: Text('All project records')),
              ],
              selectedOptionBuilder: (_, v) => Text(
                v == 'completed' ? 'Completed projects' : 'All project records',
              ),
              onChanged: (v) {
                if (v != null) w.onStatus(v);
              },
            ),
          ],
        ),
      ],
    );

    final tiles = _tiles(
      year: year,
      total: projects.length,
      review: review,
      top: top,
      onReview: review == 0 ? null : () => w.onGroup(dimension, unresolved),
    );

    final chart = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Projects by academic year', style: _title),
        const SizedBox(height: 4),
        Text('Top 6 groups in colour · the rest in Other', style: _caption),
        const SizedBox(height: 16),
        _YearColumns(
          key: const ValueKey('project-yearly-mix-chart'),
          years: years,
          totals: totals,
          pieces: {for (final y in years) y: piecesFor(y)},
          selected: year,
          completedOnly: w.query.projectStatus == 'completed',
          onYear: w.onYear,
        ),
        const SizedBox(height: 14),
        _legend([
          for (final e in slotOrder.take(CurriculumChartPalette.categorySlots))
            _Piece(e.key, e.value, colorOf(e.key)),
          if (slotOrder.length > CurriculumChartPalette.categorySlots)
            _Piece('Other', 0, CurriculumChartPalette.other(context)),
          if (all.any((p) => CurriculumChartPalette.isUnresolved(name(p))))
            _Piece(
              unresolved,
              0,
              CurriculumChartPalette.unresolved(context),
              hatched: true,
            ),
        ]),
      ],
    );

    final maxCount = ranked.map((e) => e.value).fold<int>(1, math.max);
    final ranking = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$year · ${curriculumProjectDimensions[dimension]}',
                  style: _title,
                ),
                const SizedBox(height: 4),
                Text(
                  activeGroup == null
                      ? '${projects.length} projects · select a group to filter'
                      : '${projects.length} projects · $activeGroup selected',
                  style: _caption,
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                if (w.group != null)
                  ShadButton.outline(
                    key: const ValueKey('clear-linked-project-group'),
                    size: ShadButtonSize.sm,
                    onPressed: w.onClear,
                    child: const Text('Clear selection'),
                  ),
                if (ranked.isNotEmpty)
                  ShadButton.outline(
                    key: const ValueKey('linked-project-table-toggle'),
                    size: ShadButtonSize.sm,
                    onPressed: () => setState(() => _table = !_table),
                    child: Text(_table ? 'Show chart' : 'Show as table'),
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (ranked.isEmpty)
          _emptyYear(year, latestWithProjects, totals)
        else if (_table)
          _rankTable(ranked, projects.length)
        else
          for (final e in ranked)
            _rankRow(
              label: e.key,
              count: e.value,
              total: projects.length,
              fraction: e.value / maxCount,
              swatch:
                  slots.containsKey(e.key) ||
                      CurriculumChartPalette.isUnresolved(e.key)
                  ? colorOf(e.key)
                  : null,
              selected: activeGroup == e.key,
              dimmed: activeGroup != null && activeGroup != e.key,
              onPressed: () => activeGroup == e.key
                  ? w.onClear()
                  : w.onGroup(dimension, e.key),
            ),
        if (projects.isNotEmpty) ...[
          const SizedBox(height: 16),
          Divider(height: 1, color: DefensysTokens.borderOf(context)),
          const SizedBox(height: 14),
          _trustStrip(methods),
        ],
      ],
    );

    final technologies = <String, int>{};
    for (final p in rows) {
      for (final t
          in (p['technologies'] as List? ?? []).map((v) => '$v').toSet()) {
        technologies.update(t, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final techs = technologies.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final techMax = techs.map((e) => e.value).fold<int>(1, math.max);
    final techPanel = ShadCard(
      backgroundColor: DefensysTokens.surfaceOf(context),
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      title: Text('Documented technologies', style: _title),
      description: Text(
        '${rows.length} projects · a project can name several',
        style: _caption,
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (techs.isEmpty)
              Text('Not specified in project sources', style: _caption),
            for (final e in techs.take(10))
              _rankRow(
                key: ValueKey('project-group-technology-${e.key}'),
                label: e.key,
                count: e.value,
                total: rows.length,
                fraction: e.value / techMax,
                barColor: CurriculumChartPalette.neutral(context),
                selected: w.groupField == 'technology' && w.group == e.key,
                dimmed: false,
                onPressed: () => w.onGroup('technology', e.key),
              ),
          ],
        ),
      ),
    );

    final stages = <String, int>{};
    for (final p in projects) {
      stages.update(
        '${p['current_stage'] ?? 'Not recorded'}',
        (n) => n + 1,
        ifAbsent: () => 1,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        const SizedBox(height: 16),
        tiles,
        const SizedBox(height: 16),
        ShadCard(
          backgroundColor: DefensysTokens.surfaceOf(context),
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          child: CurriculumLinkedPanels(overview: chart, detail: ranking),
        ),
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (_, c) {
            final list = w.projectList(rows);
            if (c.maxWidth < 900) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [techPanel, const SizedBox(height: 20), list],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 2, child: techPanel),
                const SizedBox(width: 20),
                Expanded(flex: 3, child: list),
              ],
            );
          },
        ),
        if (w.query.projectStatus == 'all' && stages.isNotEmpty) ...[
          const SizedBox(height: 20),
          ShadCard(
            backgroundColor: DefensysTokens.surfaceOf(context),
            width: double.infinity,
            title: Text('Current stage', style: _title),
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Wrap(
                spacing: 30,
                runSpacing: 14,
                children: [
                  for (final e in stages.entries)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(e.key, style: _caption),
                        Text('${e.value}', style: _title),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        ShadAccordion<String>(
          children: [
            ShadAccordionItem(
              value: 'counting',
              title: Text('Counting and label methods', style: _caption),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${w.data['completion_policy'] ?? ''}', style: _caption),
                  const SizedBox(height: 10),
                  for (final line in const [
                    'Model evidence: the trained model chose the group and the manuscript supports it with independent terms.',
                    'Rule-based: decided by documented rules (proposed functions, purpose wording), without a model score.',
                    'PIT default: PIT projects without specialist evidence count as information systems.',
                    'Needs review: not enough evidence. The project stays in the totals but has no group.',
                  ])
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(line, style: _caption),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _tiles({
    required String year,
    required int total,
    required int review,
    required MapEntry<String, int>? top,
    required VoidCallback? onReview,
  }) {
    final categorised = total - review;
    final percent = total == 0 ? 0 : (categorised / total * 100).round();
    // A fixed height keeps the row even when one tile carries a link.
    Widget tile(String label, Widget value, Widget footer) => SizedBox(
      height: 124,
      child: ShadCard(
        backgroundColor: DefensysTokens.surfaceOf(context),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: _caption.copyWith(fontSize: 13)),
            value,
            SizedBox(
              height: 24,
              child: Align(alignment: Alignment.centerLeft, child: footer),
            ),
          ],
        ),
      ),
    );
    final big = TextStyle(
      fontFamily: DefensysTokens.fontFamilyInter,
      fontSize: 28,
      fontWeight: FontWeight.w700,
      color: DefensysTokens.textPrimaryOf(context),
    );
    final cards = [
      tile(
        'Projects · $year',
        Text('$total', style: big),
        Text(
          widget.query.projectStatus == 'completed'
              ? 'Completed in this year'
              : 'Recorded in this year',
          style: _caption,
        ),
      ),
      tile(
        'Categorised',
        Text.rich(
          TextSpan(
            text: '$categorised ',
            style: big,
            children: [
              TextSpan(
                text: '$percent%',
                style: _caption.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: total == 0 ? 0 : categorised / total,
            minHeight: 6,
            color: CurriculumChartPalette.primary(context),
            backgroundColor: DefensysTokens.borderOf(context),
            semanticsLabel: '$percent% categorised',
          ),
        ),
      ),
      tile(
        'Needs review',
        Text('$review', style: big),
        onReview == null
            ? Text('Every project has a group', style: _caption)
            : ShadButton.link(
                key: const ValueKey('linked-show-review'),
                size: ShadButtonSize.sm,
                padding: EdgeInsets.zero,
                onPressed: onReview,
                child: const Text('Show these projects'),
              ),
      ),
      tile(
        'Most common',
        Text(
          top?.key ?? '—',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: big.copyWith(fontSize: 17, height: 1.3),
        ),
        Text(
          top == null ? 'No groups yet' : '${top.value} of $total projects',
          style: _caption,
        ),
      ),
    ];
    return LayoutBuilder(
      builder: (_, c) {
        final columns = c.maxWidth >= 960
            ? 4
            : c.maxWidth >= 520
            ? 2
            : 1;
        final width = (c.maxWidth - 12 * (columns - 1)) / columns;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final card in cards) SizedBox(width: width, child: card),
          ],
        );
      },
    );
  }

  Widget _rankRow({
    Key? key,
    required String label,
    required int count,
    required int total,
    required double fraction,
    required bool selected,
    required bool dimmed,
    required VoidCallback onPressed,
    Color? swatch,
    Color? barColor,
  }) {
    final unresolved = CurriculumChartPalette.isUnresolved(label);
    final bar = unresolved
        ? CurriculumChartPalette.unresolved(context)
        : barColor ?? CurriculumChartPalette.primary(context);
    final share = total == 0 ? 0 : (count / total * 100).round();
    return Opacity(
      opacity: dimmed ? .45 : 1,
      child: Semantics(
        selected: selected,
        label: '$label, $count of $total projects, $share%',
        child: ShadButton.ghost(
          key: key ?? ValueKey('project-group-${widget.dimension}-$label'),
          width: double.infinity,
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          backgroundColor: selected
              ? DefensysTokens.surfaceHigherOf(context)
              : null,
          onPressed: onPressed,
          child: Expanded(
            child: Row(
              children: [
                Container(
                  key: ValueKey('project-swatch-$label'),
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: swatch ?? Colors.transparent,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 5,
                  child: Text(
                    label,
                    textAlign: TextAlign.left,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: DefensysTokens.fontFamilyInter,
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: DefensysTokens.textPrimaryOf(context),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 6,
                  child: LayoutBuilder(
                    builder: (_, c) => Container(
                      height: 12,
                      alignment: Alignment.centerLeft,
                      decoration: BoxDecoration(
                        color: DefensysTokens.surfaceHigherOf(context),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: _Bar(
                        width: c.maxWidth * fraction.clamp(0, 1),
                        color: bar,
                        hatched: unresolved,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 34,
                  child: Text(
                    '$count',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontFamily: DefensysTokens.fontFamilyInter,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: DefensysTokens.textPrimaryOf(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _rankTable(List<MapEntry<String, int>> ranked, int total) {
    TableRow row(List<String> cells, {bool head = false}) => TableRow(
      decoration: BoxDecoration(
        color: head ? DefensysTokens.surfaceHigherOf(context) : null,
        border: head
            ? null
            : Border(top: BorderSide(color: DefensysTokens.borderOf(context))),
      ),
      children: [
        for (final (i, cell) in cells.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              cell,
              textAlign: i == 0 ? TextAlign.left : TextAlign.right,
              style: TextStyle(
                fontFamily: DefensysTokens.fontFamilyInter,
                fontSize: 13,
                fontWeight: head ? FontWeight.w600 : FontWeight.w400,
                color: DefensysTokens.textPrimaryOf(context),
              ),
            ),
          ),
      ],
    );
    return Container(
      key: const ValueKey('linked-project-table'),
      decoration: BoxDecoration(
        border: Border.all(color: DefensysTokens.borderOf(context)),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Table(
        columnWidths: const {
          0: FlexColumnWidth(4),
          1: FlexColumnWidth(1),
          2: FlexColumnWidth(1),
        },
        children: [
          row([
            curriculumProjectDimensions[widget.dimension] ?? '',
            'Projects',
            'Share',
          ], head: true),
          for (final e in ranked)
            row([
              e.key,
              '${e.value}',
              '${total == 0 ? 0 : (e.value / total * 100).round()}%',
            ]),
        ],
      ),
    );
  }

  Widget _trustStrip(Map<CurriculumLabelMethod, int> methods) {
    Color colorOf(CurriculumLabelMethod m) => switch (m) {
      CurriculumLabelMethod.model => CurriculumChartPalette.primary(context),
      CurriculumLabelMethod.rule => CurriculumChartPalette.neutral(context),
      CurriculumLabelMethod.pitDefault => Color.lerp(
        CurriculumChartPalette.neutral(context),
        DefensysTokens.surfaceOf(context),
        .45,
      )!,
      CurriculumLabelMethod.review => CurriculumChartPalette.unresolved(
        context,
      ),
    };
    final present = [
      for (final m in CurriculumLabelMethod.values)
        if ((methods[m] ?? 0) > 0) MapEntry(m, methods[m]!),
    ];
    return Semantics(
      key: const ValueKey('linked-label-methods'),
      container: true,
      label:
          'How these labels were determined: ${present.map((e) => '${e.value} ${curriculumLabelMethodName(e.key)}').join(', ')}',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'How these labels were determined',
              style: _title.copyWith(fontSize: 13),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 10,
              child: Row(
                children: [
                  for (final (i, e) in present.indexed) ...[
                    if (i > 0) const SizedBox(width: 2),
                    Expanded(
                      flex: e.value,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: _Bar(
                          width: double.infinity,
                          color: colorOf(e.key),
                          hatched: e.key == CurriculumLabelMethod.review,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 18,
              runSpacing: 6,
              children: [
                for (final e in present)
                  _legendItem(
                    curriculumLabelMethodName(e.key),
                    colorOf(e.key),
                    hatched: e.key == CurriculumLabelMethod.review,
                    count: '${e.value}',
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _legend(List<_Piece> pieces) => Wrap(
    spacing: 16,
    runSpacing: 8,
    children: [
      for (final p in pieces) _legendItem(p.label, p.color, hatched: p.hatched),
    ],
  );

  Widget _legendItem(
    String label,
    Color color, {
    bool hatched = false,
    String? count,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      SizedBox(
        width: 10,
        height: 10,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: _Bar(width: 10, color: color, hatched: hatched),
        ),
      ),
      const SizedBox(width: 6),
      if (count != null) ...[
        Text(
          count,
          style: _caption.copyWith(
            fontWeight: FontWeight.w600,
            color: DefensysTokens.textPrimaryOf(context),
          ),
        ),
        const SizedBox(width: 4),
      ],
      Flexible(child: Text(label, style: _caption)),
    ],
  );

  Widget _emptyYear(String year, String latest, Map<String, int> totals) {
    final completedOnly = widget.query.projectStatus == 'completed';
    final other = latest.isNotEmpty && latest != year ? latest : null;
    return Container(
      key: const ValueKey('linked-empty-year'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceHigherOf(context),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Icon(
            LucideIcons.clock,
            size: 30,
            color: DefensysTokens.textSecondaryOf(context),
          ),
          const SizedBox(height: 12),
          Text(
            completedOnly
                ? 'No completed projects in $year yet'
                : 'No projects recorded in $year',
            textAlign: TextAlign.center,
            style: _title,
          ),
          const SizedBox(height: 6),
          Text(
            completedOnly
                ? 'Projects count here once their final stage closes.'
                : 'Projects appear here once teams are recorded for this year.',
            textAlign: TextAlign.center,
            style: _caption,
          ),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              if (other != null)
                ShadButton(
                  key: const ValueKey('linked-view-latest-year'),
                  onPressed: () => widget.onYear(other),
                  child: Text('View $other · ${totals[other]} projects'),
                ),
              if (completedOnly)
                ShadButton.outline(
                  key: const ValueKey('linked-include-in-progress'),
                  onPressed: () => widget.onStatus('all'),
                  child: const Text('Include projects in progress'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Stacked columns per academic year; tap or press Enter to select a year.
class _YearColumns extends StatelessWidget {
  const _YearColumns({
    super.key,
    required this.years,
    required this.totals,
    required this.pieces,
    required this.selected,
    required this.completedOnly,
    required this.onYear,
  });
  final List<String> years;
  final Map<String, int> totals;
  final Map<String, List<_Piece>> pieces;
  final String selected;
  final bool completedOnly;
  final ValueChanged<String> onYear;

  @override
  Widget build(BuildContext context) {
    final maxTotal = totals.values.fold<int>(0, math.max);
    final scale = math.max(4, (maxTotal / 4).ceil() * 4);
    final caption = TextStyle(
      fontFamily: DefensysTokens.fontFamilyInter,
      fontSize: 12,
      color: DefensysTokens.textSecondaryOf(context),
    );
    const barArea = 220.0;
    return SizedBox(
      height: barArea + 64,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final y in years)
            Expanded(
              child: Semantics(
                button: true,
                selected: y == selected,
                label: '$y, ${totals[y] ?? 0} projects',
                child: InkWell(
                  key: ValueKey('project-year-$y'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onYear(y),
                  child: ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if ((totals[y] ?? 0) == 0)
                            Text(
                              completedOnly ? 'None completed yet' : 'None',
                              textAlign: TextAlign.center,
                              style: caption.copyWith(fontSize: 11),
                            )
                          else
                            Text(
                              '${totals[y]}',
                              style: caption.copyWith(
                                fontWeight: FontWeight.w600,
                                color: DefensysTokens.textPrimaryOf(context),
                              ),
                            ),
                          const SizedBox(height: 6),
                          _column(
                            context,
                            y,
                            barArea * (totals[y] ?? 0) / scale,
                          ),
                          Container(
                            height: 1,
                            color: DefensysTokens.borderOf(context),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            y,
                            style: caption.copyWith(
                              fontWeight: y == selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: y == selected
                                  ? DefensysTokens.textPrimaryOf(context)
                                  : DefensysTokens.textSecondaryOf(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _column(BuildContext context, String year, double height) {
    final parts = pieces[year] ?? const <_Piece>[];
    final total = parts.fold<int>(0, (sum, p) => sum + p.count);
    if (total == 0) return const SizedBox(height: 2);
    final gaps = 2.0 * (parts.length - 1);
    final usable = math.max(0.0, height - gaps);
    return Container(
      width: 64,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          width: 2,
          color: year == selected
              ? CurriculumChartPalette.primary(context)
              : Colors.transparent,
        ),
      ),
      child: Column(
        verticalDirection: VerticalDirection.up,
        children: [
          for (final (i, p) in parts.indexed) ...[
            if (i > 0) const SizedBox(height: 2),
            Tooltip(
              message: '${p.label}: ${p.count}',
              child: ClipRRect(
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(i == parts.length - 1 ? 4 : 0),
                ),
                child: SizedBox(
                  height: math.max(2.0, usable * p.count / total),
                  width: double.infinity,
                  child: _Bar(
                    width: double.infinity,
                    color: p.color,
                    hatched: p.hatched,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A solid fill, or diagonal stripes for unresolved / needs-review marks.
class _Bar extends StatelessWidget {
  const _Bar({required this.width, required this.color, this.hatched = false});
  final double width;
  final Color color;
  final bool hatched;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: double.infinity,
    child: CustomPaint(
      painter: _HatchPainter(
        color: color,
        stripe: hatched ? DefensysTokens.textSecondaryOf(context) : null,
      ),
    ),
  );
}

class _HatchPainter extends CustomPainter {
  const _HatchPainter({required this.color, this.stripe});
  final Color color;
  final Color? stripe;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = color);
    final stripe = this.stripe;
    if (stripe == null) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final paint = Paint()
      ..color = stripe.withValues(alpha: .45)
      ..strokeWidth = 1.6;
    for (var x = -size.height; x < size.width; x += 6) {
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x + size.height, 0),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HatchPainter old) =>
      old.color != color || old.stripe != stripe;
}
