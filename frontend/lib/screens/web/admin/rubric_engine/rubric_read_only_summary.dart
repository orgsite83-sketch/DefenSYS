import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../theme/defensys_tokens.dart';
import 'rubric_editor_field.dart';

const _sectionedScale = 'Points-Based (Sections)';

/// Read-only view of a locked rubric: name, scoring facts and a criteria table.
///
/// Replaces the disabled editor form so locked rubrics read as reference
/// material rather than as controls that do nothing.
class RubricReadOnlySummary extends StatelessWidget {
  const RubricReadOnlySummary({
    super.key,
    required this.rubric,
    this.showAssignment = true,
  });

  final Map<String, dynamic> rubric;

  /// Off inside the stage workspace, whose picker already names the stage.
  final bool showAssignment;

  String get _assignment {
    for (final key in [
      'assigned_context_name',
      'event_name',
      'defense_stage_label',
    ]) {
      final value = rubric[key]?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  static num _num(dynamic value) => num.tryParse('${value ?? ''}') ?? 0;

  List<Map> get _criteria {
    final items = (rubric['criteria'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    items.sort(
      (a, b) => _num(a['display_order']).compareTo(_num(b['display_order'])),
    );
    return items;
  }

  bool get _sectioned => rubric['scale']?.toString() == _sectionedScale;

  String get _scaleLabel {
    final scale = rubric['scale']?.toString() ?? '';
    if (scale == _sectionedScale) return 'Weighted sections';
    if (scale == 'Custom Scale') {
      return '${rubric['custom_max_score'] ?? 20}-point scale';
    }
    return scale.isEmpty ? 'Standard criteria' : scale.toLowerCase();
  }

  String get _recipientLabel {
    if (rubric['evaluation_type'] == 'peer') return 'Individual';
    return switch (rubric['target_type']?.toString()) {
      'individual' => 'Individual',
      'both' => 'Team + individual',
      _ => 'Team',
    };
  }

  static String _target(dynamic value) =>
      value?.toString() == 'individual' ? 'Individual' : 'Team';

  @override
  Widget build(BuildContext context) {
    final criteria = _criteria;
    final totalWeight = criteria.fold<num>(
      0,
      (sum, item) => sum + _num(item['weight']),
    );
    final status = rubric['status']?.toString() == 'draft'
        ? 'Draft'
        : 'Published';
    final assignment = showAssignment ? _assignment : '';
    final semester = showAssignment
        ? rubric['display_semester']?.toString().trim() ?? ''
        : '';
    final facts = [
      if (assignment.isNotEmpty) 'Assigned to $assignment',
      if (semester.isNotEmpty) semester,
      _scaleLabel,
      _recipientLabel,
      '${criteria.length} ${criteria.length == 1 ? 'criterion' : 'criteria'}',
      '${formatRubricPercentage(totalWeight)}% total weight',
      status,
    ];
    final secondary = DefensysTokens.textSecondaryOf(context);
    return LayoutBuilder(
      builder: (context, constraints) => ShadCard(
        key: const ValueKey('rubric-read-only-summary'),
        // Same card treatment as the editor's section cards.
        padding: EdgeInsets.all(constraints.maxWidth < 600 ? 16 : 24),
        backgroundColor: DefensysTokens.surfaceOf(context),
        radius: BorderRadius.circular(DefensysTokens.radiusLg),
        shadows: const [],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              rubric['name']?.toString() ?? 'Untitled rubric',
              style: DefensysTokens.sectionTitle.copyWith(
                color: DefensysTokens.textPrimaryOf(context),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final fact in facts)
                  ShadBadge.outline(
                    foregroundColor: secondary,
                    child: Text(
                      fact,
                      style: DefensysTokens.caption.copyWith(color: secondary),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (criteria.isEmpty)
              Text(
                'This rubric has no criteria.',
                style: DefensysTokens.body.copyWith(color: secondary),
              )
            else
              _CriteriaTable(
                rows: _sectioned
                    ? _sectionRows(criteria)
                    : _plainRows(criteria),
              ),
          ],
        ),
      ),
    );
  }

  List<_Row> _plainRows(List<Map> criteria, {bool indent = false}) => [
    for (final item in criteria)
      _Row(
        name: item['name']?.toString() ?? '',
        description: item['description']?.toString() ?? '',
        target: _target(item['target_type']),
        points: _num(item['max_score']),
        weight: _num(item['weight']),
        indent: indent,
      ),
  ];

  List<_Row> _sectionRows(List<Map> criteria) {
    final groups = <String, List<Map>>{};
    for (final item in criteria) {
      final section = item['section']?.toString().trim() ?? '';
      groups.putIfAbsent(section, () => []).add(item);
    }
    return [
      for (final entry in groups.entries) ...[
        _Row(
          name: entry.key.isEmpty ? 'Untitled section' : entry.key,
          target: _target(entry.value.first['target_type']),
          points: entry.value.fold<num>(
            0,
            (sum, item) => sum + _num(item['max_score']),
          ),
          weight: entry.value.fold<num>(
            0,
            (sum, item) => sum + _num(item['weight']),
          ),
          section: true,
        ),
        ..._plainRows(entry.value, indent: true),
      ],
    ];
  }
}

class _Row {
  const _Row({
    required this.name,
    required this.target,
    required this.points,
    required this.weight,
    this.description = '',
    this.section = false,
    this.indent = false,
  });
  final String name, description, target;
  final num points, weight;
  final bool section, indent;
}

class _CriteriaTable extends StatelessWidget {
  const _CriteriaTable({required this.rows});
  final List<_Row> rows;

  @override
  Widget build(BuildContext context) {
    final border = DefensysTokens.borderOf(context);
    final primary = DefensysTokens.textPrimaryOf(context);
    final secondary = DefensysTokens.textSecondaryOf(context);
    final header = DefensysTokens.caption.copyWith(
      color: secondary,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.4,
    );
    const numbers = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);

    Widget cell(
      Widget child, {
      Alignment alignment = Alignment.centerLeft,
      bool shaded = false,
    }) => Container(
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      color: shaded ? DefensysTokens.surfaceHigherOf(context) : null,
      child: child,
    );

    TableRow row(_Row item) {
      final style = DefensysTokens.tableCell.copyWith(
        color: primary,
        fontWeight: item.section ? FontWeight.w600 : FontWeight.w400,
      );
      return TableRow(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: border)),
        ),
        children: [
          cell(
            Padding(
              padding: EdgeInsets.only(left: item.indent ? 16 : 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, style: style),
                  if (item.description.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      item.description,
                      style: DefensysTokens.caption.copyWith(color: secondary),
                    ),
                  ],
                ],
              ),
            ),
            shaded: item.section,
          ),
          cell(Text(item.target, style: style), shaded: item.section),
          cell(
            Text('${item.points}', style: style.merge(numbers)),
            alignment: Alignment.centerRight,
            shaded: item.section,
          ),
          cell(
            Text(
              '${formatRubricPercentage(item.weight)}%',
              style: style.merge(numbers),
            ),
            alignment: Alignment.centerRight,
            shaded: item.section,
          ),
        ],
      );
    }

    final table = Table(
      columnWidths: const {
        0: FlexColumnWidth(),
        1: IntrinsicColumnWidth(),
        2: IntrinsicColumnWidth(),
        3: IntrinsicColumnWidth(),
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        TableRow(
          decoration: BoxDecoration(
            color: DefensysTokens.surfaceHigherOf(context),
          ),
          children: [
            cell(Text('CRITERION', style: header)),
            cell(Text('SCORED FOR', style: header)),
            cell(
              Text('POINTS', style: header),
              alignment: Alignment.centerRight,
            ),
            cell(
              Text('WEIGHT', style: header),
              alignment: Alignment.centerRight,
            ),
          ],
        ),
        for (final item in rows) row(item),
      ],
    );

    Widget stacked() => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++)
          Container(
            padding: EdgeInsets.fromLTRB(rows[i].indent ? 28 : 12, 10, 12, 10),
            decoration: BoxDecoration(
              color: rows[i].section
                  ? DefensysTokens.surfaceHigherOf(context)
                  : null,
              border: i == 0 ? null : Border(top: BorderSide(color: border)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  rows[i].name,
                  style: DefensysTokens.tableCell.copyWith(
                    color: primary,
                    fontWeight: rows[i].section
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${rows[i].target} · ${rows[i].points} pts · '
                  '${formatRubricPercentage(rows[i].weight)}%',
                  style: DefensysTokens.caption
                      .copyWith(color: secondary)
                      .merge(numbers),
                ),
                if (rows[i].description.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    rows[i].description,
                    style: DefensysTokens.caption.copyWith(color: secondary),
                  ),
                ],
              ],
            ),
          ),
      ],
    );

    // Narrow screens get a stacked list so no column scrolls out of view.
    return LayoutBuilder(
      builder: (context, constraints) => ClipRRect(
        borderRadius: BorderRadius.circular(DefensysTokens.radiusMd),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: border),
            borderRadius: BorderRadius.circular(DefensysTokens.radiusMd),
          ),
          child: constraints.maxWidth < 480 ? stacked() : table,
        ),
      ),
    );
  }
}
