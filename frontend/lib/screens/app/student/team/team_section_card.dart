import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../theme/defensys_tokens.dart';
import '../../../../widgets/shadcn/defensys_shadcn_scope.dart';

/// Shared surface for every section on the student Team tab: one radius,
/// one border, one micro-shadow, theme-aware in light and dark.
class TeamSectionCard extends StatelessWidget {
  const TeamSectionCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(DefensysTokens.spacingLg),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final dark = DefensysTokens.isDark(context);
    return DefensysShadcnScope(
      child: ShadCard(
        width: double.infinity,
        padding: padding,
        radius: BorderRadius.circular(DefensysTokens.radiusLg),
        backgroundColor: DefensysTokens.surfaceOf(context),
        clipBehavior: Clip.antiAlias,
        columnCrossAxisAlignment: CrossAxisAlignment.stretch,
        shadows: [
          BoxShadow(
            color: dark ? const Color(0x33000000) : const Color(0x0A0F172A),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
        child: child,
      ),
    );
  }
}

/// Text style helper that always carries the DefenSYS font token.
TextStyle teamText(
  BuildContext context, {
  double size = 14,
  FontWeight weight = FontWeight.w400,
  Color? color,
  double? height,
  double? letterSpacing,
}) => TextStyle(
  fontFamily: DefensysTokens.fontFamilyInter,
  fontSize: size,
  fontWeight: weight,
  color: color ?? DefensysTokens.textPrimaryOf(context),
  height: height,
  letterSpacing: letterSpacing,
);

/// Small rounded status pill (countdown, "You", "Stage cleared").
class TeamPill extends StatelessWidget {
  const TeamPill({
    super.key,
    required this.label,
    required this.foreground,
    required this.background,
    this.icon,
  });

  final String label;
  final Color foreground;
  final Color background;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return DefensysShadcnScope(
      child: ShadBadge(
        backgroundColor: background,
        hoverBackgroundColor: background,
        foregroundColor: foreground,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 13, color: foreground),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: teamText(
                context,
                size: 12,
                weight: FontWeight.w600,
                color: foreground,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
