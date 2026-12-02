import 'dart:convert';

import 'package:http/http.dart' as http;

import 'app_error_handler.dart';

class SalesRecordsApi {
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
    return _handle(response);
  }

  static Future<Map<String, dynamic>> _post(
    String path,
    String token,
    Map<String, dynamic> body,
  ) async {
    final response = await http
        .post(
          Uri.parse('$baseUrl$path'),
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 15));
    return _handle(response);
  }

  static Map<String, dynamic> _handle(http.Response response) {
    final decoded = ClickCircuitErrorHandler.decodeResponse(response);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
    throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
  }

  static Future<Map<String, dynamic>> getSales({
    required String token,
    required String startDate,
    required String endDate,
    String branchId = '',
    String productName = '',
    String paymentMethod = '',
    String status = '',
    int page = 1,
  }) {
    final query = <String, String>{
      'start_date': startDate,
      'end_date': endDate,
      'page': page.toString(),
    };
    if (branchId.isNotEmpty) query['branch_id'] = branchId;
    if (productName.isNotEmpty) query['product_name'] = productName;
    if (paymentMethod.isNotEmpty) query['payment_method'] = paymentMethod;
    if (status.isNotEmpty) query['status'] = status;
    return _get(
      '/api/sales/records/?${Uri(queryParameters: query).query}',
      token,
    );
  }

  static Future<Map<String, dynamic>> reverseSale({
    required String token,
    required String saleId,
    required String reason,
    bool cashRefundConfirmed = false,
  }) => _post('/api/sales/records/$saleId/reverse/', token, {
    'reason': reason,
    'cash_refund_confirmed': cashRefundConfirmed,
  });

  static Future<Map<String, dynamic>> getReversals({
    required String token,
    required String startDate,
    required String endDate,
  }) {
    final query = Uri(
      queryParameters: {'start_date': startDate, 'end_date': endDate},
    ).query;
    return _get('/api/sales/reversals/?$query', token);
  }
}
