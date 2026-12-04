import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../models/team_workflow_status.dart';
import '../../theme/defensys_tokens.dart';
import '../../utils/defense_time.dart';
import '../shadcn/defensys_shadcn_scope.dart';
import 'deliverable_file_widgets.dart';
import 'requirement_summary.dart';
import 'workflow_status_style.dart';

/// Where one required file stands, from the student's point of view.
enum RequirementProgress { done, revision, review, missing }

/// The single thing the student should know or do next for a stage.
enum StageNextStepKind {
  missing,
  revision,
  review,
  awaitingEndorsement,
  awaitingSchedule,
  scheduled,
  awaitingPostDefense,
  postDue,
  complete,
}

enum StagePathState { done, current, attention, upcoming }

class StagePathStep {
  const StagePathStep(this.label, this.caption, this.state);
  final String label;
  final String caption;
  final StagePathState state;
}

/// Read-only interpretation of a stage payload. It never changes readiness;
/// it only decides which message and action the student sees first.
class StageNextStep {
  StageNextStep._({
    required this.kind,
    required this.stageLabel,
    required this.isCapstone,
    required this.needsEndorsement,
    required this.endorsed,
    required this.progress,
    required this.path,
    this.focus,
    this.remark = '',
    this.scheduledAt,
    this.room = '',
    this.redefenseAttempt,
  });

  final StageNextStepKind kind;
  final String stageLabel;
  final bool isCapstone;
  final bool needsEndorsement;
  final bool endorsed;

  /// Progress of the files the current phase is waiting on.
  final List<RequirementProgress> progress;
  final List<StagePathStep> path;

  /// The requirement the primary action opens.
  final Map<String, dynamic>? focus;
  final String remark;
  final DateTime? scheduledAt;
  final String room;
  final int? redefenseAttempt;

  int count(RequirementProgress value) =>
      progress.where((item) => item == value).length;
  int get total => progress.length;
  int get done => count(RequirementProgress.done);

  static bool _required(Map<String, dynamic> item) =>
      item['required'] == true && item['is_waived'] != true;

  static RequirementProgress progressOf(
    Map<String, dynamic> item, {
    required bool isCapstone,
  }) {
    if (item['is_waived'] == true) return RequirementProgress.done;
    final submission = item['submission'] as Map?;
    final status = submission?['status']?.toString();
    final summary = RequirementSummary(item);
    if (status == 'accepted' ||
        summary.status == 'Accepted' ||
        summary.status == 'Archived') {
      return RequirementProgress.done;
    }
    final rejected =
        status == 'rejected' ||
        status == 'Needs Revision' ||
        summary.corrections > 0;
    // PIT requirements count once submitted; Capstone waits for acceptance.
    if (!isCapstone &&
        submission != null &&
        !rejected &&
        summary.missing == 0) {
      return RequirementProgress.done;
    }
    if (rejected) return RequirementProgress.revision;
    if (summary.missing > 0 || !hasSubmittedDeliverable(item)) {
      return RequirementProgress.missing;
    }
    return RequirementProgress.review;
  }

  factory StageNextStep.resolve({
    required Map<String, dynamic> stage,
    required String stageLabel,
    required List<Map<String, dynamic>> pre,
    required List<Map<String, dynamic>> post,
    required bool isCapstone,
    required bool noEndorsementNeeded,
    required bool postUnlocked,
  }) {
    final grade = stage['grade'] is Map
        ? Map<String, dynamic>.from(stage['grade'] as Map)
        : const <String, dynamic>{};
    final redefense = grade['verdict']?.toString() == 'for_redefense';
    final defenseDone =
        !redefense &&
        (stage['is_defense_done'] == true ||
            stage['has_done_schedule'] == true ||
            stage['is_officially_complete'] == true ||
            stage['stage_progress_status'] == 'passed' ||
            stage['stage_status_detail'] == 'passed');
    final needsEndorsement = !noEndorsementNeeded;
    final endorsed = stage['endorsed'] == true;

    RequirementProgress progressFor(Map<String, dynamic> item) =>
        progressOf(item, isCapstone: isCapstone);

    Map<String, dynamic>? first(
      List<Map<String, dynamic>> items,
      RequirementProgress value,
    ) => items.where((item) => progressFor(item) == value).firstOrNull;

    final preRequired = pre.where(_required).toList();
    final preProgress = preRequired.map(progressFor).toList();
    final preDone = preProgress.every((p) => p == RequirementProgress.done);
    final revisions = preProgress
        .where((p) => p == RequirementProgress.revision)
        .length;
    final missing = preProgress
        .where((p) => p == RequirementProgress.missing)
        .length;
    final reviewing = preProgress
        .where((p) => p == RequirementProgress.review)
        .length;
    final doneCount = preProgress.length - revisions - missing - reviewing;

    final schedule = stage['schedule'] is Map
        ? Map<String, dynamic>.from(stage['schedule'] as Map)
        : null;
    final scheduledAt = stage['has_active_schedule'] == false
        ? null
        : defenseScheduledAt(schedule);
    final scheduled = !defenseDone && scheduledAt != null;
    final room = schedule?['room']?.toString().trim() ?? '';
    final attempt = redefense
        ? (grade['attempt_count'] as num?)?.toInt()
        : null;

    if (defenseDone) {
      final postRequired = post.where(_required).toList();
      final postProgress = postRequired.map(progressFor).toList();
      final postOpen = postUnlocked && postRequired.isNotEmpty;
      final postComplete =
          postOpen && postProgress.every((p) => p == RequirementProgress.done);
      final kind = !postOpen
          ? (postRequired.isEmpty
                ? StageNextStepKind.complete
                : StageNextStepKind.awaitingPostDefense)
          : postComplete
          ? StageNextStepKind.complete
          : StageNextStepKind.postDue;
      final postRevisions = postProgress
          .where((p) => p == RequirementProgress.revision)
          .length;
      final postLeft = postProgress
          .where((p) => p != RequirementProgress.done)
          .length;
      return StageNextStep._(
        kind: kind,
        stageLabel: stageLabel,
        isCapstone: isCapstone,
        needsEndorsement: needsEndorsement,
        endorsed: endorsed,
        progress: postOpen ? postProgress : const [],
        focus: kind == StageNextStepKind.postDue
            ? first(postRequired, RequirementProgress.revision) ??
                  first(postRequired, RequirementProgress.missing) ??
                  first(postRequired, RequirementProgress.review)
            : null,
        path: [
          const StagePathStep('Files', 'Done', StagePathState.done),
          const StagePathStep('Defense', 'Done', StagePathState.done),
          StagePathStep(
            'After defense',
            switch (kind) {
              StageNextStepKind.complete => 'Complete',
              StageNextStepKind.postDue => '$postLeft due',
              _ => 'Opening soon',
            },
            kind == StageNextStepKind.complete
                ? StagePathState.done
                : postRevisions > 0
                ? StagePathState.attention
                : StagePathState.current,
          ),
        ],
      );
    }

    final StageNextStepKind kind;
    Map<String, dynamic>? focus;
    if (revisions > 0) {
      kind = StageNextStepKind.revision;
      focus = first(preRequired, RequirementProgress.revision);
    } else if (missing > 0) {
      kind = StageNextStepKind.missing;
      focus = first(preRequired, RequirementProgress.missing);
    } else if (reviewing > 0) {
      kind = StageNextStepKind.review;
    } else if (scheduled) {
      kind = StageNextStepKind.scheduled;
    } else if (needsEndorsement && !endorsed) {
      kind = StageNextStepKind.awaitingEndorsement;
    } else {
      kind = StageNextStepKind.awaitingSchedule;
    }

    final focusSubmission = focus?['submission'] as Map?;
    final remark =
        (focusSubmission?['feedback'] ?? focus?['feedback'])
            ?.toString()
            .trim() ??
        '';

    final readyForSchedule = preDone && (endorsed || !needsEndorsement);
    return StageNextStep._(
      kind: kind,
      stageLabel: stageLabel,
      isCapstone: isCapstone,
      needsEndorsement: needsEndorsement,
      endorsed: endorsed,
      progress: preProgress,
      focus: focus,
      remark: kind == StageNextStepKind.revision ? remark : '',
      scheduledAt: scheduledAt,
      room: room,
      redefenseAttempt: attempt,
      path: [
        StagePathStep(
          'Files',
          preDone
              ? (preRequired.isEmpty
                    ? 'None required'
                    : isCapstone
                    ? 'Accepted'
                    : 'Submitted')
              : revisions > 0
              ? '$revisions to revise'
              : missing == 0
              ? 'In review'
              : '$doneCount of ${preRequired.length} done',
          preDone
              ? StagePathState.done
              : revisions > 0
              ? StagePathState.attention
              : StagePathState.current,
        ),
        if (needsEndorsement)
          StagePathStep(
            'Endorsement',
            endorsed
                ? 'Endorsed'
                : preDone
                ? 'With adviser'
                : 'By adviser',
            endorsed
                ? StagePathState.done
                : preDone
                ? StagePathState.current
                : StagePathState.upcoming,
          ),
        StagePathStep(
          'Schedule',
          scheduled
              ? _shortDate(scheduledAt)
              : readyForSchedule
              ? 'Awaiting date'
              : 'By coordinator',
          scheduled
              ? StagePathState.done
              : readyForSchedule
              ? StagePathState.current
              : StagePathState.upcoming,
        ),
      ],
    );
  }

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  static const _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  /// Defense times are institutional (Asia/Manila, UTC+8, no DST).
  static DateTime _manila(DateTime instant) =>
      instant.toUtc().add(const Duration(hours: 8));

  static String _shortDate(DateTime instant) {
    final local = _manila(instant);
    return '${_months[local.month - 1]} ${local.day}';
  }

  String get monthLabel =>
      _months[_manila(scheduledAt!).month - 1].toUpperCase();
  String get dayLabel => '${_manila(scheduledAt!).day}';
  String get weekdayTime {
    final local = _manila(scheduledAt!);
    final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final minute = local.minute.toString().padLeft(2, '0');
    final period = local.hour >= 12 ? 'PM' : 'AM';
    return '${_weekdays[local.weekday - 1]} · $hour:$minute $period';
  }

  String get _fileWord => total == 1 ? 'file' : 'files';
  String get _focusLabel =>
      '${focus?['label'] ?? focus?['name'] ?? 'Deliverable'}';

  String get overline => switch (kind) {
    StageNextStepKind.scheduled => '$stageLabel is scheduled',
    StageNextStepKind.awaitingPostDefense ||
    StageNextStepKind.postDue ||
    StageNextStepKind.complete => 'Post-defense files',
    _ when redefenseAttempt != null =>
      'Re-defense · Attempt #$redefenseAttempt',
    _ => 'Pre-defense files',
  };

  String get headline {
    final missing = count(RequirementProgress.missing);
    final revisions = count(RequirementProgress.revision);
    final left = total - done;
    return switch (kind) {
      StageNextStepKind.missing =>
        missing == 1
            ? '1 file left to upload'
            : '$missing files left to upload',
      StageNextStepKind.revision =>
        revisions == 1
            ? '$_focusLabel needs revision'
            : '$revisions files need revision',
      StageNextStepKind.review => 'Submitted for review',
      StageNextStepKind.awaitingEndorsement =>
        total == 0
            ? 'No files required'
            : isCapstone
            ? 'All files accepted'
            : 'All files submitted',
      StageNextStepKind.awaitingSchedule =>
        endorsed
            ? 'Endorsed for $stageLabel'
            : total == 0
            ? 'No files required'
            : 'Ready for scheduling',
      StageNextStepKind.scheduled => weekdayTime,
      StageNextStepKind.awaitingPostDefense => 'Defense complete',
      StageNextStepKind.postDue =>
        left == 1 ? '1 post-defense file due' : '$left post-defense files due',
      StageNextStepKind.complete => '$stageLabel complete',
    };
  }

  String get body {
    final them = total - done == 1 ? 'it' : 'them';
    return switch (kind) {
      StageNextStepKind.missing =>
        needsEndorsement
            ? 'Upload $them so your adviser can endorse your team.'
            : 'Upload $them so your team can be scheduled.',
      StageNextStepKind.revision =>
        remark.isEmpty
            ? 'Check the remarks, then upload a corrected file.'
            : '',
      StageNextStepKind.review =>
        "Your adviser is reviewing your $_fileWord. You'll be notified once "
            "${total == 1 ? "it's" : "they're"} accepted.",
      StageNextStepKind.awaitingEndorsement =>
        'Next, your adviser endorses your team for $stageLabel.',
      StageNextStepKind.awaitingSchedule =>
        'Waiting for the coordinator to set your defense schedule.',
      StageNextStepKind.scheduled => '',
      StageNextStepKind.awaitingPostDefense =>
        "Post-defense submissions will open here once they're available.",
      StageNextStepKind.postDue => 'Upload $them to complete $stageLabel.',
      StageNextStepKind.complete => 'All required files are in.',
    };
  }

  String get progressCaption {
    final verb = isCapstone || kind == StageNextStepKind.postDue
        ? 'accepted'
        : 'submitted';
    final extras = [
      if (count(RequirementProgress.revision) > 0)
        '${count(RequirementProgress.revision)} to revise',
      if (count(RequirementProgress.review) > 0)
        '${count(RequirementProgress.review)} in review',
    ];
    return ['$done of $total required $_fileWord $verb', ...extras].join(' · ');
  }

  /// Label of the primary action, or null when the student has nothing to do.
  String? get actionLabel => switch (kind) {
    StageNextStepKind.missing => 'Upload $_focusLabel',
    StageNextStepKind.revision => 'Upload revised file',
    StageNextStepKind.postDue => 'Upload $_focusLabel',
    _ => null,
  };
}

/// The card at the top of the Deliverables tab: what happens next.
class StageNextStepCard extends StatelessWidget {
  const StageNextStepCard({
    super.key,
    required this.step,
    this.onOpenRequirement,
    this.onViewDefense,
    this.enabled = true,
    this.minutesReady = false,
  });

  final StageNextStep step;
  final ValueChanged<Map<String, dynamic>>? onOpenRequirement;
  final VoidCallback? onViewDefense;
  final bool enabled;

  /// Signed minutes live in the Defense tab; this only points students there.
  final bool minutesReady;

  ({Color fg, Color bg, Color border, IconData icon}) _tone(
    BuildContext context,
  ) {
    WorkflowStatusStyle style(WorkflowStatusTone tone) =>
        WorkflowStatusStyle.of(context, tone);
    final maroon = (
      fg: DefensysTokens.maroonTextOf(context),
      bg: DefensysTokens.maroonOf(context).withValues(alpha: 0.10),
      border: DefensysTokens.maroonOf(context).withValues(alpha: 0.18),
    );
    switch (step.kind) {
      case StageNextStepKind.missing:
      case StageNextStepKind.postDue:
        return (
          fg: maroon.fg,
          bg: maroon.bg,
          border: maroon.border,
          icon: Icons.file_upload_outlined,
        );
      case StageNextStepKind.revision:
        final s = style(WorkflowStatusTone.attention);
        return (
          fg: s.foreground,
          bg: s.background,
          border: s.border,
          icon: Icons.error_outline_rounded,
        );
      case StageNextStepKind.review:
        final s = style(WorkflowStatusTone.active);
        return (
          fg: s.foreground,
          bg: s.background,
          border: s.border,
          icon: Icons.schedule_rounded,
        );
      case StageNextStepKind.awaitingPostDefense:
        final s = style(WorkflowStatusTone.neutral);
        return (
          fg: s.foreground,
          bg: s.background,
          border: s.border,
          icon: Icons.hourglass_top_rounded,
        );
      case StageNextStepKind.awaitingEndorsement:
      case StageNextStepKind.awaitingSchedule:
      case StageNextStepKind.scheduled:
      case StageNextStepKind.complete:
        final s = style(WorkflowStatusTone.success);
        return (
          fg: s.foreground,
          bg: s.background,
          border: s.border,
          icon: step.kind == StageNextStepKind.awaitingSchedule
              ? Icons.verified_outlined
              : Icons.check_rounded,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tone = _tone(context);
    final secondary = DefensysTokens.textSecondaryOf(context);
    final scheduled = step.kind == StageNextStepKind.scheduled;
    final action = step.actionLabel;
    final focus = step.focus;
    final text = TextStyle(fontFamily: DefensysTokens.fontFamilyInter);

    final leading = scheduled
        ? ExcludeSemantics(
            child: Container(
              constraints: const BoxConstraints(minWidth: 56, minHeight: 60),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: DefensysTokens.maroonOf(context),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    step.monthLabel,
                    style: text.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    step.dayLabel,
                    style: text.copyWith(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          )
        : Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: tone.bg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tone.border),
            ),
            child: Icon(tone.icon, size: 22, color: tone.fg),
          );

    final body = step.body;
    return DefensysShadcnScope(
      maroonActions: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          // Spacing follows the card's own width, not the device.
          final padding = width < 340 ? 16.0 : (width >= 560 ? 24.0 : 20.0);
          final wide = width >= 480;
          return _card(
            context,
            padding: padding,
            wide: wide,
            leading: leading,
            body: body,
            text: text,
            secondary: secondary,
            scheduled: scheduled,
            action: action,
            focus: focus,
          );
        },
      ),
    );
  }

  Widget _card(
    BuildContext context, {
    required double padding,
    required bool wide,
    required Widget leading,
    required String body,
    required TextStyle text,
    required Color secondary,
    required bool scheduled,
    required String? action,
    required Map<String, dynamic>? focus,
  }) {
    final defenseButton = scheduled && onViewDefense != null
        ? ShadButton.outline(
            key: const ValueKey('stage-next-step-defense'),
            height: wide
                ? DefensysTokens.buttonHeightSecondary
                : DefensysTokens.buttonHeightPrimary,
            width: wide ? null : double.infinity,
            onPressed: onViewDefense,
            leading: const Icon(Icons.event_outlined, size: 18),
            child: Flexible(
              child: Text(
                wide ? 'View details' : 'View defense details',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          )
        : null;
    return Container(
      key: const ValueKey('stage-next-step-card'),
      width: double.infinity,
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceOf(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: DefensysTokens.borderOf(context)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(
              alpha: DefensysTokens.isDark(context) ? 0.25 : 0.04,
            ),
            blurRadius: 24,
            offset: const Offset(0, 10),
            spreadRadius: -12,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      step.overline,
                      style: text.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: secondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Semantics(
                      header: true,
                      child: Text(
                        step.headline,
                        style: text.copyWith(
                          fontSize: wide ? 20 : 18,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.2,
                          height: 1.25,
                          color: DefensysTokens.textPrimaryOf(context),
                        ),
                      ),
                    ),
                    if (scheduled && step.room.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(
                            Icons.place_outlined,
                            size: 14,
                            color: secondary,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              step.room,
                              overflow: TextOverflow.ellipsis,
                              style: text.copyWith(
                                fontSize: 13,
                                color: secondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (wide && defenseButton != null) ...[
                const SizedBox(width: 12),
                defenseButton,
              ],
            ],
          ),
          if (step.remark.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              decoration: BoxDecoration(
                color: DefensysTokens.surfaceHigherOf(context),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 13,
                        color: secondary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Remarks',
                        style: text.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: secondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    step.remark,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: text.copyWith(
                      fontSize: 14,
                      height: 1.45,
                      color: DefensysTokens.textPrimaryOf(context),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (body.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              body,
              style: text.copyWith(fontSize: 14, height: 1.5, color: secondary),
            ),
          ],
          if (step.total > 0 && !scheduled) ...[
            const SizedBox(height: 16),
            _ProgressSegments(step: step),
            const SizedBox(height: 8),
            Text(
              step.progressCaption,
              style: text.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: secondary,
              ),
            ),
          ],
          const SizedBox(height: 16),
          Divider(height: 1, color: DefensysTokens.borderOf(context)),
          const SizedBox(height: 14),
          StageStepTracker(steps: step.path),
          if (minutesReady && onViewDefense != null) ...[
            const SizedBox(height: 16),
            _MinutesPointer(onView: onViewDefense!),
          ],
          if (action != null && focus != null && onOpenRequirement != null) ...[
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerLeft,
              child: ShadButton(
                key: const ValueKey('stage-next-step-action'),
                height: DefensysTokens.buttonHeightPrimary,
                width: wide ? null : double.infinity,
                enabled: enabled,
                onPressed: enabled ? () => onOpenRequirement!(focus) : null,
                leading: const Icon(Icons.file_upload_outlined, size: 18),
                child: Flexible(
                  child: Text(
                    action,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ] else if (!wide && defenseButton != null) ...[
            const SizedBox(height: 18),
            defenseButton,
          ],
        ],
      ),
    );
  }
}

class _MinutesPointer extends StatelessWidget {
  const _MinutesPointer({required this.onView});
  final VoidCallback onView;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('stage-next-step-minutes'),
      color: DefensysTokens.surfaceHigherOf(context),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onView,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  Icons.description_outlined,
                  size: 18,
                  color: DefensysTokens.maroonTextOf(context),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Signed minutes are ready',
                    style: TextStyle(
                      fontFamily: DefensysTokens.fontFamilyInter,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: DefensysTokens.textPrimaryOf(context),
                    ),
                  ),
                ),
                Text(
                  'View',
                  style: TextStyle(
                    fontFamily: DefensysTokens.fontFamilyInter,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: DefensysTokens.maroonTextOf(context),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: DefensysTokens.maroonTextOf(context),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProgressSegments extends StatelessWidget {
  const _ProgressSegments({required this.step});
  final StageNextStep step;

  Color _color(BuildContext context, RequirementProgress value) =>
      switch (value) {
        RequirementProgress.done => DefensysTokens.successFillOf(context),
        RequirementProgress.revision => WorkflowStatusStyle.of(
          context,
          WorkflowStatusTone.attention,
        ).foreground,
        RequirementProgress.review => WorkflowStatusStyle.of(
          context,
          WorkflowStatusTone.active,
        ).foreground,
        RequirementProgress.missing => DefensysTokens.surfaceHigherOf(context),
      };

  @override
  Widget build(BuildContext context) {
    // One segment per file while they fit; a proportional bar beyond that.
    final ordered = [
      for (final value in RequirementProgress.values)
        ...step.progress.where((p) => p == value),
    ];
    final segmented = ordered.length <= 8;
    final groups = segmented
        ? [for (final value in ordered) (value, 1)]
        : [
            for (final value in RequirementProgress.values)
              if (step.count(value) > 0) (value, step.count(value)),
          ];
    return Semantics(
      label: step.progressCaption,
      child: ExcludeSemantics(
        child: SizedBox(
          height: 6,
          child: Row(
            children: [
              for (final (index, group) in groups.indexed) ...[
                if (index > 0) SizedBox(width: segmented ? 4 : 0),
                Expanded(
                  flex: group.$2,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 450),
                    curve: Curves.easeOutCubic,
                    builder: (context, t, _) => Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: group.$1 == RequirementProgress.missing
                            ? 1
                            : t,
                        child: Container(
                          decoration: BoxDecoration(
                            color: _color(context, group.$1),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A short horizontal progress path (dot, label, caption per step).
///
/// Steps are centred in equal columns so the row stays balanced at any width;
/// on very narrow layouts or large text it becomes a vertical list.
class StageStepTracker extends StatelessWidget {
  const StageStepTracker({super.key, required this.steps, this.dense = false});
  final List<StagePathStep> steps;

  /// Labels only, sized for list rows where a status line follows.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final secondary = DefensysTokens.textSecondaryOf(context);
    final success = DefensysTokens.successFillOf(context);
    final maroon = DefensysTokens.maroonOf(context);
    final attention = WorkflowStatusStyle.of(
      context,
      WorkflowStatusTone.attention,
    ).foreground;
    final border = DefensysTokens.borderOf(context);
    final text = TextStyle(fontFamily: DefensysTokens.fontFamilyInter);

    Widget dot(StagePathState state) => switch (state) {
      StagePathState.done => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(color: success, shape: BoxShape.circle),
        child: const Icon(Icons.check_rounded, size: 12, color: Colors.white),
      ),
      StagePathState.attention => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(color: attention, shape: BoxShape.circle),
        child: Icon(
          Icons.priority_high_rounded,
          size: 12,
          color: DefensysTokens.surfaceOf(context),
        ),
      ),
      StagePathState.current => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: maroon, width: 2),
          boxShadow: [
            BoxShadow(color: maroon.withValues(alpha: 0.14), spreadRadius: 4),
          ],
        ),
        alignment: Alignment.center,
        child: Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: maroon, shape: BoxShape.circle),
        ),
      ),
      StagePathState.upcoming => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: DefensysTokens.isDark(context)
                ? const Color(0xFF4A4950)
                : const Color(0xFFCBD5E1),
            width: 2,
          ),
        ),
      ),
    };

    Color labelColor(StagePathState state) => switch (state) {
      StagePathState.current => DefensysTokens.maroonTextOf(context),
      StagePathState.attention => attention,
      _ => DefensysTokens.textPrimaryOf(context),
    };
    Color captionColor(StagePathState state) => state == StagePathState.done
        ? DefensysTokens.successTextOf(context)
        : secondary;

    Widget line(bool filled, {bool visible = true}) => Expanded(
      child: Container(
        height: 2,
        decoration: BoxDecoration(
          color: !visible
              ? Colors.transparent
              : filled
              ? success
              : border,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final vertical =
            constraints.maxWidth < (dense ? 66.0 : 90.0) * steps.length ||
            MediaQuery.textScalerOf(context).scale(1) > 1.3;
        if (vertical) {
          return Column(
            children: [
              for (final (index, step) in steps.indexed)
                Semantics(
                  label: '${step.label}: ${step.caption}',
                  child: ExcludeSemantics(
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: index < steps.length - 1 ? 10 : 0,
                      ),
                      child: Row(
                        children: [
                          dot(step.state),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              step.label,
                              style: text.copyWith(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: labelColor(step.state),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              step.caption,
                              textAlign: TextAlign.end,
                              style: text.copyWith(
                                fontSize: 12,
                                color: captionColor(step.state),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, step) in steps.indexed)
              Expanded(
                child: Semantics(
                  label: '${step.label}: ${step.caption}',
                  child: ExcludeSemantics(
                    child: Column(
                      children: [
                        Row(
                          children: [
                            line(
                              index > 0 &&
                                  steps[index - 1].state == StagePathState.done,
                              visible: index > 0,
                            ),
                            dot(step.state),
                            line(
                              step.state == StagePathState.done,
                              visible: index < steps.length - 1,
                            ),
                          ],
                        ),
                        SizedBox(height: dense ? 6 : 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            step.label,
                            textAlign: TextAlign.center,
                            maxLines: dense ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.copyWith(
                              fontSize: dense ? 11 : 12,
                              fontWeight: FontWeight.w600,
                              color: labelColor(step.state),
                            ),
                          ),
                        ),
                        if (!dense) ...[
                          const SizedBox(height: 2),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              step.caption,
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.copyWith(
                                fontSize: 11,
                                color: captionColor(step.state),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One phase of the deliverables timeline ("Before defense", "After defense").
class DeliverablePhase extends StatelessWidget {
  const DeliverablePhase({
    super.key,
    required this.title,
    required this.state,
    required this.number,
    required this.child,
    this.trailing,
    this.locked = false,
    this.connectToNext = false,
  });

  final String title;
  final StagePathState state;
  final int number;
  final Widget child;
  final String? trailing;
  final bool locked;
  final bool connectToNext;

  @override
  Widget build(BuildContext context) {
    final text = TextStyle(fontFamily: DefensysTokens.fontFamilyInter);
    final secondary = DefensysTokens.textSecondaryOf(context);
    final success = WorkflowStatusStyle.of(context, WorkflowStatusTone.success);
    final attention = WorkflowStatusStyle.of(
      context,
      WorkflowStatusTone.attention,
    );
    final Widget marker;
    if (locked) {
      marker = Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: DefensysTokens.surfaceHigherOf(context),
          shape: BoxShape.circle,
          border: Border.all(color: DefensysTokens.borderOf(context)),
        ),
        child: Icon(Icons.lock_outline_rounded, size: 14, color: secondary),
      );
    } else if (state == StagePathState.done) {
      marker = Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: success.background,
          shape: BoxShape.circle,
          border: Border.all(color: success.border),
        ),
        child: Icon(Icons.check_rounded, size: 16, color: success.foreground),
      );
    } else {
      final color = state == StagePathState.attention
          ? attention.foreground
          : DefensysTokens.maroonOf(context);
      marker = Container(
        width: 28,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Text(
          '$number',
          style: text.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: state == StagePathState.attention
                ? DefensysTokens.surfaceOf(context)
                : Colors.white,
          ),
        ),
      );
    }

    final heading = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 28),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                style: text.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: DefensysTokens.textPrimaryOf(context),
                ),
              ),
            ),
          ),
          if (trailing != null)
            Text(
              trailing!,
              style: text.copyWith(fontSize: 12, color: secondary),
            ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        // Very narrow phones: keep the marker beside the title and give the
        // list the full width instead of a timeline gutter.
        if (constraints.maxWidth < 300) {
          return Padding(
            padding: EdgeInsets.only(bottom: connectToNext ? 24 : 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ExcludeSemantics(child: marker),
                    const SizedBox(width: 10),
                    Expanded(child: heading),
                  ],
                ),
                const SizedBox(height: 12),
                child,
              ],
            ),
          );
        }
        return _timeline(context, marker, heading);
      },
    );
  }

  Widget _timeline(BuildContext context, Widget marker, Widget heading) {
    return Stack(
      children: [
        if (connectToNext)
          Positioned(
            left: 13,
            top: 34,
            bottom: 6,
            child: Container(
              width: 2,
              decoration: BoxDecoration(
                color: DefensysTokens.borderOf(context),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        Positioned(left: 0, top: 0, child: ExcludeSemantics(child: marker)),
        Padding(
          padding: EdgeInsets.only(left: 40, bottom: connectToNext ? 24 : 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [heading, const SizedBox(height: 12), child],
          ),
        ),
      ],
    );
  }
}

/// Requirements of one phase rendered as a single grouped list.
class DeliverableGroupedList extends StatelessWidget {
  const DeliverableGroupedList({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: DefensysTokens.surfaceOf(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: DefensysTokens.borderOf(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, child) in children.indexed) ...[
            if (index > 0)
              Divider(height: 1, color: DefensysTokens.borderOf(context)),
            child,
          ],
        ],
      ),
    );
  }
}
