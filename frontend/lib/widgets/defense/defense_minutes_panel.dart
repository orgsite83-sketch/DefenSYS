import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/team_workflow_status.dart';
import '../../theme/defensys_tokens.dart';
import '../repository/deliverable_file_widgets.dart';
import '../repository/stage_next_step.dart';
import '../shadcn/defensys_shadcn_scope.dart';

/// Position of `minutes_status` in the signing order (0 = nobody signed).
int minutesSigningRank(String? status) => switch (status) {
  'draft' => 1,
  'submitted' => 2,
  'adviser_signed' => 3,
  'completed' => 4,
  _ => 0,
};

/// The three signatures official minutes need, in order. Shared by the
/// Defense tab, the documenter queue and the minutes form so every role
/// reads the same progress.
List<StagePathStep> minutesSigningSteps(
  String? status, {
  bool yourTurn = false,
  bool short = false,
  List<String?> names = const [],
}) {
  final rank = minutesSigningRank(status);
  // Signatures already recorded: documenter on submit, then adviser, chair.
  final signed = rank >= 2 ? rank - 1 : 0;
  final labels = short
      ? const ['Documenter', 'Adviser', 'Chair']
      : const ['Documenter signs', 'Adviser signs', 'Chair signs'];
  String? name(int index) {
    final value = index < names.length ? names[index]?.trim() : null;
    return value == null || value.isEmpty ? null : value;
  }

  return [
    for (var index = 0; index < 3; index++)
      if (index < signed)
        StagePathStep(labels[index], 'Signed', StagePathState.done)
      else if (index == signed)
        StagePathStep(
          labels[index],
          yourTurn
              ? 'Your turn'
              : index == 0 && rank == 1
              ? 'In progress'
              : name(index) ??
                    (index == 0 && rank == 0 ? 'Waiting' : 'Awaiting'),
          StagePathState.current,
        )
      else
        StagePathStep(
          labels[index],
          name(index) ?? 'To sign',
          StagePathState.upcoming,
        ),
  ];
}

/// The official minutes of one defense: who still has to sign, and the PDF
/// once it exists. Students cannot edit minutes; this is a status display.
class DefenseMinutesPanel extends StatelessWidget {
  const DefenseMinutesPanel({
    super.key,
    required this.status,
    required this.statusLabel,
    this.notRequired = false,
    this.actionLabel,
    this.onOpen,
    this.yourTurn = false,
  });

  /// `minutes_status` from the schedule: null/not_started, draft, submitted,
  /// adviser_signed or completed.
  final String? status;

  /// Existing plain-language status line (kept verbatim for every role).
  final String statusLabel;
  final bool notRequired;
  final String? actionLabel;
  final VoidCallback? onOpen;

  /// The viewer's signature is the next one needed; the action becomes primary.
  final bool yourTurn;

  @override
  Widget build(BuildContext context) {
    final rank = minutesSigningRank(status);
    final completed = rank == 4;
    final text = TextStyle(fontFamily: DefensysTokens.fontFamilyInter);
    final secondary = DefensysTokens.textSecondaryOf(context);

    final steps = minutesSigningSteps(status, yourTurn: yourTurn);

    final (badge, tone) = switch (rank) {
      4 => ('Complete', WorkflowStatusTone.success),
      2 || 3 => ('Signing', WorkflowStatusTone.attention),
      1 => ('Drafting', WorkflowStatusTone.neutral),
      _ => ('Pending', WorkflowStatusTone.neutral),
    };

    return DefensysShadcnScope(
      maroonActions: true,
      child: Container(
        key: const ValueKey('defense-minutes-panel'),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: DefensysTokens.surfaceHigherOf(context),
          borderRadius: BorderRadius.circular(14),
          border: completed
              ? Border.all(
                  color: DefensysTokens.successFillOf(
                    context,
                  ).withValues(alpha: 0.35),
                )
              : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: DefensysTokens.surfaceOf(context),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    completed
                        ? Icons.verified_outlined
                        : Icons.description_outlined,
                    size: 20,
                    color: completed
                        ? DefensysTokens.successTextOf(context)
                        : DefensysTokens.maroonTextOf(context),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          'Defense minutes',
                          style: text.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: DefensysTokens.textPrimaryOf(context),
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        statusLabel,
                        style: text.copyWith(fontSize: 12.5, color: secondary),
                      ),
                    ],
                  ),
                ),
                if (!notRequired) ...[
                  const SizedBox(width: 8),
                  DeliverableStatusBadge(label: badge, tone: tone),
                ],
              ],
            ),
            if (!notRequired) ...[
              const SizedBox(height: 16),
              StageStepTracker(steps: steps),
            ],
            if (actionLabel != null && onOpen != null) ...[
              const SizedBox(height: 16),
              LayoutBuilder(
                builder: (context, constraints) {
                  final full = constraints.maxWidth < 420;
                  final icon = Icon(
                    completed
                        ? Icons.picture_as_pdf_outlined
                        : yourTurn
                        ? Icons.draw_outlined
                        : Icons.description_outlined,
                    size: 18,
                  );
                  final label = Text(actionLabel!);
                  final button = completed || yourTurn
                      ? ShadButton(
                          key: const ValueKey('defense-minutes-open'),
                          height: DefensysTokens.buttonHeightPrimary,
                          width: full ? double.infinity : null,
                          onPressed: onOpen,
                          leading: icon,
                          child: label,
                        )
                      : ShadButton.outline(
                          key: const ValueKey('defense-minutes-open'),
                          height: DefensysTokens.buttonHeightPrimary,
                          width: full ? double.infinity : null,
                          onPressed: onOpen,
                          leading: icon,
                          child: label,
                        );
                  return Align(alignment: Alignment.centerLeft, child: button);
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}
