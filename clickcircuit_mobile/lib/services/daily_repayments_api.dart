import 'package:http/http.dart' as http;

import 'app_error_handler.dart';
import 'platform_admin_api.dart';
import '../utils/clickcircuit_formatters.dart';

class DailyRepaymentsApi {
  static Future<Map<String, dynamic>> getSummary({
    required String token,
    required String branchId,
  }) async {
    final uri = Uri.parse(
      '${PlatformAdminApi.baseUrl}/api/creditors/daily-repayments/',
    ).replace(queryParameters: {'branch_id': branchId});

    final response = await http
        .get(
          uri,
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
          },
        )
        .timeout(const Duration(seconds: 20));

    final decoded = ClickCircuitErrorHandler.decodeResponse(response);

    if (decoded is! Map) {
      throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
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
    return ClickCircuitFormatters.money(readAmount(value));
  }
}
