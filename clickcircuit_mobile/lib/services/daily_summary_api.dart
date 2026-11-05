
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'platform_admin_api.dart';

class DailySummaryApi {
  static Future<Map<String, dynamic>> getSalesSummary({
    required String token,
    required String branchId,
  }) async {
    final uri = Uri.parse(
      '${PlatformAdminApi.baseUrl}/api/sales/daily-summary/',
    ).replace(
      queryParameters: {
        'branch_id': branchId,
      },
    );

    final response = await http.get(
      uri,
      headers: {
        'Authorization': 'Token $token',
        'Accept': 'application/json',
      },
    ).timeout(const Duration(seconds: 20));

    final decoded = jsonDecode(response.body);

    if (response.statusCode < 200 ||
        response.statusCode >= 300) {
      throw Exception(
        decoded is Map
            ? (decoded['detail'] ?? decoded['error'] ??
                    'Unable to load sales summary')
                .toString()
            : 'Unable to load sales summary',
      );
    }

    if (decoded is! Map) {
      throw const FormatException(
        'Invalid sales summary response.',
      );
    }

    return Map<String, dynamic>.from(decoded);
  }

  static double readAmount(dynamic value) {
    return double.tryParse(value?.toString() ?? '') ?? 0.0;
  }

  static int readCount(dynamic value) {
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static String formatMoney(dynamic value) {
    return 'USD ${readAmount(value).toStringAsFixed(2)}';
  }
}
