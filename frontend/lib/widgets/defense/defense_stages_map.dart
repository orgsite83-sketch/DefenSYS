import 'package:flutter/material.dart';
import '../../theme/defensys_tokens.dart';
import '../../services/capstone_deliverables_provider.dart';

/// The existing stage map, shared by the student defense and integration views.
class DefenseStagesMap extends StatelessWidget {
  const DefenseStagesMap({
    super.key,
    required this.stageOptions,
    required this.activeStageName,
    required this.selectedStageName,
    required this.stagesList,
    this.grades,
    this.isCapstone = true,
    required this.onStageSelected,
    this.title,
    this.inferEarlierComplete = true,
  });
  final List<String> stageOptions;
  final String activeStageName, selectedStageName;
  final List<Map<String, dynamic>> stagesList;
  final Map<String, dynamic>? grades;
  final bool isCapstone;
  final ValueChanged<String> onStageSelected;
  final String? title;
  final bool inferEarlierComplete;
  @override
  Widget build(BuildContext context) {
    if (stageOptions.isEmpty) return const SizedBox.shrink();
    final activeStageIdx = stageOptions.indexWhere(
      (s) => s.trim().toLowerCase() == activeStageName.trim().toLowerCase(),
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceOf(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: DefensysTokens.borderOf(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    (title ?? (isCapstone ? 'Capstone journey' : 'Milestones'))
                        .toUpperCase(),
                    style: TextStyle(
                      fontFamily: DefensysTokens.fontFamilyInter,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                      color: DefensysTokens.textSecondaryOf(context),
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Stage ${activeStageIdx >= 0 ? activeStageIdx + 1 : 1} of ${stageOptions.length}',
                style: TextStyle(
                  fontFamily: DefensysTokens.fontFamilyInter,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: DefensysTokens.textSecondaryOf(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Horizontal Progress Track
          LayoutBuilder(
            builder: (context, constraints) {
              final stepCount = stageOptions.length;

              final track = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: List.generate(stepCount * 2 - 1, (index) {
                  // Even index: Milestone Node
                  if (index % 2 == 0) {
                    final stageIdx = index ~/ 2;
                    final stageLabel = stageOptions[stageIdx];
                    final normStage = stageLabel.trim().toLowerCase();
                    final normSelected = selectedStageName.trim().toLowerCase();
                    final isSelected = normStage == normSelected;

                    final stageInfo = stagesList.firstWhere(
                      (s) =>
                          s['stage_label']?.toString().trim().toLowerCase() ==
                          normStage,
                      orElse: () => <String, dynamic>{},
                    );

                    final isCleared =
                        stageInfo['is_officially_complete'] == true ||
                        stageInfo['stage_status_detail']?.toString() ==
                            'passed' ||
                        stageInfo['stage_progress_status']?.toString() ==
                            'passed' ||
                        (inferEarlierComplete &&
                            stageIdx < activeStageIdx &&
                            activeStageIdx != -1);

                    final isActive =
                        (stageIdx == activeStageIdx) ||
                        (!isCleared &&
                            (stageIdx == 0 || stageIdx <= activeStageIdx));

                    final hasPendingPost =
                        StudentTaskBadgeHelper.hasPendingPostDeliverables(
                          stageInfo,
                        );
                    final gradeData =
                        (stageInfo['grade'] as Map<String, dynamic>?) ??
                        (stageInfo['grade'] is Map
                            ? Map<String, dynamic>.from(
                                stageInfo['grade'] as Map,
                              )
                            : null);
                    final verdict =
                        gradeData?['verdict']?.toString() ??
                        stageInfo['verdict']?.toString();

                    final isForRedefense = verdict == 'for_redefense';
                    final isRevisionsDue =
                        isCleared &&
                        hasPendingPost &&
                        verdict == 'approved_with_revisions';
                    final isRequirementsDue =
                        isCleared &&
                        hasPendingPost &&
                        !isRevisionsDue &&
                        !isForRedefense;
                    final isStagePassed =
                        isCleared && !hasPendingPost && !isForRedefense;

                    String statusLabel;
                    Color statusColor;
                    IconData? statusIcon;
                    if (isForRedefense) {
                      statusLabel = 'For Re-defense';
                      statusColor = const Color(0xFFDC2626);
                      statusIcon = Icons.replay_rounded;
                    } else if (isRevisionsDue) {
                      statusLabel = 'Revisions Due';
                      statusColor = const Color(0xFFD97706);
                      statusIcon = Icons.pending_actions_rounded;
                    } else if (isRequirementsDue) {
                      statusLabel = 'Requirements Due';
                      statusColor = const Color(0xFF2563EB);
                      statusIcon = Icons.assignment_late_rounded;
                    } else if (isStagePassed) {
                      statusLabel = 'Passed';
                      statusColor = DefensysTokens.successTextOf(context);
                      statusIcon = Icons.check_circle_rounded;
                    } else {
                      statusLabel = isActive ? 'Current' : 'Upcoming';
                      statusColor = isActive
                          ? DefensysTokens.maroonTextOf(context)
                          : DefensysTokens.textSecondaryOf(context);
                      statusIcon = null;
                    }

                    Color nodeBg;
                    Color nodeBorder;
                    if (isForRedefense) {
                      nodeBg = const Color(0xFFEF4444);
                      nodeBorder = const Color(0xFFDC2626);
                    } else if (isRevisionsDue) {
                      nodeBg = const Color(0xFFF59E0B);
                      nodeBorder = const Color(0xFFD97706);
                    } else if (isRequirementsDue) {
                      nodeBg = const Color(0xFF3B82F6);
                      nodeBorder = const Color(0xFF2563EB);
                    } else if (isStagePassed) {
                      nodeBg = DefensysTokens.successFillOf(context);
                      nodeBorder = DefensysTokens.successFillOf(context);
                    } else {
                      nodeBg = isActive
                          ? DefensysTokens.maroonOf(context)
                          : DefensysTokens.surfaceHigherOf(context);
                      nodeBorder = isActive
                          ? DefensysTokens.maroonOf(context)
                          : DefensysTokens.borderOf(context);
                    }

                    Widget nodeInner;
                    if (isForRedefense) {
                      nodeInner = const Icon(
                        Icons.replay_rounded,
                        size: 15,
                        color: Colors.white,
                      );
                    } else if (isRevisionsDue) {
                      nodeInner = const Icon(
                        Icons.pending_actions_rounded,
                        size: 15,
                        color: Colors.white,
                      );
                    } else if (isRequirementsDue) {
                      nodeInner = const Icon(
                        Icons.upload_file_rounded,
                        size: 15,
                        color: Colors.white,
                      );
                    } else if (isStagePassed) {
                      nodeInner = const Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: Colors.white,
                      );
                    } else if (isActive) {
                      nodeInner = Text(
                        '${stageIdx + 1}',
                        style: const TextStyle(
                          fontFamily: DefensysTokens.fontFamilyInter,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      );
                    } else {
                      nodeInner = Icon(
                        Icons.lock_outline_rounded,
                        size: 14,
                        color: DefensysTokens.textSecondaryOf(context),
                      );
                    }

                    return Expanded(
                      flex: 3,
                      child: InkWell(
                        onTap: () {
                          onStageSelected(stageLabel);
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 4,
                            horizontal: 2,
                          ),
                          child: Semantics(
                            selected: isSelected,
                            button: true,
                            label: '$stageLabel, $statusLabel',
                            child: ExcludeSemantics(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    width: 30,
                                    height: 30,
                                    decoration: BoxDecoration(
                                      color: nodeBg,
                                      shape: BoxShape.circle,
                                      border:
                                          isActive || isCleared || isSelected
                                          ? null
                                          : Border.all(color: nodeBorder),
                                      boxShadow: isSelected
                                          ? [
                                              BoxShadow(
                                                color: nodeBorder.withValues(
                                                  alpha: 0.18,
                                                ),
                                                spreadRadius: 4,
                                              ),
                                            ]
                                          : null,
                                    ),
                                    child: Center(child: nodeInner),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    stageLabel,
                                    textAlign: TextAlign.center,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontFamily:
                                          DefensysTokens.fontFamilyInter,
                                      fontSize: 12.5,
                                      height: 1.25,
                                      fontWeight: isSelected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: isSelected
                                          ? (isActive && !isCleared
                                                ? DefensysTokens.maroonTextOf(
                                                    context,
                                                  )
                                                : DefensysTokens.textPrimaryOf(
                                                    context,
                                                  ))
                                          : (isActive || isCleared
                                                ? DefensysTokens.textPrimaryOf(
                                                    context,
                                                  )
                                                : DefensysTokens.textSecondaryOf(
                                                    context,
                                                  )),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (statusIcon != null)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            right: 3,
                                          ),
                                          child: Icon(
                                            statusIcon,
                                            size: 11,
                                            color: statusColor,
                                          ),
                                        ),
                                      Flexible(
                                        child: Text(
                                          statusLabel,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontFamily:
                                                DefensysTokens.fontFamilyInter,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                            color: statusColor,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  } else {
                    // Odd index: Connecting track line
                    final stageBeforeIdx = index ~/ 2;
                    final before = stagesList
                        .where(
                          (row) =>
                              row['stage_label'] ==
                              stageOptions[stageBeforeIdx],
                        )
                        .firstOrNull;
                    final isLineCompleted = inferEarlierComplete
                        ? stageBeforeIdx < activeStageIdx
                        : before?['is_officially_complete'] == true ||
                              before?['stage_progress_status'] == 'passed';

                    return Expanded(
                      flex: 1,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 18),
                        child: Container(
                          height: 2,
                          decoration: BoxDecoration(
                            color: isLineCompleted
                                ? DefensysTokens.successFillOf(context)
                                : DefensysTokens.borderOf(context),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    );
                  }
                }),
              );
              final scale = MediaQuery.textScalerOf(context).scale(1);
              final trackWidth =
                  (stepCount * 4 - 1) / 3 * 96 * (scale > 1 ? scale : 1);
              if (constraints.maxWidth < trackWidth) {
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(width: trackWidth, child: track),
                );
              }
              return track;
            },
          ),
        ],
      ),
    );
  }
}
