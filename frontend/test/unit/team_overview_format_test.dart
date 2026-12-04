import 'package:defensys/screens/app/student/team/team_overview_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('displayPersonName', () {
    test('title-cases registrar ALL-CAPS names and dots initials', () {
      expect(displayPersonName('JAZH TENE D ORALE'), 'Jazh Tene D. Orale');
      expect(displayPersonName('ALYSSA MAE C. RODRIGUEZ'), 'Alyssa Mae C. Rodriguez');
      expect(displayPersonName('HANES ONGOS'), 'Hanes Ongos');
    });

    test('handles hyphens, apostrophes, Ñ and roman suffixes', () {
      expect(displayPersonName('ANA SANTA-MARIA'), 'Ana Santa-Maria');
      expect(displayPersonName("JOHN O'NEIL"), "John O'Neil");
      expect(displayPersonName('JOSE PEÑA III'), 'Jose Peña III');
    });

    test('leaves names that already have intentional casing alone', () {
      expect(displayPersonName('Maria dela Cruz'), 'Maria dela Cruz');
      expect(displayPersonName('  Carlos Reyes '), 'Carlos Reyes');
      expect(displayPersonName(''), '');
    });
  });

  test('personInitials uses first and last names', () {
    expect(personInitials('Jazh Tene D. Orale'), 'JO');
    expect(personInitials('Student'), 'S');
    expect(personInitials(''), 'S');
  });

  test('teamMonogram strips the Team prefix and reads camel case', () {
    expect(teamMonogram('Site Avengers'), 'SA');
    expect(teamMonogram('Team FreshStartEvents'), 'FS');
    expect(teamMonogram(''), 'TM');
  });

  test('formatClockTime converts 24-hour values to 12-hour', () {
    expect(formatClockTime('16:00:00'), '4:00 PM');
    expect(formatClockTime('09:05'), '9:05 AM');
    expect(formatClockTime('00:30:00'), '12:30 AM');
    expect(formatClockTime('12:00:00'), '12:00 PM');
    expect(formatClockTime('10:00 AM'), '10:00 AM');
    expect(formatClockTime('25:00'), '25:00');
    expect(formatClockTime(null), '');
  });

  test('parseScheduleDate accepts ISO and US formats only', () {
    expect(parseScheduleDate('2026-11-13'), DateTime(2026, 11, 13));
    expect(parseScheduleDate('2026-11-13 08:00:00'), DateTime(2026, 11, 13));
    expect(parseScheduleDate('11/13/2026'), DateTime(2026, 11, 13));
    expect(parseScheduleDate('2026-13-01'), isNull);
    expect(parseScheduleDate('soon'), isNull);
    expect(parseScheduleDate(null), isNull);
  });

  test('countdownLabel counts calendar days, not hours', () {
    final now = DateTime(2026, 11, 7, 23, 50);
    expect(countdownLabel(DateTime(2026, 11, 7), now), 'Today');
    expect(countdownLabel(DateTime(2026, 11, 8), now), 'Tomorrow');
    expect(countdownLabel(DateTime(2026, 11, 13), now), 'In 6 days');
    expect(countdownLabel(DateTime(2026, 11, 6), now), isNull);
  });

  test('compactTerm shortens semester and school year', () {
    expect(compactTerm('1st Semester', '2026-2027'), '1st Sem · AY 26–27');
    expect(compactTerm('', '2026-2027'), 'AY 26–27');
    expect(compactTerm('Summer Semester', ''), 'Summer');
  });
}
