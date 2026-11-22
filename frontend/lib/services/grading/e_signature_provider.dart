import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../config/api_config.dart';
import '../network/authenticated_client.dart';
import '../auth/auth_provider.dart';

final eSignatureProvider = Provider<ESignatureService>((ref) {
  return ESignatureService(ref);
});

class ESignatureService {
  final Ref _ref;
  String? uploadError;

  ESignatureService(this._ref);

  AuthenticatedHttpClient get _client =>
      _ref.read(authenticatedHttpClientProvider);

  Future<bool> uploadSignature(Uint8List bytes, String filename) async {
    uploadError = null;
    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('${ApiConfig.userSignatureUrl}/'),
      );

      request.files.add(
        http.MultipartFile.fromBytes('e_signature', bytes, filename: filename),
      );

      final response = await _client.sendAuthenticated(request);
      final body = await response.stream.bytesToString();
      if (response.statusCode == 200) {
        final auth = _ref.read(authProvider);
        if (auth.token != null) {
          await _ref.read(authProvider.notifier).fetchCurrentUser(auth.token!);
        }
        return true;
      }
      if (response.statusCode == 400 || response.statusCode == 413) {
        uploadError = response.statusCode == 413
            ? 'Signature image must be 2 MB or smaller.'
            : _validationMessage(body);
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  String? _validationMessage(String body) {
    try {
      final data = jsonDecode(body);
      if (data is Map) {
        for (final key in [
          'e_signature',
          'file',
          'detail',
          'non_field_errors',
        ]) {
          final value = data[key];
          if (value is String) return value;
          if (value is List && value.isNotEmpty && value.first is String) {
            return value.first as String;
          }
        }
      }
    } catch (_) {
      // A proxy may return non-JSON errors; use the dialog's fallback.
    }
    return null;
  }

  Future<bool> deleteSignature() async {
    try {
      final response = await _client.delete(
        Uri.parse('${ApiConfig.userSignatureUrl}/'),
      );
      if (response.statusCode == 200) {
        final auth = _ref.read(authProvider);
        if (auth.token != null) {
          await _ref.read(authProvider.notifier).fetchCurrentUser(auth.token!);
        }
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }
}
