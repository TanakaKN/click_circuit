import 'dart:convert';

import 'package:http/http.dart' as http;

import 'app_error_handler.dart';
import 'platform_admin_api.dart';

class CashBookApi {
  static Uri _uri({String? branchId}) {
    final base = Uri.parse('${PlatformAdminApi.baseUrl}/api/sales/cash-book/');
    return branchId == null || branchId.isEmpty
        ? base
        : base.replace(queryParameters: {'branch_id': branchId});
  }

  static Map<String, dynamic> _decode(http.Response response) {
    final decoded = ClickCircuitErrorHandler.decodeResponse(response);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
  }

  static Future<Map<String, dynamic>> getBranch({
    required String token,
    required String branchId,
  }) async {
    final response = await http
        .get(
          _uri(branchId: branchId),
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
          },
        )
        .timeout(const Duration(seconds: 20));
    return _decode(response);
  }

  static Future<Map<String, dynamic>> recordCount({
    required String token,
    required String branchId,
    required String amount,
    required String eventId,
    String notes = '',
  }) => _post(
    token: token,
    body: {
      'action': 'count',
      'branch_id': branchId,
      'amount': amount,
      'notes': notes,
      'client_event_id': eventId,
    },
  );

  static Future<Map<String, dynamic>> recordAdjustment({
    required String token,
    required String branchId,
    required String amount,
    required String direction,
    required String reason,
    required String eventId,
  }) => _post(
    token: token,
    body: {
      'action': 'adjust',
      'branch_id': branchId,
      'amount': amount,
      'direction': direction,
      'reason': reason,
      'client_event_id': eventId,
    },
  );

  static Future<Map<String, dynamic>> _post({
    required String token,
    required Map<String, dynamic> body,
  }) async {
    final response = await http
        .post(
          _uri(),
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));
    return _decode(response);
  }
}
