import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:defensys/theme/defensys_tokens.dart';
import 'package:defensys/widgets/shadcn/defensys_shadcn_scope.dart';

/// First position a stage may move to: right after the last locked stage
/// among the *other* stages, matching the server's ordering checks. A stage
/// that is not moving may stay where it is.
int firstMovablePosition(
  List<Map<String, dynamic>> stages, {
  required bool Function(Map<String, dynamic> stage) isLocked,
  Object? currentStageId,
}) {
  var position = 0, boundary = 0;
  for (final stage in stages) {
    if (currentStageId != null &&
        stage['id']?.toString() == currentStageId.toString()) {
      continue;
    }
    position++;
    if (isLocked(stage)) boundary = position;
  }
  return boundary + 1;
}

/// Position picker for one stage. Locked stages keep their place, and other
/// stages may only be placed after the last locked stage (the server enforces
/// the same rule).
class PipelinePositionSelector extends StatelessWidget {
  const PipelinePositionSelector({
    super.key,
    required this.selectedPosition,
    required this.totalSlots,
    required this.existingStages,
    required this.currentStageName,
    required this.onPositionChanged,
    this.editing = false,
    this.initialOrder,
    this.isLocked = false,
    this.minPosition = 1,
    this.lockReason,
  });
  final int selectedPosition, totalSlots, minPosition;
  final List<Map<String, dynamic>> existingStages;
  final String currentStageName;
  final bool editing, isLocked;
  final int? initialOrder;
  final String? lockReason;
  final ValueChanged<int> onPositionChanged;

  /// Other stages in sequence order, without the stage being edited.
  List<Map<String, dynamic>> get _otherStages {
    final others = List<Map<String, dynamic>>.from(existingStages);
    if (editing && initialOrder != null) {
      final index = initialOrder! - 1;
      if (index >= 0 && index < others.length) others.removeAt(index);
    }
    return others;
  }

  String _placement(int position) {
    final others = _otherStages;
    if (position <= 1) return 'First stage';
    final before = position - 2;
    if (before < 0 || before >= others.length) return 'Last stage';
    final label = others[before]['label']?.toString().trim() ?? '';
    return label.isEmpty ? 'After stage ${position - 1}' : 'After $label';
  }

  @override
  Widget build(BuildContext context) {
    final secondary = DefensysTokens.textSecondaryOf(context);
    final primary = DefensysTokens.textPrimaryOf(context);
    final first = minPosition.clamp(1, totalSlots);
    final positions = <int>{
      // An unlocked stage may always keep its current place.
      if (editing && initialOrder != null && initialOrder! <= totalSlots)
        initialOrder!,
      for (var p = first; p <= totalSlots; p++) p,
    }.toList()..sort();
    final canMove = !isLocked && positions.length > 1;
    final helper = isLocked
        ? (lockReason ?? 'Locked stages keep their position.')
        : first > 1
        ? "Can't be placed before locked stages."
        : null;
    final valueStyle = TextStyle(
      fontFamily: DefensysTokens.fontFamilyInter,
      fontSize: 13.5,
      fontWeight: FontWeight.w600,
      color: primary,
    );

    return DefensysShadcnScope(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Position in pipeline',
            style: TextStyle(
              fontFamily: DefensysTokens.fontFamilyInter,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: primary,
            ),
          ),
          const SizedBox(height: 6),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.hasBoundedWidth
                  ? constraints.maxWidth
                  : null;
              return ShadSelect<int>(
                key: ValueKey('stage-position-$selectedPosition-$canMove'),
                initialValue: selectedPosition,
                enabled: canMove,
                minWidth: width,
                maxWidth: width,
                selectedOptionBuilder: (_, value) => Row(
                  children: [
                    Icon(
                      isLocked
                          ? Icons.lock_outline_rounded
                          : Icons.format_list_numbered_rounded,
                      size: 16,
                      color: secondary,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Position $value of $totalSlots',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: valueStyle,
                      ),
                    ),
                  ],
                ),
                options: [
                  for (final position in positions)
                    ShadOption<int>(
                      value: position,
                      child: Text(
                        '$position · ${_placement(position)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: DefensysTokens.fontFamilyInter,
                          fontSize: 13,
                          color: primary,
                        ),
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value != null && value != selectedPosition) {
                    onPositionChanged(value);
                  }
                },
              );
            },
          ),
          if (helper != null) ...[
            const SizedBox(height: 6),
            Text(
              helper,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: DefensysTokens.fontFamilyInter,
                fontSize: 12,
                color: secondary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
