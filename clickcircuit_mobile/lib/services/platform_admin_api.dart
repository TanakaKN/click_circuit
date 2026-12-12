import 'dart:convert';

import 'package:http/http.dart' as http;

import 'app_error_handler.dart';

class PlatformAdminApi {
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://clickcircuit.pythonanywhere.com',
  );

  static Future<Map<String, dynamic>> _get(
    String path, {
    required String token,
  }) async {
    final response = await http
        .get(
          Uri.parse('$baseUrl$path'),
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
          },
        )
        .timeout(const Duration(seconds: 15));

    return _handleResponse(response);
  }

  static Future<Map<String, dynamic>> getBestSellingProducts({
    required String token,
    required String branchId,
  }) => _get(
    '/api/sales/best-selling-products/?branch_id=${Uri.encodeQueryComponent(branchId)}',
    token: token,
  );

  static Future<Map<String, dynamic>> _post(
    String path, {
    required String token,
    required Map<String, dynamic> body,
  }) async {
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

    return _handleResponse(response);
  }

  static Future<Map<String, dynamic>> _patch(
    String path, {
    required String token,
    required Map<String, dynamic> body,
  }) async {
    final response = await http
        .patch(
          Uri.parse('$baseUrl$path'),
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 15));

    return _handleResponse(response);
  }

  static Future<Map<String, dynamic>> _delete(
    String path, {
    required String token,
    Map<String, dynamic>? body,
  }) async {
    final response = await http
        .delete(
          Uri.parse('$baseUrl$path'),
          headers: {
            'Authorization': 'Token $token',
            'Accept': 'application/json',
            if (body != null) 'Content-Type': 'application/json',
          },
          body: body == null ? null : jsonEncode(body),
        )
        .timeout(const Duration(seconds: 15));

    return _handleResponse(response);
  }

  static Future<Map<String, dynamic>> _postPublic(
    String path, {
    required Map<String, dynamic> body,
  }) async {
    final response = await http
        .post(
          Uri.parse('$baseUrl$path'),
          headers: {
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 15));

    return _handleResponse(response);
  }

  static Map<String, dynamic> _handleResponse(http.Response response) {
    final decoded = ClickCircuitErrorHandler.decodeResponse(response);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is List) return {'results': decoded};
    throw const ClickCircuitException(ClickCircuitErrorKind.unexpected);
  }

  // Authentication

  static Future<Map<String, dynamic>> login({
    required String username,
    required String password,
  }) {
    return _postPublic(
      '/api/auth/login/',
      body: {'username': username, 'password': password},
    );
  }

  static Future<Map<String, dynamic>> changeFirstPassword({
    required String username,
    required String currentPassword,
    required String newPassword,
    required String confirmPassword,
  }) {
    return _postPublic(
      '/api/auth/first-password-change/',
      body: {
        'username': username,
        'current_password': currentPassword,
        'new_password': newPassword,
        'confirm_password': confirmPassword,
      },
    );
  }

  // Change the username of the currently signed-in account.

  static Future<Map<String, dynamic>> changeUsername({
    required String token,
    required String username,
    required String currentPassword,
  }) {
    return _post(
      '/api/auth/account/change-username/',
      token: token,
      body: {'username': username, 'current_password': currentPassword},
    );
  }

  // Change the password of the currently signed-in account.

  static Future<Map<String, dynamic>> changePassword({
    required String token,
    required String currentPassword,
    required String newPassword,
    required String confirmPassword,
  }) {
    return _post(
      '/api/auth/account/change-password/',
      token: token,
      body: {
        'current_password': currentPassword,
        'new_password': newPassword,
        'confirm_password': confirmPassword,
      },
    );
  }

  // Shop owner dashboard and branches

  static Future<Map<String, dynamic>> getShopOwnerDashboard({
    required String token,
  }) => _get('/api/shops/owners/dashboard/', token: token);

  static Future<Map<String, dynamic>> getOwnerBranches({
    required String token,
  }) => _get('/api/shops/owners/branches/', token: token);

  static Future<Map<String, dynamic>> createOwnerBranch({
    required String token,
    required String code,
    required String name,
    String phone = '',
    String email = '',
    String address = '',
  }) {
    return _post(
      '/api/shops/owners/branches/',
      token: token,
      body: {
        'code': code,
        'name': name,
        'phone': phone,
        'email': email,
        'address': address,
      },
    );
  }

  static Future<Map<String, dynamic>> updateOwnerBranch({
    required String token,
    required String branchId,
    String? code,
    String? name,
    String? phone,
    String? email,
    String? address,
  }) {
    final body = <String, dynamic>{};

    if (code != null) body['code'] = code;
    if (name != null) body['name'] = name;
    if (phone != null) body['phone'] = phone;
    if (email != null) body['email'] = email;
    if (address != null) body['address'] = address;

    if (body.isEmpty) {
      throw ArgumentError('Provide at least one branch detail to update.');
    }

    return _patch(
      '/api/shops/owners/branches/$branchId/',
      token: token,
      body: body,
    );
  }

  static Future<Map<String, dynamic>> setOwnerBranchStatus({
    required String token,
    required String branchId,
    required String status,
  }) {
    if (!['active', 'suspended', 'closed'].contains(status)) {
      throw ArgumentError('Branch status must be active, suspended or closed.');
    }

    return _patch(
      '/api/shops/owners/branches/$branchId/status/',
      token: token,
      body: {'status': status},
    );
  }

  static Future<Map<String, dynamic>> deleteOwnerBranch({
    required String token,
    required String branchId,
    required String reason,
  }) {
    final cleanReason = reason.trim();
    if (cleanReason.isEmpty) {
      throw ArgumentError('A deletion reason is required.');
    }

    return _delete(
      '/api/shops/owners/branches/$branchId/permanent-delete/',
      token: token,
      body: {'reason': cleanReason},
    );
  }

  // Staff management. The backend applies role and branch permissions.
  static Future<Map<String, dynamic>> getStaff({required String token}) =>
      _get('/api/auth/staff/', token: token);

  static Future<Map<String, dynamic>> createStaff({
    required String token,
    required String username,
    required String role,
    required String branchId,
    String firstName = '',
    String lastName = '',
    String email = '',
  }) => _post(
    '/api/auth/staff/',
    token: token,
    body: {
      'username': username,
      'role': role,
      'branch_id': branchId,
      'first_name': firstName,
      'last_name': lastName,
      'email': email,
    },
  );

  static Future<Map<String, dynamic>> resetStaffPassword({
    required String token,
    required int userId,
  }) =>
      _post('/api/auth/staff/$userId/reset-password/', token: token, body: {});

  static Future<Map<String, dynamic>> assignTellerBranch({
    required String token,
    required int userId,
    required String branchId,
  }) => _patch(
    '/api/auth/staff/$userId/branch/',
    token: token,
    body: {'branch_id': branchId},
  );

  static Future<Map<String, dynamic>> setStaffStatus({
    required String token,
    required int userId,
    required bool isActive,
  }) => _patch(
    '/api/auth/staff/$userId/status/',
    token: token,
    body: {'is_active': isActive},
  );

  static Future<Map<String, dynamic>> getCurrentUser({required String token}) =>
      _get('/api/auth/me/', token: token);

  // Platform administration

  static Future<Map<String, dynamic>> getShops({required String token}) =>
      _get('/api/shops/', token: token);

  static Future<Map<String, dynamic>> getDashboardSummary({
    required String token,
  }) => _get('/api/shops/admin/dashboard-summary/', token: token);

  static Future<Map<String, dynamic>> getOwners({required String token}) =>
      _get('/api/shops/owners/', token: token);

  static Future<Map<String, dynamic>> getAuditLogs({required String token}) =>
      _get('/api/auth/audit-logs/', token: token);

  static Future<Map<String, dynamic>> registerShop({
    required String token,
    required String shopCode,
    required String shopName,
    required String ownerUsername,
    String phone = '',
    String email = '',
    String address = '',
  }) {
    return _post(
      '/api/shops/register/',
      token: token,
      body: {
        'shop_code': shopCode,
        'shop_name': shopName,
        'owner_username': ownerUsername,
        'phone': phone,
        'email': email,
        'address': address,
      },
    );
  }

  static Future<Map<String, dynamic>> setShopStatus({
    required String token,
    required String shopId,
    required String status,
  }) {
    if (status != 'active' && status != 'suspended') {
      throw ArgumentError('Shop status must be active or suspended.');
    }

    return _post(
      '/api/shops/$shopId/status/',
      token: token,
      body: {'status': status},
    );
  }

  /// Archives a shop while preserving its operational records.
  ///
  /// The backend requires a reason and records the action in the audit log.
  static Future<Map<String, dynamic>> archiveShop({
    required String token,
    required String shopId,
    required String reason,
  }) {
    final cleanReason = reason.trim();
    if (cleanReason.isEmpty) {
      throw ArgumentError('An archive reason is required.');
    }

    return _post(
      '/api/shops/$shopId/archive/',
      token: token,
      body: {'reason': cleanReason},
    );
  }

  static Future<Map<String, dynamic>> resetOwnerPassword({
    required String token,
    required int ownerId,
  }) {
    return _post(
      '/api/shops/owners/$ownerId/reset-password/',
      token: token,
      body: {},
    );
  }
  // Branch transfers

  static Future<Map<String, dynamic>> getBranchTransfers({
    required String token,
  }) => _get('/api/shops/transfers/', token: token);

  static Future<Map<String, dynamic>> requestBranchTransfer({
    required String token,
    required int employeeId,
    required String destinationBranchId,
  }) {
    return _post(
      '/api/shops/transfers/',
      token: token,
      body: {
        'employee_id': employeeId,
        'destination_branch_id': destinationBranchId,
      },
    );
  }

  static Future<Map<String, dynamic>> reviewBranchTransfer({
    required String token,
    required String transferId,
    required String decision,
    String decisionNotes = '',
  }) {
    if (decision != 'approved' && decision != 'rejected') {
      throw ArgumentError('Decision must be approved or rejected.');
    }

    return _post(
      '/api/shops/transfers/$transferId/review/',
      token: token,
      body: {'decision': decision, 'decision_notes': decisionNotes},
    );
  }

  // Inventory: products

  static Future<Map<String, dynamic>> getProducts({required String token}) =>
      _get('/api/inventory/products/', token: token);

  static Future<Map<String, dynamic>> createProduct({
    required String token,
    required String sku,
    required String name,
    required String costPrice,
    required String standardPrice,
    String barcode = '',
    String category = '',
    String description = '',
  }) {
    return _post(
      '/api/inventory/products/',
      token: token,
      body: {
        'sku': sku,
        'barcode': barcode,
        'name': name,
        'category': category,
        'description': description,
        'cost_price': costPrice,
        'standard_price': standardPrice,
      },
    );
  }

  static Future<Map<String, dynamic>> getProduct({
    required String token,
    required String productId,
  }) => _get('/api/inventory/products/$productId/', token: token);

  static Future<Map<String, dynamic>> updateProduct({
    required String token,
    required String productId,
    String? sku,
    String? barcode,
    String? name,
    String? category,
    String? description,
    String? costPrice,
    String? standardPrice,
  }) {
    final body = <String, dynamic>{};

    if (sku != null) body['sku'] = sku;
    if (barcode != null) body['barcode'] = barcode;
    if (name != null) body['name'] = name;
    if (category != null) body['category'] = category;
    if (description != null) body['description'] = description;
    if (costPrice != null) body['cost_price'] = costPrice;
    if (standardPrice != null) {
      body['standard_price'] = standardPrice;
    }

    if (body.isEmpty) {
      throw ArgumentError('Provide at least one product field to update.');
    }

    return _patch(
      '/api/inventory/products/$productId/',
      token: token,
      body: body,
    );
  }

  static Future<Map<String, dynamic>> deactivateProduct({
    required String token,
    required String productId,
  }) {
    return _post(
      '/api/inventory/products/$productId/deactivate/',
      token: token,
      body: {},
    );
  }

  // Inventory: branch stock

  static Future<Map<String, dynamic>> getBranchStock({required String token}) =>
      _get('/api/inventory/stock/', token: token);

  static Future<Map<String, dynamic>> getProductStockHistory({
    required String token,
    required String productId,
    int limit = 50,
    int offset = 0,
    String? branchId,
  }) {
    final query = Uri(
      queryParameters: {
        'limit': '$limit',
        'offset': '$offset',
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
      },
    ).query;
    return _get(
      '/api/inventory/products/$productId/stock-history/?$query',
      token: token,
    );
  }

  static Future<Map<String, dynamic>> getBusinessSalesReport({
    required String token,
    required String startDate,
    required String endDate,
    String? branchId,
  }) {
    final queryParameters = <String, String>{
      'start_date': startDate,
      'end_date': endDate,
      if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
    };
    final query = Uri(queryParameters: queryParameters).query;
    return _get('/api/sales/business-report/?$query', token: token);
  }

  static Future<Map<String, dynamic>> getDailySalesSummary({
    required String token,
  }) => _get('/api/sales/daily-summary/', token: token);

  static Future<Map<String, dynamic>> getSyncSettings({
    required String token,
  }) => _get('/api/shops/owners/sync-settings/', token: token);

  static Future<Map<String, dynamic>> updateSyncSettings({
    required String token,
    required String interval,
  }) => _patch(
    '/api/shops/owners/sync-settings/',
    token: token,
    body: {'sync_interval': interval},
  );

  static Future<Map<String, dynamic>> updateOperatingHours({
    required String token,
    required bool enabled,
    required String openingTime,
    required String closingTime,
    required List<int> operatingDays,
    required String businessTimezone,
  }) => _patch(
    '/api/shops/owners/sync-settings/',
    token: token,
    body: {
      'operating_hours_enabled': enabled,
      'opening_time': openingTime,
      'closing_time': closingTime,
      'operating_days': operatingDays,
      'business_timezone': businessTimezone,
    },
  );

  static Future<Map<String, dynamic>> getOwnerClosureRequest({
    required String token,
  }) => _get('/api/shops/owners/closure-request/', token: token);

  static Future<Map<String, dynamic>> createOwnerClosureRequest({
    required String token,
    required String reason,
  }) => _post(
    '/api/shops/owners/closure-request/',
    token: token,
    body: {'reason': reason},
  );

  static Future<Map<String, dynamic>> cancelOwnerClosureRequest({
    required String token,
  }) => _patch(
    '/api/shops/owners/closure-request/',
    token: token,
    body: {'action': 'cancel'},
  );

  static Future<Map<String, dynamic>> resetShopOperationalData({
    required String token,
    required String currentPassword,
    required String confirmation,
    required String requestId,
  }) => _post(
    '/api/shops/owners/reset/',
    token: token,
    body: {
      'current_password': currentPassword,
      'confirmation': confirmation,
      'request_id': requestId,
    },
  );

  static Future<Map<String, dynamic>> getPendingClosureRequests({
    required String token,
  }) => _get('/api/shops/admin/closure-requests/', token: token);

  static Future<Map<String, dynamic>> getClosureRequests({
    required String token,
    String status = 'all',
    String search = '',
  }) {
    final query = Uri(
      queryParameters: {
        'status': status,
        if (search.trim().isNotEmpty) 'search': search.trim(),
      },
    ).query;
    return _get('/api/shops/admin/closure-requests/?$query', token: token);
  }

  static Future<Map<String, dynamic>> decideClosureRequest({
    required String token,
    required String requestId,
    required String decision,
    required String reason,
  }) => _post(
    '/api/shops/admin/closure-requests/$requestId/decision/',
    token: token,
    body: {'decision': decision, 'reason': reason},
  );

  static Future<Map<String, dynamic>> permanentlyDeleteShop({
    required String token,
    required String requestId,
  }) => _post(
    '/api/shops/admin/closure-requests/$requestId/permanent-delete/',
    token: token,
    body: {},
  );

  static Future<Map<String, dynamic>> getCashOutCategories({
    required String token,
  }) => _get('/api/sales/cash-out-categories/', token: token);

  static Future<Map<String, dynamic>> createCashOutCategory({
    required String token,
    required String kind,
    required String name,
  }) => _post(
    '/api/sales/cash-out-categories/',
    token: token,
    body: {'kind': kind, 'name': name},
  );

  static Future<Map<String, dynamic>> createCashOutEntry({
    required String token,
    required String clientEventId,
    required String clientCreatedAt,
    required String branchId,
    required String categoryId,
    required String amount,
    String notes = '',
  }) => _post(
    '/api/sales/cash-outs/',
    token: token,
    body: {
      'client_event_id': clientEventId,
      'client_created_at': clientCreatedAt,
      'branch_id': branchId,
      'category_id': categoryId,
      'amount': amount,
      'notes': notes,
    },
  );

  static Future<Map<String, dynamic>> getStockReceivingHistory({
    required String token,
    required String startDate,
    required String endDate,
    String? branchId,
  }) {
    final query = Uri(
      queryParameters: {
        'start_date': startDate,
        'end_date': endDate,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
      },
    ).query;
    return _get('/api/inventory/stock/receiving-history/?$query', token: token);
  }

  static Future<Map<String, dynamic>> receiveStock({
    required String token,
    required String clientEventId,
    required String branchId,
    required String productId,
    required String quantity,
    String reference = '',
    String notes = '',
  }) {
    return _post(
      '/api/inventory/stock/receive/',
      token: token,
      body: {
        'client_event_id': clientEventId,
        'branch_id': branchId,
        'product_id': productId,
        'quantity': quantity,
        'reference': reference,
        'notes': notes,
      },
    );
  }

  /// Sets a branch's stock to a target quantity.
  ///
  /// Unlike receiveStock(), this does not add the quantity to existing stock.
  /// The backend records the resulting adjustment in the stock movement audit.
  static Future<Map<String, dynamic>> adjustStock({
    required String token,
    required String clientEventId,
    required String branchId,
    required String productId,
    required String quantity,
    String reference = '',
    String notes = '',
  }) {
    return _post(
      '/api/inventory/stock/adjust/',
      token: token,
      body: {
        'client_event_id': clientEventId,
        'branch_id': branchId,
        'product_id': productId,
        'quantity': quantity,
        'reference': reference,
        'notes': notes,
      },
    );
  }

  static Future<Map<String, dynamic>> getStockAdjustmentHistory({
    required String token,
    required String startDate,
    required String endDate,
    String? branchId,
    String? productName,
  }) {
    final params = <String, String>{
      'start_date': startDate,
      'end_date': endDate,
      if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
      if (productName != null && productName.trim().isNotEmpty)
        'product_name': productName.trim(),
    };
    return _get(
      '/api/inventory/stock/adjustment-history/?${Uri(queryParameters: params).query}',
      token: token,
    );
  }
}
