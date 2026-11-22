import 'package:riverpod/misc.dart' show Override;
import 'package:defensys/services/academic/section_naming_service.dart';
import 'package:defensys/services/network/authenticated_client.dart';

/// Existing form tests isolate section options from authentication and networking.
Override sectionNamingTestOverride() =>
    sectionNamingServiceProvider.overrideWithValue(_NamingService());

class _NamingService implements SectionNamingService {
  @override
  AuthenticatedHttpClient get client =>
      throw StateError('No HTTP in the section-options fixture.');

  @override
  Future<Map<String, dynamic>> load(String year, {int? semesterId}) async => {
    'semester_id': semesterId ?? 1,
    'year_level': year,
    'can_edit': false,
    'can_edit_school': false,
    'pattern': 'BSIT-{year}{section}',
    'existing_sections': <String>[],
    'assigned_sections': <String>[],
    'generated_sections': [
      for (final letter in ['A', 'B', 'C', 'D']) 'BSIT-${year[0]}$letter',
    ],
    'default_section': 'BSIT-${year[0]}A',
  };

  @override
  Future<Map<String, dynamic>> save(
    String year,
    Map<String, dynamic> data,
  ) async => load(year);
}
