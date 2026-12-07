import 'dart:convert';

import 'app_error_handler.dart';
import 'platform_admin_api.dart';
import 'offline_store.dart';
import 'pos_formatters.dart';

class PosCatalogueItem {
  final String id;
  final String name;
  final String sku;
  final String barcode;
  final int availableQuantity;
  final double unitPrice;
  final double quantitySold;

  const PosCatalogueItem({
    required this.id,
    required this.name,
    required this.sku,
    required this.barcode,
    required this.availableQuantity,
    required this.unitPrice,
    this.quantitySold = 0,
  });

  bool get inStock => availableQuantity > -2;

  String get quantityLabel => PosFormatters.formatQuantity(availableQuantity);

  String get priceLabel => PosFormatters.formatMoney(unitPrice);
}

class BranchManagerPosCatalogue {
  const BranchManagerPosCatalogue._();

  static Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;

    if (value is Map) {
      return value.map((key, value) => MapEntry(key.toString(), value));
    }

    return {};
  }

  static List<Map<String, dynamic>> _extractList(
    Map<String, dynamic> response, {
    required String key,
  }) {
    final raw = response[key] ?? response['results'] ?? response['data'] ?? [];

    if (raw is! List) {
      throw FormatException('Invalid $key response from the server.');
    }

    return raw
        .map((item) => _asMap(item))
        .where((item) => item.isNotEmpty)
        .toList();
  }

  static String _readId(dynamic value) {
    if (value is Map) {
      return (value['id'] ?? value['product_id'] ?? value['branch_id'] ?? '')
          .toString();
    }

    return value?.toString() ?? '';
  }

  static Future<List<PosCatalogueItem>> load({
    required String token,
    required String branchId,
  }) async {
    final pending = await OfflineStore.pendingEvents();
    final hasPendingSales = pending.any((event) {
      if (event.eventType != 'sale') return false;
      final payload = jsonDecode(event.payloadJson);
      return payload is Map && payload['branch_id']?.toString() == branchId;
    });
    if (hasPendingSales) {
      final cached = await OfflineStore.readSnapshot('catalogue:$branchId');
      if (cached != null) {
        return _parseCatalogue(
          productsResponse: _asMap(cached['products']),
          stockResponse: _asMap(cached['stock']),
          salesResponse: _asMap(cached['sales']),
          branchId: branchId,
        );
      }
    }
    try {
      final responses = await Future.wait([
        PlatformAdminApi.getProducts(token: token),
        PlatformAdminApi.getBranchStock(token: token),
        PlatformAdminApi.getBestSellingProducts(
          token: token,
          branchId: branchId,
        ),
      ]);
      await OfflineStore.saveSnapshot('catalogue:$branchId', {
        'products': responses[0],
        'stock': responses[1],
        'sales': responses[2],
      });
      return _parseCatalogue(
        productsResponse: responses[0],
        stockResponse: responses[1],
        salesResponse: responses[2],
        branchId: branchId,
      );
    } catch (error) {
      if (!ClickCircuitErrorHandler.isSafeToQueue(error)) rethrow;
      final cached = await OfflineStore.readSnapshot('catalogue:$branchId');
      if (cached == null) rethrow;
      return _parseCatalogue(
        productsResponse: _asMap(cached['products']),
        stockResponse: _asMap(cached['stock']),
        salesResponse: _asMap(cached['sales']),
        branchId: branchId,
      );
    }
  }

  static List<PosCatalogueItem> _parseCatalogue({
    required Map<String, dynamic> productsResponse,
    required Map<String, dynamic> stockResponse,
    required Map<String, dynamic> salesResponse,
    required String branchId,
  }) {
    final products = _extractList(productsResponse, key: 'products');

    final stocks = _extractList(stockResponse, key: 'stock');

    final quantities = <String, int>{};
    final sold = <String, double>{};
    for (final row in _extractList(salesResponse, key: 'products')) {
      sold[_readId(row['product_id'])] = PosFormatters.money(
        row['quantity_sold'],
      );
    }

    for (final stock in stocks) {
      final stockBranchId = _readId(stock['branch_id'] ?? stock['branch']);

      if (stockBranchId != branchId) {
        continue;
      }

      final productId = _readId(stock['product_id'] ?? stock['product']);

      if (productId.isEmpty) continue;

      quantities[productId] = PosFormatters.quantity(stock['quantity']);
    }

    final catalogue = <PosCatalogueItem>[];

    for (final product in products) {
      final active = product['active'] ?? product['is_active'];

      if (active == false || active?.toString().toLowerCase() == 'false') {
        continue;
      }

      final productId = _readId(product['id'] ?? product['product_id']);

      if (productId.isEmpty || !quantities.containsKey(productId)) continue;

      catalogue.add(
        PosCatalogueItem(
          id: productId,
          name: (product['name'] ?? 'Unnamed product').toString(),
          sku: (product['sku'] ?? '').toString(),
          barcode: (product['barcode'] ?? '').toString(),
          availableQuantity: quantities[productId] ?? 0,
          unitPrice: PosFormatters.money(product['standard_price']),
          quantitySold: sold[productId] ?? 0,
        ),
      );
    }

    catalogue.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );

    return catalogue;
  }

  static List<PosCatalogueItem> search({
    required List<PosCatalogueItem> catalogue,
    required String query,
  }) {
    final text = query.trim().toLowerCase();

    if (text.isEmpty) {
      final featured =
          catalogue
              .where((product) => product.inStock && product.quantitySold > 0)
              .toList()
            ..sort((a, b) {
              final comparison = b.quantitySold.compareTo(a.quantitySold);
              return comparison != 0 ? comparison : a.id.compareTo(b.id);
            });
      return featured.take(2).toList();
    }

    return catalogue.where((product) {
      return product.inStock &&
          (product.name.toLowerCase().contains(text) ||
              product.sku.toLowerCase().contains(text) ||
              product.barcode.toLowerCase().contains(text));
    }).toList();
  }

  static bool canSell({
    required PosCatalogueItem product,
    required int cartQuantity,
    int quantityToAdd = 1,
  }) {
    return quantityToAdd > 0 &&
        cartQuantity + quantityToAdd <= product.availableQuantity + 2;
  }
}
