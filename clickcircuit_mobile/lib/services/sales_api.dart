import 'dart:convert';

import 'package:http/http.dart' as http;

import 'platform_admin_api.dart';

/// API client for POS checkout operations.
///
/// Backend endpoint: POST /api/sales/checkout/
class SalesApi {
  static Future<Map<String, dynamic>> checkout({
    required String token,
    required String branchId,
    required String paymentMethod,
    required String amountPaid,
    String? creditorId,
    required List<Map<String, dynamic>> items,
    String notes = '',
  }) async {
    if (token.trim().isEmpty) {
      throw ArgumentError('You must be signed in to complete a sale.');
    }
    if (branchId.trim().isEmpty) {
      throw ArgumentError('A branch is required to complete a sale.');
    }
    if (paymentMethod != 'cash' && paymentMethod != 'credit') {
      throw ArgumentError('Payment method must be cash or credit.');
    }
    if (items.isEmpty) {
      throw ArgumentError('Add at least one product before checkout.');
    }
    if (paymentMethod == 'credit' && (creditorId == null || creditorId.trim().isEmpty)) {
      throw ArgumentError('Select a creditor for a credit sale.');
    }

    final normalizedItems = <Map<String, dynamic>>[];
    for (final item in items) {
      final productId = (item['productId'] ?? item['product_id'] ?? '').toString().trim();
      final quantity = num.tryParse((item['quantity'] ?? '').toString());
      if (productId.isEmpty || quantity == null || quantity <= 0) {
        throw ArgumentError('Each sale item needs a product and a quantity greater than zero.');
      }
      normalizedItems.add({
        'product_id': productId,
        'quantity': quantity,
      });
    }

    final body = <String, dynamic>{
      'branch_id': branchId.trim(),
      'payment_method': paymentMethod,
      'items': normalizedItems,
      'amount_paid': paymentMethod == 'cash' ? amountPaid.trim() : '0.00',
      'notes': notes.trim(),
      'creditor_id': paymentMethod == 'credit' ? creditorId!.trim() : null,
    };

    final response = await http
        .post(
          Uri.parse('${PlatformAdminApi.baseUrl}/api/sales/checkout/'),
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));

    dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw Exception(
        'The sales server returned an invalid response (HTTP ${response.statusCode}).',
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
      throw Exception('The sales server returned an unexpected response format.');
    }

    if (decoded is Map) {
      final messages = <String>[];
      void collect(dynamic value) {
        if (value is String && value.trim().isNotEmpty) {
          messages.add(value.trim());
        } else if (value is List) {
          for (final entry in value) {
            collect(entry);
          }
        } else if (value is Map) {
          for (final entry in value.values) {
            collect(entry);
          }
        }
      }

      collect(decoded);
      if (messages.isNotEmpty) {
        throw Exception(messages.join('\n'));
      }
    }

    throw Exception('Checkout failed (HTTP ${response.statusCode}).');
  }
}
