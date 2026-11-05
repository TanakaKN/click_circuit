
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'platform_admin_api.dart';

class CreditorsApi {
  static String get _baseUrl => PlatformAdminApi.baseUrl;

  static const Duration _timeout = Duration(seconds: 15);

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

    try {
      switch (method) {
        case 'GET':
          response = await http
              .get(uri, headers: headers)
              .timeout(_timeout);
          break;

        case 'POST':
          response = await http
              .post(
                uri,
                headers: headers,
                body: jsonEncode(body ?? <String, dynamic>{}),
              )
              .timeout(_timeout);
          break;

        case 'PATCH':
          response = await http
              .patch(
                uri,
                headers: headers,
                body: jsonEncode(body ?? <String, dynamic>{}),
              )
              .timeout(_timeout);
          break;

        case 'DELETE':
          response = await http
              .delete(uri, headers: headers)
              .timeout(_timeout);
          break;

        default:
          throw ArgumentError('Unsupported HTTP method: $method');
      }
    } on http.ClientException {
      throw Exception(
        'Could not connect to the server. '
        'Check your connection and try again.',
      );
    } on FormatException {
      throw Exception('The server address or request is invalid.');
    } on Exception catch (e) {
      if (e is http.RequestAbortedException) {
        throw Exception('The request was interrupted. Please try again.');
      }
      rethrow;
    }

    // Some DELETE endpoints return HTTP 204 with no response body.
    if (response.statusCode == 204) {
      return <String, dynamic>{
        'message': 'Operation completed successfully.',
      };
    }

    dynamic decoded;

    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          response.body.trim().isEmpty) {
        return <String, dynamic>{
          'message': 'Operation completed successfully.',
        };
      }

      throw Exception(
        'The server returned an invalid response '
        '(HTTP ${response.statusCode}).',
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }

      throw Exception('Unexpected response format from the server.');
    }

    if (decoded is Map) {
      final messages = <String>[];

      void collectMessages(dynamic value) {
        if (value is String) {
          if (value.trim().isNotEmpty) {
            messages.add(value.trim());
          }
        } else if (value is List) {
          for (final item in value) {
            collectMessages(item);
          }
        } else if (value is Map) {
          for (final item in value.values) {
            collectMessages(item);
          }
        }
      }

      collectMessages(decoded);

      if (messages.isNotEmpty) {
        throw Exception(messages.join('\n'));
      }
    }

    throw Exception('Request failed (HTTP ${response.statusCode}).');
  }

  // ------------------------------------------------------------
  // LIST CREDITOR ACCOUNTS
  // GET /api/creditors/accounts/
  // ------------------------------------------------------------

  static Future<Map<String, dynamic>> getCreditors({
    required String token,
  }) {
    return _request(
      method: 'GET',
      path: '/api/creditors/accounts/',
      token: token,
    );
  }

  // ------------------------------------------------------------
  // CREATE A CREDITOR ACCOUNT
  // POST /api/creditors/accounts/
  // ------------------------------------------------------------

  static Future<Map<String, dynamic>> createCreditor({
    required String token,
    required String name,
    required String creditLimit,
    String phone = '',
    String email = '',
    String address = '',
  }) {
    return _request(
      method: 'POST',
      path: '/api/creditors/accounts/',
      token: token,
      body: {
        'name': name.trim(),
        'phone': phone.trim(),
        'email': email.trim(),
        'address': address.trim(),
        'credit_limit': creditLimit.trim(),
      },
    );
  }

  // ------------------------------------------------------------
  // GET CREDITOR DETAILS, TRANSACTIONS AND PAYMENTS
  // GET /api/creditors/accounts/<creditorId>/
  // ------------------------------------------------------------

  static Future<Map<String, dynamic>> getCreditorDetails({
    required String token,
    required String creditorId,
  }) {
    return _request(
      method: 'GET',
      path: '/api/creditors/accounts/$creditorId/',
      token: token,
    );
  }

  // ------------------------------------------------------------
  // UPDATE CREDITOR DETAILS
  // PATCH /api/creditors/accounts/<creditorId>/
  // ------------------------------------------------------------

  static Future<Map<String, dynamic>> updateCreditor({
    required String token,
    required String creditorId,
    String? name,
    String? phone,
    String? email,
    String? address,
    String? creditLimit,
    bool? active,
  }) {
    final body = <String, dynamic>{};

    if (name != null) body['name'] = name.trim();
    if (phone != null) body['phone'] = phone.trim();
    if (email != null) body['email'] = email.trim();
    if (address != null) body['address'] = address.trim();

    if (creditLimit != null) {
      body['credit_limit'] = creditLimit.trim();
    }

    if (active != null) {
      body['active'] = active;
    }

    if (body.isEmpty) {
      throw ArgumentError('Provide at least one field to update.');
    }

    return _request(
      method: 'PATCH',
      path: '/api/creditors/accounts/$creditorId/',
      token: token,
      body: body,
    );
  }

  // ------------------------------------------------------------
  // ARCHIVE A CREDITOR ACCOUNT
  // DELETE /api/creditors/accounts/<creditorId>/
  //
  // The backend retains the account and its transaction history.
  // The backend also prevents archiving an account with debt.
  // ------------------------------------------------------------

  static Future<Map<String, dynamic>> archiveCreditor({
    required String token,
    required String creditorId,
  }) {
    return _request(
      method: 'DELETE',
      path: '/api/creditors/accounts/$creditorId/',
      token: token,
    );
  }

  // ------------------------------------------------------------
  // MANUALLY ADJUST A CREDITOR'S OUTSTANDING BALANCE
  // POST /api/creditors/accounts/<creditorId>/adjust-balance/
  // ------------------------------------------------------------

  static Future<Map<String, dynamic>> adjustCreditorBalance({
    required String token,
    required String creditorId,
    required String branchId,
    required String adjustmentType,
    required String amount,
    required String reason,
    String reference = '',
  }) {
    if (adjustmentType != 'increase' &&
        adjustmentType != 'decrease') {
      throw ArgumentError(
        'Adjustment type must be increase or decrease.',
      );
    }

    if (branchId.trim().isEmpty) {
      throw ArgumentError('Select a branch for this adjustment.');
    }

    if (reason.trim().isEmpty) {
      throw ArgumentError('A reason is required for a balance adjustment.');
    }

    if ((double.tryParse(amount.trim()) ?? 0) <= 0) {
      throw ArgumentError('Enter an amount greater than zero.');
    }

    return _request(
      method: 'POST',
      path: '/api/creditors/accounts/$creditorId/adjust-balance/',
      token: token,
      body: {
        'branch_id': branchId.trim(),
        'adjustment_type': adjustmentType,
        'amount': amount.trim(),
        'reason': reason.trim(),
        'reference': reference.trim(),
      },
    );
  }

  // ------------------------------------------------------------
  // RECORD A CREDIT SALE
  // POST /api/creditors/sales/
  // ------------------------------------------------------------

  static Future<Map<String, dynamic>> recordCreditSale({
    required String token,
    required String creditorId,
    required String branchId,
    required String amount,
    String reference = '',
    String description = '',
  }) {
    return _request(
      method: 'POST',
      path: '/api/creditors/sales/',
      token: token,
      body: {
        'creditor_id': creditorId,
        'branch_id': branchId,
        'amount': amount.trim(),
        'reference': reference.trim(),
        'description': description.trim(),
      },
    );
  }

  // ------------------------------------------------------------
  // RECORD A PAYMENT AGAINST A CREDITOR ACCOUNT
  // POST /api/creditors/payments/
  // ------------------------------------------------------------

  static Future<Map<String, dynamic>> recordPayment({
    required String token,
    required String creditorId,
    required String branchId,
    required String amount,
    String? clientEventId,
    String? clientCreatedAt,
    String paymentMethod = 'cash',
    String receiptReference = '',
    String notes = '',
  }) {
    final body = <String, dynamic>{
      'creditor_id': creditorId,
      'branch_id': branchId,
      'amount': amount.trim(),
      'payment_method': paymentMethod,
      'receipt_reference': receiptReference.trim(),
      'notes': notes.trim(),
    };

    if (clientEventId != null) {
      body['client_event_id'] = clientEventId;
    }
    if (clientCreatedAt != null) {
      body['client_created_at'] = clientCreatedAt;
    }

    return _request(
      method: 'POST',
      path: '/api/creditors/payments/',
      token: token,
      body: body,
    );
  }
}
