import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../../theme/defensys_tokens.dart';
import '../../../../../widgets/shadcn/defensys_shadcn_scope.dart';

/// Footer publish switch shown beside the final save action. The saved status
/// itself is shown by [StagePublicationBadge] in the header.
class StagePublicationSettings extends StatelessWidget {
  const StagePublicationSettings({
    super.key,
    required this.published,
    required this.onChanged,
    this.currentlyPublished = false,
    this.enabled = true,
    this.lockReason,
    this.isNew = false,
  });

  final bool published, currentlyPublished, enabled;
  final ValueChanged<bool> onChanged;
  final String? lockReason;
  final bool isNew;

  String get label => currentlyPublished
      ? (published ? 'Published' : 'Return to draft')
      : 'Publish on save';

  @override
  Widget build(BuildContext context) {
    final secondary = DefensysTokens.textSecondaryOf(context);
    return DefensysShadcnScope(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (lockReason != null) ...[
            Icon(LucideIcons.lock, size: 14, color: secondary),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Text(
                lockReason!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: DefensysTokens.caption.copyWith(color: secondary),
              ),
            ),
            const SizedBox(width: 12),
          ],
          Text(
            label,
            style: DefensysTokens.tableCell.copyWith(
              color: DefensysTokens.textPrimaryOf(context),
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            label: label,
            child: ShadSwitch(
              key: const ValueKey('stage-publication-switch'),
              value: published,
              enabled: enabled && lockReason == null,
              checkedTrackColor: DefensysTokens.maroonOf(context),
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}
