import 'package:clickcircuit_mobile/services/branch_manager_pos_catalogue.dart';
import 'package:clickcircuit_mobile/services/printer_service.dart';
import 'package:flutter_test/flutter_test.dart';

PosCatalogueItem product(String id, int stock, double sold) => PosCatalogueItem(
  id: id,
  name: id,
  sku: id,
  barcode: '',
  availableQuantity: stock,
  unitPrice: 1,
  quantitySold: sold,
);

void main() {
  test('featured products follow sales and omit unavailable items', () {
    final products = [
      product('a', 1, 10),
      product('b', 0, 5),
      product('c', -1, 6),
      product('d', -2, 20),
      product('e', 1, 0),
    ];
    expect(
      BranchManagerPosCatalogue.search(
        catalogue: products,
        query: '',
      ).map((item) => item.id),
      ['a', 'c'],
    );
    expect(
      BranchManagerPosCatalogue.search(catalogue: products, query: 'd'),
      isEmpty,
    );
    expect(
      BranchManagerPosCatalogue.search(
        catalogue: products,
        query: 'e',
      ).single.id,
      'e',
    );
  });

  test('cart can reach but not pass minus two', () {
    final item = product('a', -1, 1);
    expect(
      BranchManagerPosCatalogue.canSell(product: item, cartQuantity: 0),
      isTrue,
    );
    expect(
      BranchManagerPosCatalogue.canSell(product: item, cartQuantity: 1),
      isFalse,
    );
    expect(
      BranchManagerPosCatalogue.canSell(
        product: product('b', -2, 1),
        cartQuantity: 0,
      ),
      isFalse,
    );
  });

  test(
    'repayment balance preserves negative overpayment and marks estimates',
    () {
      expect(
        PrinterService.paymentBalanceLabel('-3'),
        'Balance left: -USD 3.00',
      );
      expect(
        PrinterService.paymentBalanceLabel('1234.5'),
        'Balance left: USD 1,234.50',
      );
      expect(
        PrinterService.paymentBalanceLabel('0', estimated: true),
        'Balance left (estimated): USD 0.00',
      );
      expect(
        PrinterService.paymentBalanceLabel(null),
        'Balance left: Pending sync',
      );
    },
  );
}
