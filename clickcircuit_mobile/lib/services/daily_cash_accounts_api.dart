import 'package:http/http.dart' as http;

import 'app_error_handler.dart';

class DailyCashAccountsApi {
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://clickcircuit.pythonanywhere.com',
  );

  static Future<Map<String, dynamic>> _get(String path, String token) async {
    final response = await http
        .get(
          Uri.parse('$baseUrl$path'),
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
          },
        )
        .timeout(const Duration(seconds: 15));
    final decoded = ClickCircuitErrorHandler.decodeResponse(response);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
    throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
  }

  static Future<Map<String, dynamic>> getAccounts({
    required String token,
    required String date,
    String? branchId,
  }) {
    final query = <String, String>{'date': date};
    if (branchId != null && branchId.isNotEmpty) {
      query['branch_id'] = branchId;
    }
    return _get(
      '/api/sales/daily-cash-accounts/?${Uri(queryParameters: query).query}',
      token,
    );
  }

  static Future<Map<String, dynamic>> getTeller({
    required String token,
    required String tellerId,
    required String date,
    String? branchId,
  }) {
    final query = <String, String>{'date': date};
    if (branchId != null && branchId.isNotEmpty) {
      query['branch_id'] = branchId;
    }
    return _get(
      '/api/sales/daily-cash-accounts/$tellerId/?'
      '${Uri(queryParameters: query).query}',
      token,
    );
  }
}
