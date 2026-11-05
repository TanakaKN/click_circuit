
import 'package:flutter/material.dart';

import '../services/pos_formatters.dart';

class BranchManagerPosStock {
  const BranchManagerPosStock._();

  static String _id(dynamic value) {
    if (value is Map) {
      return (value['id'] ?? value['product_id'] ?? '').toString();
    }
    return value?.toString() ?? '';
  }

  static int availableQuantity({
    required String productId,
    required String branchId,
    required List<Map<String, dynamic>> stockRecords,
  }) {
    for (final stock in stockRecords) {
      final stockProductId = _id(
        stock['product_id'] ?? stock['product'],
      );

      final stockBranchId = _id(
        stock['branch_id'] ?? stock['branch'],
      );

      if (stockProductId == productId &&
          stockBranchId == branchId) {
        return PosFormatters.quantity(stock['quantity']);
      }
    }

    return 0;
  }

  static List<Map<String, dynamic>> filterProducts({
    required List<Map<String, dynamic>> products,
    required String query,
  }) {
    final search = query.trim().toLowerCase();

    return products.where((product) {
      final active = product['is_active'];

      if (active == false ||
          active?.toString().toLowerCase() == 'false') {
        return false;
      }

      if (search.isEmpty) return true;

      final name = (product['name'] ?? '').toString().toLowerCase();
      final sku = (product['sku'] ?? '').toString().toLowerCase();
      final barcode =
          (product['barcode'] ?? '').toString().toLowerCase();

      return name.contains(search) ||
          sku.contains(search) ||
          barcode.contains(search);
    }).toList();
  }

  static bool canAddToCart({
    required int availableStock,
    required int alreadyInCart,
    int quantityToAdd = 1,
  }) {
    return quantityToAdd > 0 &&
        alreadyInCart + quantityToAdd <= availableStock;
  }

  static String stockLabel(int quantity) {
    if (quantity <= 0) return 'OUT OF STOCK';
    return '${PosFormatters.formatQuantity(quantity)} available';
  }

  static String priceLabel(dynamic price) {
    return PosFormatters.formatMoney(price);
  }

  static Widget stockIndicator(int quantity) {
    final available = quantity > 0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          available ? Icons.check_circle_outline : Icons.block,
          size: 16,
          color: available ? Colors.green : Colors.red,
        ),
        const SizedBox(width: 5),
        Text(
          stockLabel(quantity),
          style: TextStyle(
            color: available ? Colors.green : Colors.red,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
