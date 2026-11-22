import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../config/api_config.dart';
import '../network/authenticated_client.dart';

final sectionNamingServiceProvider = Provider<SectionNamingService>(
  (ref) => SectionNamingService(ref.watch(authenticatedHttpClientProvider)),
);

class SectionNamingService {
  SectionNamingService(this.client);
  final AuthenticatedHttpClient client;

  Uri _uri(String year, int? semesterId) =>
      Uri.parse('${ApiConfig.academicPeriodsUrl}/section-naming/').replace(
        queryParameters: {
          'year_level': year,
          if (semesterId != null) 'semester_id': '$semesterId',
        },
      );

  Future<Map<String, dynamic>> load(String year, {int? semesterId}) async {
    final response = await client.get(_uri(year, semesterId));
    return _decode(response.statusCode, response.body);
  }

  Future<Map<String, dynamic>> save(
    String year,
    Map<String, dynamic> data,
  ) async {
    final response = await client.patch(
      _uri(year, null),
      body: jsonEncode(data),
    );
    return _decode(response.statusCode, response.body);
  }

  Map<String, dynamic> _decode(int status, String body) {
    final data = jsonDecode(body);
    if (status >= 200 && status < 300 && data is Map) {
      return Map<String, dynamic>.from(data);
    }
    String message(dynamic value) {
      if (value is Map) return value.values.map(message).join(' ');
      if (value is List) return value.map(message).join(' ');
      return '$value';
    }

    throw Exception(message(data));
  }
}
