import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../theme/defensys_tokens.dart';
import '../../../../theme/program_colors.dart';
import '../../../../widgets/program_badge.dart';
import '../../../../widgets/shadcn/defensys_shadcn_scope.dart';
import 'team_overview_format.dart';
import 'team_section_card.dart';

/// Team identity: monogram, name, program badge, full project title and
/// section / term / adviser chips.
class TeamOverviewCard extends StatelessWidget {
  const TeamOverviewCard({
    super.key,
    required this.teamData,
    required this.teamName,
    required this.projectTitle,
    required this.isCapstone,
    required this.yearLevel,
    required this.section,
    required this.semester,
    required this.schoolYear,
    required this.adviserName,
    this.leaderName = '',
    this.needsName = false,
    this.onNameTeam,
    this.conceptProgress,
  });

  final Map? teamData;
  final String teamName;
  final String projectTitle;
  final bool isCapstone;
  final String yearLevel;
  final String section;
  final String semester;
  final String schoolYear;
  final String adviserName;
  final String leaderName;
  final bool needsName;

  /// Shown only to the leader while the team name is still pending.
  final VoidCallback? onNameTeam;

  /// When set, replaces the project title with concept-title progress.
  final String? conceptProgress;

  @override
  Widget build(BuildContext context) {
    final program = ProgramColors.of(context, data: teamData);
    final term = compactTerm(semester, schoolYear);
    final scopeLabel = isCapstone
        ? 'Capstone Project'
        : (yearLevel.isNotEmpty ? '$yearLevel PIT' : 'PIT Project');
    final hasAdviser = adviserName.isNotEmpty &&
        adviserName != 'N/A' &&
        adviserName != 'Unassigned';
    final personChip = isCapstone
        ? 'Adviser · ${hasAdviser ? displayPersonName(adviserName) : 'Unassigned'}'
        : (leaderName.isNotEmpty ? 'Lead · ${displayPersonName(leaderName)}' : '');

    return TeamSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: program.accent.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(DefensysTokens.radiusLg),
                  border: Border.all(
                    color: program.accent.withValues(alpha: 0.18),
                  ),
                ),
                child: Text(
                  teamMonogram(teamName),
                  style: teamText(
                    context,
                    size: 16,
                    weight: FontWeight.w700,
                    color: program.text,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              const SizedBox(width: DefensysTokens.spacingMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            teamName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: teamText(
                              context,
                              size: 18,
                              weight: FontWeight.w700,
                              letterSpacing: -0.3,
                              height: 1.25,
                            ),
                          ),
                        ),
                        if (!needsName) ...[
                          const SizedBox(width: 6),
                          Tooltip(
                            message: 'Official team name finalized',
                            child: Icon(
                              Icons.lock_outline_rounded,
                              size: 14,
                              color: DefensysTokens.textSecondaryOf(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    ProgramBadge(
                      scope: isCapstone ? 'capstone' : 'pit',
                      label: scopeLabel,
                    ),
                  ],
                ),
              ),
              if (onNameTeam != null) ...[
                const SizedBox(width: DefensysTokens.spacingSm),
                DefensysShadcnScope(
                  child: ShadButton.outline(
                    height: DefensysTokens.buttonHeightSm,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    leading: Icon(
                      Icons.edit_outlined,
                      size: 14,
                      color: DefensysTokens.maroonTextOf(context),
                    ),
                    onPressed: onNameTeam,
                    child: Text(
                      'Name team',
                      style: teamText(
                        context,
                        size: 12,
                        weight: FontWeight.w600,
                        color: DefensysTokens.maroonTextOf(context),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          Text(
            conceptProgress ?? projectTitle,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: teamText(
              context,
              size: 14,
              weight: FontWeight.w500,
              height: 1.45,
              color: conceptProgress != null
                  ? DefensysTokens.goldOf(context)
                  : DefensysTokens.textSecondaryOf(context),
            ),
          ),
          const SizedBox(height: DefensysTokens.spacingMd),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (section.isNotEmpty)
                _MetaChip(icon: Icons.school_outlined, label: section),
              if (term.isNotEmpty)
                _MetaChip(icon: Icons.calendar_today_outlined, label: term),
              if (personChip.isNotEmpty)
                _MetaChip(icon: Icons.person_outline_rounded, label: personChip),
            ],
          ),
        ],
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final color = DefensysTokens.textSecondaryOf(context);
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceHigherOf(context),
        borderRadius: BorderRadius.circular(DefensysTokens.radiusPill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: teamText(
                context,
                size: 12,
                weight: FontWeight.w500,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
