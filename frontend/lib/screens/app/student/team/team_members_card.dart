import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../theme/defensys_tokens.dart';
import '../../../../widgets/shadcn/defensys_shadcn_scope.dart';
import 'team_overview_format.dart';
import 'team_section_card.dart';

/// One roster row, already resolved from the raw dashboard payload.
class TeamMemberEntry {
  const TeamMemberEntry({
    required this.name,
    required this.isLeader,
    required this.isCurrent,
    required this.isEvaluated,
  });

  final String name;
  final bool isLeader;
  final bool isCurrent;
  final bool isEvaluated;

  String get initials => personInitials(name);
}

/// Team roster. While peer evaluation is open (or complete) each row shows its
/// review status — the student's own row tracks the self-evaluation — and
/// opens Peer Eval; otherwise rows show the member's role.
class TeamMembersCard extends StatelessWidget {
  const TeamMembersCard({
    super.key,
    required this.members,
    required this.showReviewStatus,
    this.onOpenPeerEval,
  });

  final List<TeamMemberEntry> members;
  final bool showReviewStatus;
  final VoidCallback? onOpenPeerEval;

  @override
  Widget build(BuildContext context) {
    return TeamSectionCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Row(
              children: [
                Text(
                  'Team members',
                  style: teamText(context, size: 15, weight: FontWeight.w700),
                ),
                const SizedBox(width: DefensysTokens.spacingSm),
                DefensysShadcnScope(
                  child: ShadBadge.secondary(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                    child: Text(
                      '${members.length}',
                      style: teamText(
                        context,
                        size: 12,
                        weight: FontWeight.w600,
                        color: DefensysTokens.textSecondaryOf(context),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (members.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Text(
                'No teammates listed yet.',
                style: teamText(
                  context,
                  size: 13,
                  color: DefensysTokens.textSecondaryOf(context),
                ),
              ),
            )
          else
            for (final member in members)
              _MemberRow(
                member: member,
                showReviewStatus: showReviewStatus,
                onTap: showReviewStatus ? onOpenPeerEval : null,
              ),
        ],
      ),
    );
  }
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({
    required this.member,
    required this.showReviewStatus,
    this.onTap,
  });

  final TeamMemberEntry member;
  final bool showReviewStatus;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final maroon = DefensysTokens.maroonOf(context);
    final secondary = DefensysTokens.textSecondaryOf(context);

    Widget subtitle;
    if (showReviewStatus) {
      final doneLabel = member.isCurrent ? 'Self-evaluated' : 'Reviewed';
      final pendingLabel =
          member.isCurrent ? 'Self-evaluation pending' : 'Review pending';
      subtitle = member.isEvaluated
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.check_rounded,
                  size: 14,
                  color: DefensysTokens.successTextOf(context),
                ),
                const SizedBox(width: 4),
                Text(
                  doneLabel,
                  style: teamText(
                    context,
                    size: 12.5,
                    weight: FontWeight.w500,
                    color: DefensysTokens.successTextOf(context),
                  ),
                ),
              ],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: DefensysTokens.warning,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  pendingLabel,
                  style: teamText(context, size: 12.5, color: secondary),
                ),
              ],
            );
    } else {
      subtitle = Text(
        member.isLeader ? 'Team leader' : 'Member',
        style: teamText(context, size: 12.5, color: secondary),
      );
    }

    final row = Container(
      constraints: const BoxConstraints(minHeight: 60),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: DefensysTokens.borderOf(context))),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: member.isLeader ? maroon : maroon.withValues(alpha: 0.1),
            child: Text(
              member.initials,
              style: teamText(
                context,
                size: 13,
                weight: FontWeight.w700,
                color: member.isLeader
                    ? Colors.white
                    : DefensysTokens.maroonTextOf(context),
              ),
            ),
          ),
          const SizedBox(width: DefensysTokens.spacingMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      member.name,
                      style: teamText(context, size: 14, weight: FontWeight.w600),
                    ),
                    if (member.isLeader && showReviewStatus)
                      DefensysShadcnScope(
                        child: ShadBadge.outline(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 0),
                          child: Text(
                            'Leader',
                            style: teamText(
                              context,
                              size: 11,
                              weight: FontWeight.w600,
                              color: DefensysTokens.textSecondaryOf(context),
                            ),
                          ),
                        ),
                      ),
                    if (member.isCurrent)
                      TeamPill(
                        label: 'You',
                        foreground: DefensysTokens.maroonTextOf(context),
                        background: maroon.withValues(alpha: 0.1),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                subtitle,
              ],
            ),
          ),
          if (onTap != null)
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: DefensysTokens.textSecondaryOf(context).withValues(alpha: 0.7),
            ),
        ],
      ),
    );

    if (onTap == null) return row;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(onTap: onTap, child: row),
    );
  }
}
