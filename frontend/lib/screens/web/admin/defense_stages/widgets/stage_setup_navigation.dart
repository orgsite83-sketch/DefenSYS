import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../../theme/defensys_tokens.dart';
import '../../../../../widgets/shadcn/defensys_shadcn_scope.dart';
import 'stage_setup_validation.dart';

/// Shared destinations survive rebuilds while a requirement is expanded.
class StageSetupTargets {
  final _keys = <String, GlobalKey<_StageSetupTargetState>>{};

  Widget field(String target, Widget child, {String? error}) =>
      _StageSetupTarget(
        key: _keys.putIfAbsent(
          target,
          () => GlobalKey<_StageSetupTargetState>(),
        ),
        error: error,
        child: child,
      );

  void reveal(String target) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keys[target]?.currentState?.reveal();
    });
  }
}

class _StageSetupTarget extends StatefulWidget {
  const _StageSetupTarget({super.key, required this.child, this.error});
  final Widget child;
  final String? error;

  @override
  State<_StageSetupTarget> createState() => _StageSetupTargetState();
}

class _StageSetupTargetState extends State<_StageSetupTarget> {
  final _focus = FocusNode(skipTraversal: true);

  void reveal() {
    if (!mounted) return;
    EditableText? input;
    FocusNode? action;
    BuildContext destination = context;
    void visit(Element element) {
      final widget = element.widget;
      if (widget is EditableText &&
          !widget.readOnly &&
          widget.focusNode.canRequestFocus &&
          input == null) {
        input = widget;
        destination = element;
      }
      if (widget is Focus &&
          widget.focusNode != _focus &&
          widget.focusNode?.canRequestFocus == true &&
          action == null) {
        action = widget.focusNode;
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    (input?.focusNode ?? action ?? _focus).requestFocus();
    Scrollable.ensureVisible(
      destination,
      alignment: .2,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 200),
    );
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focus,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: widget.error == null
              ? null
              : BoxDecoration(
                  border: Border.all(
                    color: DefensysTokens.isDark(context)
                        ? DefensysTokens.danger
                        : DefensysTokens.dangerText,
                  ),
                  borderRadius: BorderRadius.circular(DefensysTokens.radiusMd),
                ),
          child: widget.child,
        ),
        if (widget.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Semantics(
              liveRegion: true,
              child: Text(
                widget.error!,
                style: DefensysTokens.caption.copyWith(
                  color: DefensysTokens.isDark(context)
                      ? DefensysTokens.danger
                      : DefensysTokens.dangerText,
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

const stageSetupStepLabels = [
  'Stage details',
  'Grading & rubrics',
  'Deliverables',
];

String _issueCount(int count) => '$count ${count == 1 ? 'issue' : 'issues'}';

/// Issues are shown only for steps the admin has tried to leave or save, so a
/// blank form does not open with warnings.
class StageSetupSteps extends StatelessWidget {
  const StageSetupSteps({
    super.key,
    required this.activeTab,
    required this.review,
    required this.onSelected,
    required this.startedSteps,
    this.flaggedSteps = const {},
    this.enabled = true,
  });
  final int activeTab;
  final StageSetupValidation review;
  final ValueChanged<int> onSelected;
  final Set<int> startedSteps;
  final Set<int> flaggedSteps;
  final bool enabled;

  @override
  Widget build(BuildContext context) => DefensysShadcnScope(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 520;
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < 3; i++) ...[
                if (i > 0)
                  Container(
                    width: narrow ? 8 : 24,
                    height: 1,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    alignment: Alignment.center,
                    child: narrow
                        ? null
                        : Container(
                            height: 1,
                            color: DefensysTokens.borderOf(context),
                          ),
                  ),
                Expanded(child: _step(context, i, narrow)),
              ],
            ],
          ),
        );
      },
    ),
  );

  Widget _step(BuildContext context, int i, bool narrow) {
    final active = i == activeTab;
    final complete = review.stepComplete(i);
    final issues = flaggedSteps.contains(i) ? review.issues[i].length : 0;
    final status = complete
        ? 'Ready'
        : issues > 0
        ? _issueCount(issues)
        : startedSteps.contains(i)
        ? 'In progress'
        : 'Not started';
    final danger = DefensysTokens.isDark(context)
        ? DefensysTokens.danger
        : DefensysTokens.dangerText;
    final maroonText = DefensysTokens.maroonTextOf(context);
    final secondary = DefensysTokens.textSecondaryOf(context);

    final Widget marker;
    if (active) {
      marker = _circle(
        context,
        fill: DefensysTokens.maroonOf(context),
        child: Text(
          '${i + 1}',
          style: DefensysTokens.caption.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    } else if (issues > 0) {
      marker = _circle(
        context,
        fill: DefensysTokens.isDark(context)
            ? danger.withValues(alpha: 0.16)
            : DefensysTokens.dangerBg,
        border: DefensysTokens.isDark(context)
            ? danger
            : DefensysTokens.dangerBorder,
        child: Icon(LucideIcons.circleAlert, size: 14, color: danger),
      );
    } else if (complete) {
      marker = _circle(
        context,
        fill: DefensysTokens.surfaceHigherOf(context),
        border: DefensysTokens.borderOf(context),
        child: Icon(
          LucideIcons.check,
          size: 14,
          color: DefensysTokens.textPrimaryOf(context),
        ),
      );
    } else {
      marker = _circle(
        context,
        fill: DefensysTokens.surfaceOf(context),
        border: DefensysTokens.borderOf(context),
        child: Text(
          '${i + 1}',
          style: DefensysTokens.caption.copyWith(
            color: secondary,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    return Semantics(
      selected: active,
      button: true,
      label: '${stageSetupStepLabels[i]}, $status',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active
                  ? DefensysTokens.maroonOf(context)
                  : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: ShadButton.ghost(
          key: ValueKey('stage-setup-step-$i'),
          enabled: enabled,
          height: 0,
          expands: true,
          padding: EdgeInsets.symmetric(
            horizontal: narrow ? 2 : 6,
            vertical: narrow ? 10 : 12,
          ),
          mainAxisAlignment: MainAxisAlignment.start,
          onPressed: () => onSelected(i),
          child: Row(
            children: [
              if (!narrow) ...[marker, const SizedBox(width: 10)],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      narrow
                          ? '${i + 1}. ${stageSetupStepLabels[i]}'
                          : stageSetupStepLabels[i],
                      textAlign: TextAlign.left,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style:
                          (narrow
                                  ? DefensysTokens.caption
                                  : DefensysTokens.tableCell)
                              .copyWith(
                                fontWeight: active
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: active
                                    ? maroonText
                                    : DefensysTokens.textPrimaryOf(context),
                              ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status,
                      key: ValueKey('stage-setup-step-status-$i'),
                      textAlign: TextAlign.left,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DefensysTokens.caption.copyWith(
                        color: issues > 0 ? danger : secondary,
                        fontWeight: issues > 0
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _circle(
    BuildContext context, {
    required Color fill,
    Color? border,
    required Widget child,
  }) => Container(
    width: 26,
    height: 26,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: fill,
      shape: BoxShape.circle,
      border: border == null ? null : Border.all(color: border),
    ),
    child: child,
  );
}

/// Footer link to the first flagged issue. Hidden until a step is flagged.
class StageSetupIssueAction extends StatelessWidget {
  const StageSetupIssueAction({
    super.key,
    required this.review,
    required this.onReview,
    this.flaggedSteps = const {},
    this.enabled = true,
    this.readOnly = false,
  });
  final StageSetupValidation review;
  final ValueChanged<StageSetupIssue> onReview;
  final Set<int> flaggedSteps;
  final bool enabled, readOnly;

  @override
  Widget build(BuildContext context) {
    final flagged = review.details
        .where((issue) => flaggedSteps.contains(issue.step))
        .toList();
    if (readOnly || flagged.isEmpty) return const SizedBox.shrink();
    final danger = DefensysTokens.isDark(context)
        ? DefensysTokens.danger
        : DefensysTokens.dangerText;
    return DefensysShadcnScope(
      child: ShadButton.link(
        key: const ValueKey('stage-setup-review-issues'),
        size: ShadButtonSize.sm,
        enabled: enabled,
        foregroundColor: danger,
        hoverForegroundColor: danger,
        leading: Icon(LucideIcons.circleAlert, size: 14, color: danger),
        onPressed: () => onReview(flagged.first),
        child: Text(
          'Review ${_issueCount(flagged.length)}',
          style: DefensysTokens.tableCell.copyWith(
            color: danger,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class StageSetupInformation extends StatelessWidget {
  const StageSetupInformation({
    super.key,
    required this.child,
    this.title = 'Description (optional)',
  });
  final Widget child;
  final String title;

  @override
  Widget build(BuildContext context) => DefensysShadcnScope(
    child: ShadAccordion<String>(
      children: [
        ShadAccordionItem(
          value: 'information',
          title: Text(
            title,
            style: DefensysTokens.tableCell.copyWith(
              color: DefensysTokens.textSecondaryOf(context),
              fontWeight: FontWeight.w600,
            ),
          ),
          underlineTitleOnHover: false,
          separator: const SizedBox.shrink(),
          child: child,
        ),
      ],
    ),
  );
}

/// Groups the stage's optional requirements into one bordered list.
class StageRequirementsGroup extends StatelessWidget {
  const StageRequirementsGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    decoration: BoxDecoration(
      color: DefensysTokens.surfaceOf(context),
      borderRadius: BorderRadius.circular(DefensysTokens.radiusLg),
      border: Border.all(color: DefensysTokens.borderOf(context)),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0)
            Divider(height: 1, color: DefensysTokens.borderOf(context)),
          children[i],
        ],
      ],
    ),
  );
}

/// Small status chip beside the stage title.
class StagePublicationBadge extends StatelessWidget {
  const StagePublicationBadge({super.key, required this.published});
  final bool published;

  @override
  Widget build(BuildContext context) {
    final dark = DefensysTokens.isDark(context);
    final fg = published
        ? (dark ? DefensysTokens.success : DefensysTokens.successText)
        : DefensysTokens.textSecondaryOf(context);
    final bg = published
        ? (dark
              ? DefensysTokens.success.withValues(alpha: 0.14)
              : DefensysTokens.successBg)
        : DefensysTokens.surfaceHigherOf(context);
    final border = published
        ? (dark
              ? DefensysTokens.success.withValues(alpha: 0.4)
              : DefensysTokens.successBorder)
        : DefensysTokens.borderOf(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(DefensysTokens.radiusPill),
        border: Border.all(color: border),
      ),
      child: Text(
        published ? 'Published' : 'Draft',
        key: const ValueKey('stage-saved-publication-status'),
        style: DefensysTokens.caption.copyWith(
          color: fg,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
