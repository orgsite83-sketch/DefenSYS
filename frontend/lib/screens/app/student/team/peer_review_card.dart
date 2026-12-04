import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../theme/defensys_tokens.dart';
import '../../../../widgets/shadcn/defensys_shadcn_scope.dart';
import 'team_section_card.dart';

/// The single place the Team tab asks for peer evaluations. While reviews are
/// open it shows progress and one primary action; once complete it collapses
/// to a one-line confirmation.
class PeerReviewCard extends StatelessWidget {
  const PeerReviewCard({
    super.key,
    required this.reviewed,
    required this.total,
    required this.complete,
    this.onOpen,
  });

  final int reviewed;
  final int total;
  final bool complete;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    return complete ? _buildComplete(context) : _buildPending(context);
  }

  Widget _buildPending(BuildContext context) {
    final maroon = DefensysTokens.maroonOf(context);
    final remaining = (total - reviewed).clamp(0, total);
    final subtitle = total == 0
        ? 'Evaluate your team and yourself'
        : remaining == 1
        ? '1 evaluation left'
        : '$remaining evaluations left';

    return TeamSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: maroon.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(DefensysTokens.radiusMd + 2),
                ),
                child: Icon(
                  Icons.assignment_turned_in_outlined,
                  size: 20,
                  color: DefensysTokens.maroonTextOf(context),
                ),
              ),
              const SizedBox(width: DefensysTokens.spacingMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Peer evaluation',
                      style: teamText(context, size: 15, weight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: teamText(
                        context,
                        size: 13,
                        color: DefensysTokens.textSecondaryOf(context),
                      ),
                    ),
                  ],
                ),
              ),
              if (total > 0)
                Text(
                  '$reviewed / $total',
                  style: teamText(context, size: 13, weight: FontWeight.w700),
                ),
            ],
          ),
          if (total > 0) ...[
            const SizedBox(height: 14),
            DefensysShadcnScope(
              child: ShadProgress(
                value: reviewed / total,
                color: maroon,
                backgroundColor: DefensysTokens.surfaceHigherOf(context),
                minHeight: 6,
              ),
            ),
          ],
          const SizedBox(height: 14),
          DefensysShadcnScope(
            child: ShadButton(
              width: double.infinity,
              height: DefensysTokens.buttonHeightPrimary,
              backgroundColor: maroon,
              hoverBackgroundColor: DefensysTokens.isDark(context)
                  ? maroon.withValues(alpha: 0.9)
                  : DefensysTokens.maroonDark,
              foregroundColor: Colors.white,
              onPressed: onOpen,
              trailing: const Icon(Icons.arrow_forward_rounded, size: 16, color: Colors.white),
              child: Text(
                reviewed == 0 ? 'Start evaluations' : 'Continue evaluations',
                style: teamText(
                  context,
                  size: 14,
                  weight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildComplete(BuildContext context) {
    final success = DefensysTokens.successTextOf(context);
    return TeamSectionCard(
      padding: EdgeInsets.zero,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: DefensysTokens.successBgOf(context),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.check_rounded, size: 18, color: success),
                ),
                const SizedBox(width: DefensysTokens.spacingMd),
                Expanded(
                  child: Text(
                    'Peer reviews submitted',
                    style: teamText(context, size: 14, weight: FontWeight.w600),
                  ),
                ),
                if (total > 0)
                  Text(
                    '$total / $total',
                    style: teamText(
                      context,
                      size: 13,
                      weight: FontWeight.w600,
                      color: success,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
