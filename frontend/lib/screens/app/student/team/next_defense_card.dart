import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../theme/defensys_tokens.dart';
import '../../../../utils/defense_time.dart';
import '../../../../widgets/shadcn/defensys_shadcn_scope.dart';
import 'team_overview_format.dart';
import 'team_section_card.dart';

/// The focal card of the Team tab: the active stage, its date with a
/// countdown, time and room, and where the team sits in the stage pipeline.
class NextDefenseCard extends StatelessWidget {
  const NextDefenseCard({
    super.key,
    required this.activeStageName,
    required this.isCapstone,
    required this.stageOptions,
    this.stages = const [],
    this.schedule,
    this.grades,
    this.onOpenDetails,
    this.now,
  });

  final String activeStageName;
  final bool isCapstone;
  final List<String> stageOptions;
  final List<Map<String, dynamic>> stages;
  final Map<String, dynamic>? schedule;
  final Map<String, dynamic>? grades;
  final VoidCallback? onOpenDetails;

  /// Injectable Manila wall-clock "now" for tests; defaults to the server
  /// anchor (`server_now`) or the device clock, converted to Asia/Manila.
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    if (activeStageName.isEmpty) return _buildEmpty(context);

    // Defense times are Asia/Manila wall-clock regardless of the device zone.
    const manilaOffset = Duration(hours: 8);
    final rawDate =
        schedule?['date']?.toString() ?? schedule?['scheduled_date']?.toString();
    final rawTime =
        schedule?['start_time']?.toString() ??
        schedule?['startTime']?.toString() ??
        schedule?['time']?.toString();
    final scheduledAt = defenseScheduledAt(schedule)?.add(manilaOffset);
    final hasExplicitTime =
        schedule?['scheduled_at'] != null || (rawTime?.trim().isNotEmpty ?? false);
    final date = scheduledAt != null
        ? DateTime(scheduledAt.year, scheduledAt.month, scheduledAt.day)
        : parseScheduleDate(rawDate);
    final time = scheduledAt != null && hasExplicitTime
        ? formatClockTime(
            '${scheduledAt.hour}:${scheduledAt.minute.toString().padLeft(2, '0')}',
          )
        : formatClockTime(rawTime);
    final serverNow = DateTime.tryParse('${schedule?['server_now'] ?? ''}');
    final clock = now ?? (serverNow ?? DateTime.now()).toUtc().add(manilaOffset);
    final room = schedule?['room']?.toString().trim() ?? '';
    final chair =
        schedule?['chair']?.toString() ?? schedule?['panel_chair']?.toString();
    final isPassed = grades != null &&
        (grades!['is_published'] == true || grades!['status'] == 'published') &&
        grades!['result']?.toString().toUpperCase() == 'PASSED';
    final countdown = date == null ? null : countdownLabel(date, clock);

    final eyebrow = isPassed
        ? (isCapstone ? 'Current stage' : 'Current event')
        : (isCapstone ? 'Next defense' : 'Next PIT event');

    Widget? pill;
    if (isPassed) {
      pill = TeamPill(
        label: 'Stage cleared',
        icon: Icons.check_rounded,
        foreground: DefensysTokens.successTextOf(context),
        background: DefensysTokens.successBgOf(context),
      );
    } else if (countdown != null) {
      pill = TeamPill(
        label: countdown,
        foreground: DefensysTokens.maroonTextOf(context),
        background: DefensysTokens.maroonOf(context).withValues(alpha: 0.1),
      );
    } else if (date != null) {
      pill = TeamPill(
        label: 'Results pending',
        foreground: DefensysTokens.textSecondaryOf(context),
        background: DefensysTokens.surfaceHigherOf(context),
      );
    }

    final details = <(IconData, String)>[
      if (date != null && time.isNotEmpty) (Icons.schedule_rounded, time),
      if (date != null) (Icons.place_outlined, room.isNotEmpty ? room : 'Room TBA'),
      if (date != null && chair != null && chair.trim().isNotEmpty)
        (Icons.person_outline_rounded, 'Chair · ${displayPersonName(chair)}'),
    ];

    return TeamSectionCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(DefensysTokens.spacingLg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: _Eyebrow(eyebrow)),
                    ?pill,
                  ],
                ),
                const SizedBox(height: DefensysTokens.spacingLg),
                Row(
                  children: [
                    if (date != null)
                      _DateTile(date: date)
                    else
                      _IconTile(),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            activeStageName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: teamText(
                              context,
                              size: 20,
                              weight: FontWeight.w700,
                              letterSpacing: -0.3,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 6),
                          if (details.isNotEmpty)
                            Wrap(
                              spacing: 14,
                              runSpacing: 4,
                              children: [
                                for (final (icon, label) in details)
                                  _Detail(icon: icon, label: label),
                              ],
                            )
                          else
                            Text(
                              isPassed
                                  ? 'Results published'
                                  : 'Preparation phase · Awaiting schedule assignment',
                              style: teamText(
                                context,
                                size: 13,
                                color: DefensysTokens.textSecondaryOf(context),
                                height: 1.35,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (stageOptions.length >= 2) ...[
                  const SizedBox(height: DefensysTokens.spacingLg),
                  _StageTracker(
                    stageOptions: stageOptions,
                    activeStageName: activeStageName,
                    stages: stages,
                    activeCleared: isPassed,
                  ),
                ],
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: DefensysTokens.borderOf(context)),
          DefensysShadcnScope(
            child: ShadButton.ghost(
              width: double.infinity,
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: DefensysTokens.spacingLg),
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              foregroundColor: DefensysTokens.maroonTextOf(context),
              hoverForegroundColor: DefensysTokens.maroonTextOf(context),
              onPressed: onOpenDetails,
              trailing: Icon(
                Icons.arrow_forward_rounded,
                size: 16,
                color: DefensysTokens.maroonTextOf(context),
              ),
              child: Text(
                isPassed
                    ? 'View results'
                    : (isCapstone ? 'View schedule & panel' : 'View event details'),
                style: teamText(
                  context,
                  size: 14,
                  weight: FontWeight.w600,
                  color: DefensysTokens.maroonTextOf(context),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    return TeamSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Eyebrow(isCapstone ? 'Next defense' : 'Next PIT event'),
          const SizedBox(height: DefensysTokens.spacingMd),
          Text(
            isCapstone ? 'Awaiting stage setup' : 'No PIT events configured yet',
            style: teamText(context, size: 16, weight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            isCapstone
                ? 'Your schedule appears once an administrator adds a stage.'
                : 'Your schedule appears once an administrator adds a PIT event.',
            style: teamText(
              context,
              size: 13,
              color: DefensysTokens.textSecondaryOf(context),
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _Eyebrow extends StatelessWidget {
  const _Eyebrow(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Text(
    label.toUpperCase(),
    style: teamText(
      context,
      size: 12,
      weight: FontWeight.w600,
      letterSpacing: 0.6,
      color: DefensysTokens.textSecondaryOf(context),
    ),
  );
}

class _Detail extends StatelessWidget {
  const _Detail({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final color = DefensysTokens.textSecondaryOf(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 5),
        Text(
          label,
          style: teamText(context, size: 13, weight: FontWeight.w500, color: color),
        ),
      ],
    );
  }
}

class _DateTile extends StatelessWidget {
  const _DateTile({required this.date});
  final DateTime date;

  @override
  Widget build(BuildContext context) {
    final dark = DefensysTokens.isDark(context);
    return Container(
      width: 60,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: dark ? DefensysTokens.surfaceHigherOf(context) : DefensysTokens.surface,
        borderRadius: BorderRadius.circular(DefensysTokens.radiusLg),
        border: Border.all(color: DefensysTokens.borderOf(context)),
      ),
      child: Column(
        children: [
          Container(
            width: double.infinity,
            color: DefensysTokens.maroonOf(context),
            padding: const EdgeInsets.symmetric(vertical: 3),
            alignment: Alignment.center,
            child: Text(
              monthAbbrev(date),
              style: teamText(
                context,
                size: 11,
                weight: FontWeight.w700,
                letterSpacing: 0.8,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${date.day}',
            style: teamText(context, size: 24, weight: FontWeight.w800, height: 1),
          ),
          const SizedBox(height: 2),
          Text(
            weekdayAbbrev(date),
            style: teamText(
              context,
              size: 11,
              weight: FontWeight.w600,
              color: DefensysTokens.textSecondaryOf(context),
            ),
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}

class _IconTile extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Container(
    width: 60,
    height: 60,
    decoration: BoxDecoration(
      color: DefensysTokens.surfaceHigherOf(context),
      borderRadius: BorderRadius.circular(DefensysTokens.radiusLg),
    ),
    child: Icon(
      Icons.event_note_outlined,
      size: 24,
      color: DefensysTokens.textSecondaryOf(context),
    ),
  );
}

enum _StepState { done, current, upcoming }

/// Horizontal pipeline: completed stages in green, the active one in maroon.
/// Falls back to a "Stage X of N" bar when there are too many stages to label.
class _StageTracker extends StatelessWidget {
  const _StageTracker({
    required this.stageOptions,
    required this.activeStageName,
    required this.stages,
    required this.activeCleared,
  });

  final List<String> stageOptions;
  final String activeStageName;
  final List<Map<String, dynamic>> stages;
  final bool activeCleared;

  static String _key(String s) => s.trim().toLowerCase();

  @override
  Widget build(BuildContext context) {
    final activeIndex = stageOptions.indexWhere(
      (s) => _key(s) == _key(activeStageName),
    );
    bool officiallyComplete(String label) => stages.any(
      (s) => _key('${s['stage_label'] ?? ''}') == _key(label) &&
          s['is_officially_complete'] == true,
    );
    final states = [
      for (var i = 0; i < stageOptions.length; i++)
        if (i == activeIndex)
          (activeCleared ? _StepState.done : _StepState.current)
        else if ((activeIndex >= 0 && i < activeIndex) ||
            officiallyComplete(stageOptions[i]))
          _StepState.done
        else
          _StepState.upcoming,
    ];

    final decoration = BoxDecoration(
      color: DefensysTokens.backgroundOf(context),
      borderRadius: BorderRadius.circular(DefensysTokens.radiusMd + 2),
      border: Border.all(color: DefensysTokens.borderOf(context)),
    );

    if (stageOptions.length > 5) {
      final position = activeIndex < 0 ? 0 : activeIndex + 1;
      return Container(
        padding: const EdgeInsets.all(DefensysTokens.spacingMd),
        decoration: decoration,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Stage $position of ${stageOptions.length}',
              style: teamText(
                context,
                size: 12,
                weight: FontWeight.w600,
                color: DefensysTokens.textSecondaryOf(context),
              ),
            ),
            const SizedBox(height: DefensysTokens.spacingSm),
            DefensysShadcnScope(
              child: ShadProgress(
                value: position / stageOptions.length,
                color: DefensysTokens.maroonOf(context),
                minHeight: 6,
              ),
            ),
          ],
        ),
      );
    }

    final success = DefensysTokens.successFillOf(context);
    final maroon = DefensysTokens.maroonOf(context);
    // The segment leading into step i is green only once step i is done.
    Color segment(int i) => i <= 0 || i >= stageOptions.length
        ? Colors.transparent
        : (states[i] == _StepState.done ? success : DefensysTokens.borderOf(context));
    final children = <Widget>[];
    for (var i = 0; i < stageOptions.length; i++) {
      final state = states[i];
      children.add(
        Expanded(
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(child: Container(height: 2, color: segment(i))),
                  Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: switch (state) {
                    _StepState.done => success,
                    _StepState.current => maroon,
                    _StepState.upcoming => DefensysTokens.surfaceOf(context),
                  },
                  border: state == _StepState.upcoming
                      ? Border.all(color: DefensysTokens.borderOf(context), width: 2)
                      : null,
                  boxShadow: state == _StepState.current
                      ? [BoxShadow(color: maroon.withValues(alpha: 0.18), spreadRadius: 4)]
                      : null,
                ),
                child: switch (state) {
                  _StepState.done => const Icon(Icons.check_rounded, size: 13, color: Colors.white),
                  _StepState.current => Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                  ),
                  _StepState.upcoming => null,
                },
                  ),
                  Expanded(child: Container(height: 2, color: segment(i + 1))),
                ],
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text(
                stageOptions[i],
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: teamText(
                  context,
                  size: 12,
                  height: 1.25,
                  weight: state == _StepState.current ? FontWeight.w700 : FontWeight.w500,
                  color: state == _StepState.current
                      ? DefensysTokens.maroonTextOf(context)
                      : DefensysTokens.textSecondaryOf(context),
                ),
              ),
              ),
            ],
          ),
        ),
      );
    }

    return Semantics(
      label: 'Stage ${activeIndex + 1} of ${stageOptions.length}',
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: DefensysTokens.spacingXs,
          vertical: DefensysTokens.spacingMd,
        ),
        decoration: decoration,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }
}
