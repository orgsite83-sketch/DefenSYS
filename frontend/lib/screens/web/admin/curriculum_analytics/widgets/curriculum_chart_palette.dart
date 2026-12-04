import 'package:flutter/material.dart';
import '../../../../../theme/defensys_tokens.dart';

/// Chart marks use the portal's maroon family; controls retain the shared shadcn theme.
abstract final class CurriculumChartPalette {
  /// Six categorical slots for project groups, brand-led (brick, gold) and
  /// validated with the dataviz palette checker (CVD and contrast) on the
  /// light surface and on DefensysTokens.mistSurface (2026-12-04). Assign by a
  /// stable slot, never by rank within one year; a 7th group folds into Other.
  static const categorySlots = 6;
  static const _lightSeries = [
    Color(0xFFC0392B),
    Color(0xFF257DE0),
    Color(0xFFD97706),
    Color(0xFF00A888),
    Color(0xFF6A4CE2),
    Color(0xFF008A17),
  ];
  static const _darkSeries = [
    Color(0xFFE05A4C),
    Color(0xFF338CED),
    Color(0xFFD97706),
    Color(0xFF00A888),
    Color(0xFF9887EF),
    Color(0xFF0AAC23),
  ];
  static Color series(BuildContext context, int slot) =>
      (DefensysTokens.isDark(context) ? _darkSeries : _lightSeries)[slot %
          categorySlots];
  static Color other(BuildContext context) => DefensysTokens.isDark(context)
      ? const Color(0xFF64748B)
      : const Color(0xFF94A3B8);
  static Color unresolved(BuildContext context) =>
      DefensysTokens.isDark(context)
      ? const Color(0xFF4B5563)
      : const Color(0xFFCBD5E1);
  static bool isUnresolved(String label) =>
      label.startsWith('Unresolved') || label == 'Unclassified';

  static Color primary(BuildContext context) => DefensysTokens.isDark(context)
      ? const Color(0xFFD4776D)
      : DefensysTokens.maroon;
  static Color secondary(BuildContext context) => DefensysTokens.isDark(context)
      ? const Color(0xFFE2B2AC)
      : const Color(0xFFBE8079);
  static Color neutral(BuildContext context) => DefensysTokens.isDark(context)
      ? const Color(0xFFA3AFBF)
      : const Color(0xFF94A3B8);
  static Color evaluator(BuildContext context, String role) => switch (role) {
    'peer' => secondary(context),
    'adviser' => neutral(context),
    _ => primary(context),
  };
  static Color slice(BuildContext context, int index) => switch (index) {
    0 => primary(context),
    1 => secondary(context),
    _ => neutral(context),
  };
  static Color category(BuildContext context, String label) {
    if (label.startsWith('Unresolved') || label == 'Unclassified') {
      return neutral(context);
    }
    // Stable identity across years and rank changes, using the existing palette.
    var hash = 0;
    for (final rune in label.runes) {
      hash = (hash * 31 + rune) & 0x7fffffff;
    }
    return switch (hash % 5) {
      0 => primary(context),
      1 => secondary(context),
      2 => neutral(context),
      3 => Color.lerp(primary(context), neutral(context), .45)!,
      _ => Color.lerp(secondary(context), neutral(context), .6)!,
    };
  }
}
