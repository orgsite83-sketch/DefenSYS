import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:defensys/theme/defensys_tokens.dart';
import '../shadcn/defensys_shadcn_scope.dart';

bool _isAutomaticConceptPaper(Map<String, dynamic> item) {
  final policy = item['file_policy'] as Map? ?? {};
  if (policy['auto_added_for'] == 'concept_selection') return true;

  // Older automatic definitions predate the origin marker. Match only their
  // generated identifiers and default labels, never a manually numbered paper.
  final number = '${item['deliverable_id'] ?? ''}';
  final label = '${item['label'] ?? ''}'.trim().toLowerCase();
  return (RegExp(r'^CONCEPT_PAPERS(?:_\d+)?$').hasMatch(number) &&
          label == 'concept papers' &&
          policy['mode'] == 'concepts') ||
      (RegExp(r'^APPROVED_CONCEPT(?:_\d+)?$').hasMatch(number) &&
          label == 'approved concept paper' &&
          policy['purpose'] == 'approved_concept');
}

void ensureConceptPapers(
  List<Map<String, dynamic>> items,
  Map<String, dynamic> config, {
  List<Map<String, dynamic>> sharedItems = const [],
}) {
  if (config['enabled'] != true) {
    final automaticNumbers = items
        .where(_isAutomaticConceptPaper)
        .map((row) => row['deliverable_id'])
        .toSet();
    if (sharedItems.isNotEmpty) {
      sharedItems.removeWhere(
        (row) =>
            automaticNumbers.contains(row['team_deliverable_id']) ||
            _isAutomaticConceptPaper(row),
      );
    }
    items.removeWhere((item) {
      if (!_isAutomaticConceptPaper(item)) return false;
      (item['_labelController'] as TextEditingController?)?.dispose();
      (item['_templateController'] as TextEditingController?)?.dispose();
      return true;
    });
    return;
  }
  final finals = items
      .where(
        (d) =>
            (d['file_policy'] as Map?)?['purpose'] == 'approved_concept' ||
            (d['deliverable_type'] == 'post' &&
                const [
                  'approved concept paper',
                  'approved concept papers',
                ].contains('${d['label'] ?? ''}'.trim().toLowerCase())),
      )
      .toList();
  if (finals.isNotEmpty) {
    for (final item in finals) {
      item['required'] = true;
      item['deliverable_type'] = 'post';
      item['file_policy'] = {
        ...Map<String, dynamic>.from(item['file_policy'] as Map? ?? {}),
        'mode': (item['file_policy'] as Map?)?['mode'] ?? 'single',
        'purpose': 'approved_concept',
      };
    }
  } else if (!sharedItems.any(
    (item) =>
        (item['file_policy'] as Map?)?['auto_added_for'] ==
            'concept_selection' &&
        (item['file_policy'] as Map?)?['purpose'] == 'approved_concept' &&
        item['deliverable_type'] == 'post',
  )) {
    var id = 'APPROVED_CONCEPT';
    var suffix = 1;
    while (items.any((d) => d['deliverable_id'] == id)) {
      id = 'APPROVED_CONCEPT_${++suffix}';
    }
    items.add({
      'deliverable_id': id,
      'label': 'Approved Concept Paper',
      'deliverable_type': 'post',
      'requirement_timing': 'scheduling',
      'deadline_hours_before': 24,
      'required': true,
      'file_format': 'pdf',
      'display_order': items.length + 1,
      'file_policy': {
        'mode': 'single',
        'purpose': 'approved_concept',
        'auto_added_for': 'concept_selection',
      },
    });
  }
  final proposals = items
      .where((d) => (d['file_policy'] as Map?)?['mode'] == 'concepts')
      .toList();
  if (proposals.isNotEmpty) {
    for (final item in proposals) {
      item['required'] = true;
      item['deliverable_type'] = 'pre';
      item['requirement_timing'] = 'scheduling';
    }
    return;
  }
  if (sharedItems.any(
    (item) =>
        (item['file_policy'] as Map?)?['auto_added_for'] ==
            'concept_selection' &&
        (item['file_policy'] as Map?)?['mode'] == 'concepts' &&
        item['deliverable_type'] == 'pre',
  )) {
    return;
  }
  var number = 'CONCEPT_PAPERS';
  var suffix = 1;
  while (items.any((d) => d['deliverable_id'] == number)) {
    number = 'CONCEPT_PAPERS_${++suffix}';
  }
  items.add({
    'deliverable_id': number,
    'label': 'Concept Papers',
    'deliverable_type': 'pre',
    'required': true,
    'requirement_timing': 'scheduling',
    'deadline_hours_before': 24,
    'display_order': items.length + 1,
    'file_format': 'pdf',
    'is_defense_material': true,
    'file_policy': {
      'mode': 'concepts',
      'auto_added_for': 'concept_selection',
      'slots': [
        {
          'key': 'paper',
          'label': 'Concept paper',
          'file_format': 'pdf',
          'required': true,
        },
      ],
    },
  });
}

class WorkflowChoice extends StatelessWidget {
  const WorkflowChoice({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.enabled = true,
  });
  final String value;
  final Map<String, String> options;
  final ValueChanged<String> onChanged;
  final bool enabled;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.hasBoundedWidth ? constraints.maxWidth : null;
      return ShadSelect<String>(
        key: ValueKey(value),
        initialValue: value,
        enabled: enabled,
        minWidth: width,
        maxWidth: width,
        selectedOptionBuilder: (_, value) =>
            Text(options[value] ?? value, overflow: TextOverflow.ellipsis),
        options: options.entries.map(
          (e) => ShadOption(value: e.key, child: Text(e.value)),
        ),
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );
    },
  );
}

class ConceptSettings extends StatelessWidget {
  const ConceptSettings({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.isPit = false,
    this.showWorkflowChoices = false,
  });
  final Map<String, dynamic> value;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final bool enabled;
  final bool isPit;
  final bool showWorkflowChoices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final borderColor = DefensysTokens.borderOf(context);
    final secondaryColor = DefensysTokens.textSecondaryOf(context);
    final requiredCount = value['required_count'] is int
        ? value['required_count'] as int
        : 3;
    final customCount = requiredCount > 3;

    Widget policyField(String label, Widget choice) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 20),
          child: Text(
            label,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: DefensysTokens.textPrimaryOf(context),
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(height: 8),
        choice,
      ],
    );

    return DefensysShadcnScope(
      child: Container(
        width: double.infinity,
        decoration: showWorkflowChoices
            ? null
            : BoxDecoration(
                color: DefensysTokens.backgroundOf(context),
                border: Border.all(color: borderColor),
                borderRadius: BorderRadius.circular(DefensysTokens.radiusLg),
              ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showWorkflowChoices)
              Padding(
                padding: EdgeInsets.zero,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Stage type',
                      style: TextStyle(
                        fontFamily: DefensysTokens.fontFamilyInter,
                        fontSize: 13,
                        color: DefensysTokens.textPrimaryOf(context),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final width = constraints.maxWidth < 600
                            ? constraints.maxWidth
                            : (constraints.maxWidth - 12) / 2;
                        return ShadRadioGroup<bool>(
                          initialValue: value['enabled'] == true,
                          enabled: enabled,
                          axis: Axis.horizontal,
                          spacing: 12,
                          runSpacing: 12,
                          onChanged: (selected) {
                            if (selected != null &&
                                selected != (value['enabled'] == true)) {
                              onChanged({
                                'required_count': 3,
                                ...value,
                                'enabled': selected,
                              });
                            }
                          },
                          items: [
                            for (final concept in [false, true])
                              SizedBox(
                                width: width,
                                child: InkWell(
                                  canRequestFocus: false,
                                  borderRadius: BorderRadius.circular(
                                    DefensysTokens.radiusMd,
                                  ),
                                  onTap: enabled
                                      ? () => onChanged({
                                          'required_count': 3,
                                          ...value,
                                          'enabled': concept,
                                        })
                                      : null,
                                  child: Container(
                                    key: ValueKey(
                                      'stage-workflow-${concept ? 'concept' : 'standard'}',
                                    ),
                                    padding: EdgeInsets.all(
                                      (value['enabled'] == true) == concept
                                          ? 15
                                          : 16,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          (value['enabled'] == true) == concept
                                          ? DefensysTokens.maroonOf(
                                              context,
                                            ).withValues(
                                              alpha:
                                                  DefensysTokens.isDark(context)
                                                  ? 0.12
                                                  : 0.04,
                                            )
                                          : DefensysTokens.surfaceOf(context),
                                      borderRadius: BorderRadius.circular(
                                        DefensysTokens.radiusMd,
                                      ),
                                      border: Border.all(
                                        color:
                                            (value['enabled'] == true) ==
                                                concept
                                            ? DefensysTokens.maroonTextOf(
                                                context,
                                              )
                                            : borderColor,
                                        width:
                                            (value['enabled'] == true) ==
                                                concept
                                            ? 2
                                            : 1,
                                      ),
                                    ),
                                    child: ShadRadio<bool>(
                                      value: concept,
                                      color: DefensysTokens.maroon,
                                      label: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            concept
                                                ? 'Concept selection'
                                                : 'Standard defense',
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  color:
                                                      DefensysTokens.textPrimaryOf(
                                                        context,
                                                      ),
                                                  fontFamily: DefensysTokens
                                                      .fontFamilyInter,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            concept
                                                ? 'Teams present concepts; the panel picks one.'
                                                : "Evaluate the team's existing project.",
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color: secondaryColor,
                                                ),
                                          ),
                                          if (concept) ...[
                                            const SizedBox(height: 8),
                                            ShadBadge.secondary(
                                              child: Text(
                                                'Panel-only grading (100%)',
                                                style: TextStyle(
                                                  fontFamily: DefensysTokens
                                                      .fontFamilyInter,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color:
                                                      DefensysTokens.textPrimaryOf(
                                                        context,
                                                      ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: ShadCheckbox(
                        value: value['enabled'] == true,
                        enabled: enabled,
                        label: Text(
                          'Concept selection',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: DefensysTokens.textPrimaryOf(context),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        sublabel: Text(
                          isPit
                              ? 'Review proposed or assigned concepts. Grading requires only panel evaluation (100%).'
                              : 'When enabled, grading requires only the panel (100%). Adviser and peer evaluations are not required.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: secondaryColor,
                            fontFamily: DefensysTokens.fontFamilyInter,
                          ),
                        ),
                        onChanged: (v) => onChanged({
                          'required_count': 3,
                          ...value,
                          'enabled': v,
                        }),
                      ),
                    ),
                    if (value['enabled'] == true) ...[
                      const SizedBox(width: 8),
                      ShadBadge.secondary(
                        child: Text(
                          isPit ? 'PIT Track' : 'Panel-only grading',
                          style: const TextStyle(
                            fontFamily: DefensysTokens.fontFamilyInter,
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            if (value['enabled'] == true)
              _ConceptPolicyFrame(
                framed: showWorkflowChoices,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final columns = constraints.maxWidth >= 1080
                            ? 3
                            : constraints.maxWidth >= 680
                            ? 2
                            : 1;
                        final fieldWidth =
                            (constraints.maxWidth - (columns - 1) * 16) /
                            columns;
                        return Wrap(
                          spacing: 16,
                          runSpacing: 18,
                          children: [
                            SizedBox(
                              width: fieldWidth,
                              child: policyField(
                                'Concepts required per hearing',
                                Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    WorkflowChoice(
                                      value: customCount
                                          ? 'custom'
                                          : '$requiredCount',
                                      enabled: enabled,
                                      options: {
                                        '1': '1 concept',
                                        '2': '2 concepts',
                                        '3': '3 concepts',
                                        'custom': customCount
                                            ? '$requiredCount concepts (custom)'
                                            : 'Custom count…',
                                      },
                                      onChanged: (choice) => onChanged({
                                        ...value,
                                        'required_count': choice == 'custom'
                                            ? (customCount ? requiredCount : 4)
                                            : int.parse(choice),
                                      }),
                                    ),
                                    if (customCount) ...[
                                      const SizedBox(height: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: DefensysTokens.surfaceOf(
                                            context,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            DefensysTokens.radiusMd,
                                          ),
                                          border: Border.all(
                                            color: borderColor,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                'Custom count · 4–10',
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      color: secondaryColor,
                                                    ),
                                              ),
                                            ),
                                            IconButton(
                                              tooltip: 'Fewer concepts',
                                              visualDensity:
                                                  VisualDensity.compact,
                                              onPressed:
                                                  enabled && requiredCount > 4
                                                  ? () => onChanged({
                                                      ...value,
                                                      'required_count':
                                                          requiredCount - 1,
                                                    })
                                                  : null,
                                              icon: const Icon(
                                                Icons.remove_rounded,
                                                size: 18,
                                              ),
                                            ),
                                            SizedBox(
                                              width: 28,
                                              child: Text(
                                                '$requiredCount',
                                                textAlign: TextAlign.center,
                                                style: theme
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      fontFeatures: const [
                                                        FontFeature.tabularFigures(),
                                                      ],
                                                    ),
                                              ),
                                            ),
                                            IconButton(
                                              tooltip: 'More concepts',
                                              visualDensity:
                                                  VisualDensity.compact,
                                              onPressed:
                                                  enabled && requiredCount < 10
                                                  ? () => onChanged({
                                                      ...value,
                                                      'required_count':
                                                          requiredCount + 1,
                                                    })
                                                  : null,
                                              icon: const Icon(
                                                Icons.add_rounded,
                                                size: 18,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: ShadAlert(
                      icon: const Icon(LucideIcons.info, size: 16),
                      description: Text(
                        isPit
                            ? 'Automatically adds required concept papers. Every team submits the configured count; a supplied project/module fills the first concept. Instructor review and panel approval remain required.'
                            : 'Automatically adds required concept papers. Every team submits the configured count; a supplied project/module fills the first concept. Existing title review, document review, and endorsement remain required.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: secondaryColor,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Concept options sit in their own panel below the stage type cards, or
/// under a divider inside the PIT card.
class _ConceptPolicyFrame extends StatelessWidget {
  const _ConceptPolicyFrame({required this.framed, required this.children});
  final bool framed;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final borderColor = DefensysTokens.borderOf(context);
    if (!framed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Divider(height: 1, color: borderColor),
          ...children,
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        decoration: BoxDecoration(
          color: DefensysTokens.backgroundOf(context),
          border: Border.all(color: borderColor),
          borderRadius: BorderRadius.circular(DefensysTokens.radiusLg),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

class DocumentPolicyEditor extends StatelessWidget {
  const DocumentPolicyEditor({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.allowConcepts = false,
    this.deliverableLabel,
    this.fileFormat,
    this.required = true,
  });

  final Map<String, dynamic> value;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final bool enabled;
  final bool allowConcepts;
  final String? deliverableLabel;
  final String? fileFormat;
  final bool required;

  Widget _buildFileStepper({
    required BuildContext context,
    required String label,
    required int count,
    required int min,
    required int max,
    required ValueChanged<int> onStep,
    required bool isEnabled,
  }) {
    final theme = Theme.of(context);
    final borderColor = DefensysTokens.borderOf(context);
    final secondaryColor = DefensysTokens.textSecondaryOf(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceOf(context),
        borderRadius: BorderRadius.circular(DefensysTokens.radiusMd),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: secondaryColor,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: 'Fewer files',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            onPressed: isEnabled && count > min
                ? () => onStep(count - 1)
                : null,
            icon: const Icon(Icons.remove_rounded, size: 16),
          ),
          SizedBox(
            width: 26,
            child: Text(
              '$count',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          IconButton(
            tooltip: 'More files',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            onPressed: isEnabled && count < max
                ? () => onStep(count + 1)
                : null,
            icon: const Icon(Icons.add_rounded, size: 16),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mode = value['mode']?.toString() ?? 'single';
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryColor = isDark
        ? const Color(0xFFF1F5F9)
        : const Color(0xFF1E293B);
    final secondaryColor = isDark
        ? const Color(0xFF94A3B8)
        : const Color(0xFF64748B);

    final minFiles = (value['min_files'] is int)
        ? value['min_files'] as int
        : 1;
    final maxFiles = (value['max_files'] is int)
        ? value['max_files'] as int
        : 10;

    void selectMode(String newMode) {
      final slotLabel = (deliverableLabel?.trim().isNotEmpty == true)
          ? deliverableLabel!.trim()
          : 'Concept paper';
      final slotFormat = fileFormat ?? 'pdf';

      onChanged({
        'mode': newMode,
        if (value['purpose'] != null) 'purpose': value['purpose'],
        if (value['auto_added_for'] != null)
          'auto_added_for': value['auto_added_for'],
        if (newMode == 'multiple') ...{
          'min_files': minFiles,
          'max_files': maxFiles < minFiles ? minFiles : maxFiles,
        },
        if (newMode == 'concepts')
          'slots': [
            {
              'key': 'paper',
              'label': slotLabel,
              'required': required,
              'file_format': slotFormat,
            },
          ],
      });
    }

    return DefensysShadcnScope(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final isCompact = constraints.maxWidth < 540;
                final choiceWidget = SizedBox(
                  width: isCompact ? double.infinity : 220,
                  child: WorkflowChoice(
                    value: mode == 'named' ? 'single' : mode,
                    enabled: enabled,
                    options: {
                      'single': 'One file',
                      if (value['purpose'] != 'approved_concept' &&
                          (allowConcepts || mode == 'concepts'))
                        'concepts': 'Documents for each concept',
                      'multiple': 'Multiple attachments',
                    },
                    onChanged: selectMode,
                  ),
                );

                if (isCompact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Documents in this deliverable',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                          color: primaryColor,
                        ),
                      ),
                      const SizedBox(height: 6),
                      choiceWidget,
                    ],
                  );
                }

                return Row(
                  children: [
                    Text(
                      'Documents in this deliverable:',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                        color: primaryColor,
                      ),
                    ),
                    const SizedBox(width: 10),
                    choiceWidget,
                    if (mode == 'single') ...[
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          '(Single uploaded file)',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: secondaryColor,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
            if (mode == 'multiple') ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _buildFileStepper(
                    context: context,
                    label: 'At least',
                    count: minFiles,
                    min: 1,
                    max: maxFiles,
                    isEnabled: enabled,
                    onStep: (newMin) {
                      onChanged({
                        ...value,
                        'min_files': newMin,
                        if (maxFiles < newMin) 'max_files': newMin,
                      });
                    },
                  ),
                  _buildFileStepper(
                    context: context,
                    label: 'Up to',
                    count: maxFiles,
                    min: minFiles,
                    max: 50,
                    isEnabled: enabled,
                    onStep: (newMax) {
                      onChanged({
                        ...value,
                        'max_files': newMax,
                        if (minFiles > newMax) 'min_files': newMax,
                      });
                    },
                  ),
                ],
              ),
            ],
            if (mode == 'concepts') ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 14,
                    color: secondaryColor,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'These document slots repeat for each required concept.',
                      style: TextStyle(
                        fontSize: 12,
                        color: secondaryColor,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
