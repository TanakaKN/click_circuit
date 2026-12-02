import 'dart:convert';

import 'package:http/http.dart' as http;

import 'app_error_handler.dart';
import 'platform_admin_api.dart';

class StockTransferApiException implements Exception {
  final int statusCode;
  final String message;

  const StockTransferApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class StockTransfersApi {
  static const Duration _timeout = Duration(seconds: 20);
  static String get _baseUrl => PlatformAdminApi.baseUrl;

  static Future<Map<String, dynamic>> _request({
    required String method,
    required String path,
    required String token,
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('$_baseUrl$path');
    final headers = <String, String>{
      'Authorization': 'Token $token',
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
    };
    late final http.Response response;
    switch (method) {
      case 'GET':
        response = await http.get(uri, headers: headers).timeout(_timeout);
        break;
      case 'POST':
        response = await http
            .post(uri, headers: headers, body: jsonEncode(body))
            .timeout(_timeout);
        break;
      default:
        throw ArgumentError.value(method, 'method', 'Unsupported method');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = ClickCircuitErrorHandler.responseException(response);
      throw StockTransferApiException(
        response.statusCode,
        ClickCircuitErrorHandler.message(error),
      );
    }
    final decoded = ClickCircuitErrorHandler.decodeResponse(response);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
    throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
  }

  static Future<Map<String, dynamic>> list({
    required String token,
    String? startDate,
    String? endDate,
    String? sourceBranchId,
    String? destinationBranchId,
    String? creditorId,
    String? transferType,
    String? reference,
    String? clientEventId,
  }) {
    final query = <String, String>{};
    if (startDate?.isNotEmpty == true) query['start_date'] = startDate!;
    if (endDate?.isNotEmpty == true) query['end_date'] = endDate!;
    if (sourceBranchId?.isNotEmpty == true) {
      query['source_branch_id'] = sourceBranchId!;
    }
    if (destinationBranchId?.isNotEmpty == true) {
      query['destination_branch_id'] = destinationBranchId!;
    }
    if (creditorId?.isNotEmpty == true) query['creditor_id'] = creditorId!;
    if (transferType?.isNotEmpty == true) {
      query['transfer_type'] = transferType!;
    }
    if (reference?.isNotEmpty == true) query['reference'] = reference!;
    if (clientEventId?.isNotEmpty == true) {
      query['client_event_id'] = clientEventId!;
    }
    final suffix = query.isEmpty ? '' : '?${Uri(queryParameters: query).query}';
    return _request(
      method: 'GET',
      path: '/api/inventory/stock-transfers/$suffix',
      token: token,
    );
  }

  static Future<Map<String, dynamic>> create({
    required String token,
    required Map<String, dynamic> body,
  }) => _request(
    method: 'POST',
    path: '/api/inventory/stock-transfers/',
    token: token,
    body: body,
  );
}
