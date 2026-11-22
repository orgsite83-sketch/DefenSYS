import 'package:flutter/material.dart';

import 'concept_review_section.dart';

/// Adds a state cue while keeping the tab label in its normal color.
class WorkflowTabLabel extends StatelessWidget {
  const WorkflowTabLabel({
    super.key,
    required this.label,
    this.state,
    this.statusLabel,
  });

  final String label;
  final String? state;
  final String? statusLabel;

  @override
  Widget build(BuildContext context) {
    if (state == null) return Text(label);
    return Tooltip(
      message: statusLabel ?? label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            state == 'missing'
                ? Icons.upload_file_outlined
                : TitleReviewStatus.iconFor(state),
            size: 14,
            color: TitleReviewStatus.colorFor(context, state),
          ),
          const SizedBox(width: 6),
          Text(label),
        ],
      ),
    );
  }
}
