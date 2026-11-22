import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../theme/defensys_tokens.dart';

/// Keeps a proposal and its supporting deliverables in one visual scope.
class ConceptReviewSection extends StatelessWidget {
  const ConceptReviewSection({
    super.key,
    required this.titleReview,
    required this.deliverables,
    this.onReviewFiles,
  });

  final Widget titleReview;
  final Widget deliverables;
  final VoidCallback? onReviewFiles;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: DefensysTokens.surfaceOf(context),
      border: Border.all(color: DefensysTokens.borderOf(context)),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        titleReview,
        if (onReviewFiles == null)
          Divider(height: 24, color: DefensysTokens.borderOf(context))
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Divider(color: DefensysTokens.borderOf(context)),
                ),
                const SizedBox(width: 8),
                ShadButton.ghost(
                  size: ShadButtonSize.sm,
                  height: 32,
                  onPressed: onReviewFiles,
                  trailing: const Icon(Icons.arrow_forward, size: 14),
                  child: const Text('Review files'),
                ),
              ],
            ),
          ),
        deliverables,
      ],
    ),
  );
}

/// Keeps title status in the trailing corner without tinting the proposal.
class TitleReviewHeader extends StatelessWidget {
  const TitleReviewHeader({
    super.key,
    required this.label,
    required this.statusLabel,
    required this.accepted,
    this.state,
    this.status,
  });

  final String label;
  final String statusLabel;
  final bool accepted;
  final String? state;
  final Widget? status;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: DefensysTokens.textSecondaryOf(context),
          ),
        ),
      ),
      const SizedBox(width: 12),
      Flexible(
        child: Align(
          alignment: Alignment.centerRight,
          child:
              status ??
              TitleReviewStatus(
                label: statusLabel,
                accepted: accepted,
                state: state,
              ),
        ),
      ),
    ],
  );
}

/// Title states remain readable without tinting the whole proposal.
class TitleReviewStatus extends StatelessWidget {
  const TitleReviewStatus({
    super.key,
    required this.label,
    required this.accepted,
    this.state,
  });

  final String label;
  final bool accepted;
  final String? state;

  static IconData iconFor(String? state) => switch (state) {
    'accepted' => Icons.check_circle_outline,
    'submitted' => Icons.schedule_outlined,
    'changes_requested' => Icons.edit_note_outlined,
    _ => Icons.info_outline,
  };

  static Color colorFor(BuildContext context, String? state) {
    final dark = DefensysTokens.isDark(context);
    return switch (state) {
      'accepted' => dark ? const Color(0xFF6EE7B7) : DefensysTokens.successText,
      'submitted' =>
        dark ? const Color(0xFFFCD34D) : DefensysTokens.warningText,
      'changes_requested' =>
        dark ? const Color(0xFFFDBA74) : DefensysTokens.revisionText,
      _ => DefensysTokens.textSecondaryOf(context),
    };
  }

  @override
  Widget build(BuildContext context) {
    final dark = DefensysTokens.isDark(context);
    final effectiveState = accepted ? 'accepted' : state;
    final color = colorFor(context, effectiveState);
    final highlighted = const [
      'accepted',
      'submitted',
      'changes_requested',
    ].contains(effectiveState);
    final background = switch (effectiveState) {
      'accepted' => DefensysTokens.successBg,
      'submitted' => DefensysTokens.warningBg,
      'changes_requested' => DefensysTokens.revisionBg,
      _ => DefensysTokens.neutralBg,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: highlighted
          ? BoxDecoration(
              color: dark ? color.withValues(alpha: 0.12) : background,
              border: Border.all(color: color.withValues(alpha: 0.25)),
              borderRadius: BorderRadius.circular(6),
            )
          : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(iconFor(effectiveState), size: 14, color: color),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              style: DefensysTokens.caption.copyWith(
                color: color,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
