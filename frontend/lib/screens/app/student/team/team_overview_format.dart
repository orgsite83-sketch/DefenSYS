/// Pure display helpers for the student Team tab.
///
/// Kept free of Flutter imports so they can be unit tested directly.
library;

const _months = [
  'JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN',
  'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC',
];
const _weekdays = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
const _romanSuffixes = {'II', 'III', 'IV', 'V'};

String monthAbbrev(DateTime date) => _months[date.month - 1];
String weekdayAbbrev(DateTime date) => _weekdays[date.weekday - 1];

/// Converts ALL-CAPS registrar names ("JAZH TENE D ORALE") into readable
/// title case ("Jazh Tene D. Orale"). Names that already contain lowercase
/// letters are returned untouched so intentional casing is preserved.
String displayPersonName(String raw) {
  final name = raw.trim();
  if (name.isEmpty || name != name.toUpperCase() || !name.contains(RegExp(r'[A-Z]'))) {
    return name;
  }
  return name
      .split(RegExp(r'\s+'))
      .map((token) {
        if (_romanSuffixes.contains(token)) return token;
        final bare = token.replaceAll('.', '');
        if (bare.length == 1) return '$bare.';
        return token.replaceAllMapped(
          RegExp(r"([A-Za-zÀ-ÿÑñ])([A-Za-zÀ-ÿÑñ]*)"),
          (m) => '${m[1]!.toUpperCase()}${m[2]!.toLowerCase()}',
        );
      })
      .join(' ');
}

/// Two-letter initials for avatars.
String personInitials(String name) {
  final parts = name
      .split(RegExp(r'\s+'))
      .map((p) => p.replaceAll('.', ''))
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return 'S';
  if (parts.length == 1) return parts.first[0].toUpperCase();
  return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
}

/// Team monogram: "Team FreshStartEvents" → "FS", "Site Avengers" → "SA".
String teamMonogram(String name) {
  final clean = name.replaceFirst(RegExp(r'^Team\s+', caseSensitive: false), '').trim();
  if (clean.isEmpty) return 'TM';
  final parts = clean.split(RegExp(r'[\s\-_]+')).where((p) => p.isNotEmpty).toList();
  if (parts.length >= 2) return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  final capitals = RegExp(r'[A-Z]').allMatches(clean).map((m) => m.group(0)!).toList();
  if (capitals.length >= 2) return '${capitals[0]}${capitals[1]}';
  return clean.substring(0, clean.length >= 2 ? 2 : 1).toUpperCase();
}

/// "16:00:00" / "16:00" → "4:00 PM". Values that already carry AM/PM or that
/// cannot be parsed are returned unchanged.
String formatClockTime(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return '';
  final match = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?$').firstMatch(value);
  if (match == null) return value;
  final hour = int.parse(match[1]!);
  if (hour > 23) return value;
  final period = hour < 12 ? 'AM' : 'PM';
  final h12 = hour % 12 == 0 ? 12 : hour % 12;
  return '$h12:${match[2]} $period';
}

/// Parses "YYYY-MM-DD" (optionally followed by a time) or "MM/DD/YYYY" into a
/// date-only [DateTime]. Returns null for anything else.
DateTime? parseScheduleDate(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return null;
  final iso = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(value);
  final us = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})').firstMatch(value);
  int? y, m, d;
  if (iso != null) {
    y = int.parse(iso[1]!);
    m = int.parse(iso[2]!);
    d = int.parse(iso[3]!);
  } else if (us != null) {
    m = int.parse(us[1]!);
    d = int.parse(us[2]!);
    y = int.parse(us[3]!);
  }
  if (y == null || m == null || d == null || m < 1 || m > 12 || d < 1 || d > 31) {
    return null;
  }
  return DateTime(y, m, d);
}

/// "Today", "Tomorrow", "In N days"; null once the date has passed.
String? countdownLabel(DateTime date, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(date.year, date.month, date.day);
  final days = target.difference(today).inDays;
  if (days < 0) return null;
  if (days == 0) return 'Today';
  if (days == 1) return 'Tomorrow';
  return 'In $days days';
}

/// "1st Semester" + "2026-2027" → "1st Sem · AY 26–27".
String compactTerm(String semester, String schoolYear) {
  final sem = semester
      .replaceAll('1st Semester', '1st Sem')
      .replaceAll('2nd Semester', '2nd Sem')
      .replaceAll('Summer Semester', 'Summer')
      .trim();
  final year = schoolYear.contains('-') && schoolYear.length >= 9
      ? schoolYear
            .split('-')
            .map((y) => y.trim().length == 4 ? y.trim().substring(2) : y.trim())
            .join('–')
      : schoolYear.trim();
  if (sem.isNotEmpty && year.isNotEmpty) return '$sem · AY $year';
  if (year.isNotEmpty) return 'AY $year';
  return sem;
}
