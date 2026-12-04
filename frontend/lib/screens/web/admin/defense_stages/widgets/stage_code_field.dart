import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../../theme/defensys_tokens.dart';
import '../../../../../widgets/shadcn/defensys_shadcn_scope.dart';

/// Mirrors Django's `slugify` closely enough to preview the server's code.
String stageCodeFromName(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9\s_-]'), '')
    .trim()
    .replaceAll(RegExp(r'[-\s]+'), '-')
    .replaceAll(RegExp(r'^[-_]+|[-_]+$'), '');

/// Shows the stage code under the name. An empty code is generated from the
/// name by the server, so most admins never need to edit it.
class StageCodeField extends StatefulWidget {
  const StageCodeField({
    super.key,
    required this.controller,
    required this.stageName,
    this.editable = true,
    this.onChanged,
  });

  final TextEditingController controller;
  final String stageName;
  final bool editable;
  final VoidCallback? onChanged;

  @override
  State<StageCodeField> createState() => _StageCodeFieldState();
}

class _StageCodeFieldState extends State<StageCodeField> {
  bool _editing = false;

  @override
  Widget build(BuildContext context) {
    final secondary = DefensysTokens.textSecondaryOf(context);
    final custom = widget.controller.text.trim();
    final generated = stageCodeFromName(widget.stageName);
    final shown = custom.isNotEmpty ? custom : generated;

    if (_editing && widget.editable) {
      return DefensysShadcnScope(
        child: Row(
          children: [
            Expanded(
              child: ShadInput(
                key: const ValueKey('stage-code-input'),
                controller: widget.controller,
                autofocus: true,
                placeholder: Text(generated.isEmpty ? 'stage-code' : generated),
                leading: Icon(LucideIcons.hash, size: 14, color: secondary),
                style: DefensysTokens.tableCell.copyWith(
                  fontFamily: DefensysTokens.fontFamilyInter,
                  color: DefensysTokens.textPrimaryOf(context),
                ),
                onChanged: (_) {
                  setState(() {});
                  widget.onChanged?.call();
                },
                onSubmitted: (_) => setState(() => _editing = false),
              ),
            ),
            const SizedBox(width: 8),
            ShadButton.ghost(
              key: const ValueKey('stage-code-done'),
              size: ShadButtonSize.sm,
              onPressed: () => setState(() => _editing = false),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    }

    return DefensysShadcnScope(
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        runSpacing: 4,
        children: [
          Text(
            'Code:',
            style: DefensysTokens.caption.copyWith(color: secondary),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: DefensysTokens.surfaceHigherOf(context),
              borderRadius: BorderRadius.circular(DefensysTokens.radiusSm),
            ),
            child: Text(
              shown.isEmpty ? 'generated from name' : shown,
              key: const ValueKey('stage-code-preview'),
              style: DefensysTokens.caption.copyWith(
                color: shown.isEmpty
                    ? secondary
                    : DefensysTokens.textPrimaryOf(context),
                fontStyle: shown.isEmpty ? FontStyle.italic : null,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (widget.editable)
            ShadButton.link(
              key: const ValueKey('stage-code-edit'),
              size: ShadButtonSize.sm,
              padding: EdgeInsets.zero,
              height: 20,
              foregroundColor: DefensysTokens.maroonTextOf(context),
              hoverForegroundColor: DefensysTokens.maroonTextOf(context),
              onPressed: () => setState(() => _editing = true),
              child: Text(
                'Edit',
                style: DefensysTokens.caption.copyWith(
                  color: DefensysTokens.maroonTextOf(context),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
