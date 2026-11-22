import 'package:flutter_test/flutter_test.dart';
import 'package:defensys/utils/section_name.dart';
import 'package:defensys/utils/import/team_bulk_import_csv.dart';
import 'package:defensys/screens/web/admin/user_management/bulk_import/official_class_list_parser.dart';

void main() {
  test('section formatting accepts case, whitespace and Unicode hyphens', () {
    for (final label in [
      'bsit-1a',
      ' BSIT - 1 A ',
      'bsit\u20111a',
      'bsit\u00a01a',
    ]) {
      expect(normalizeSectionLabel(label), 'BSIT-1A');
    }
    expect(normalizeSectionLabel('BSIT-1AB'), 'BSIT-1AB');
    expect(normalizeSectionLabel('Official / Evening'), 'Official / Evening');
    expect(normalizeSectionLabel('BSIT-1B'), 'BSIT-1B');
  });

  test('team CSV groups formatting variants into one section', () {
    final parsed = parseTeamBulkCsv(
      'Team Name,PIT Project,Section,Instructor,Team Members\n'
      'Alpha,Portal,bsit - 1 a,,Ana Reyes\n'
      'Beta,Library,BSIT-1A,,Ben Tan\n',
    );
    expect(parsed.rows, hasLength(2));
    expect(parsed.rows.map((r) => r['section']).toSet(), {'BSIT-1A'});
  });

  test('official class-list metadata and student section formatting agree', () {
    final parsed = parseOfficialClassListCsv(
      'Class Section,bsit - 1 a\n'
      'Year Level,1st Year\n'
      'No.,Student Number,Full Name,Program,Level\n'
      '1,1001,"REYES, Ana",BSIT,1st Year\n',
    );
    expect(parsed.metadata['section'], 'BSIT-1A');
    expect(parsed.students, hasLength(1));
    expect(parsed.students.single['section'], 'BSIT-1A');
  });
}
