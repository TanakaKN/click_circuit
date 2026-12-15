import 'dart:convert';

import 'package:clickcircuit_mobile/screens/branch_manager_pos_screen.dart';
import 'package:clickcircuit_mobile/screens/branch_stock_receiving_screen.dart';
import 'package:clickcircuit_mobile/screens/stock_transfers_screen.dart';
import 'package:clickcircuit_mobile/services/branch_manager_pos_catalogue.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_backend.dart';

String searchText(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField).first).controller!.text;

Future<void> pickDropdownItem(
  WidgetTester tester,
  Finder dropdown,
  String label,
) async {
  await tester.ensureVisible(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

const items = [
  PosCatalogueItem(
    id: 'p2',
    name: 'Bread',
    sku: 'BRD',
    barcode: '',
    availableQuantity: 10,
    unitPrice: 2,
  ),
  PosCatalogueItem(
    id: 'p3',
    name: 'Milk',
    sku: 'MLK',
    barcode: '',
    availableQuantity: 10,
    unitPrice: 3,
  ),
];

void main() {
  testWidgets(
    'Stock transfer rejects duplicates, keeps lines and submits every product',
    (tester) async {
      final requests = <RecordedRequest>[];
      await withFakeBackend(() async {
        setScreen(tester, const Size(411, 891));
        await tester.pumpWidget(
          testApp(
            const NewStockTransferScreen(
              token: 't',
              branches: [
                {'id': 'b1', 'name': 'Main'},
                {'id': 'b2', 'name': 'Second'},
              ],
              creditors: [],
            ),
          ),
        );
        await tester.pumpAndSettle();
        final searchField = find.widgetWithText(
          TextField,
          'Search products by name, SKU or barcode',
        );
        final productDropdown = find.widgetWithText(
          DropdownButtonFormField<String>,
          'Product',
        );

        Future<void> addProduct(String search, String label, String qty) async {
          await tester.enterText(searchField, search);
          await tester.pumpAndSettle();
          await pickDropdownItem(tester, productDropdown, label);
          await tester.enterText(
            find.widgetWithText(TextField, 'Quantity'),
            qty,
          );
          await tester.ensureVisible(find.text('Add product'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Add product'));
          await tester.pumpAndSettle();
        }

        await addProduct('bre', 'Bread · 10 available', '3');
        await addProduct('milk', 'Milk · 10 available', '2');
        expect(find.textContaining('Qty 3'), findsOneWidget);
        expect(find.textContaining('Qty 2'), findsOneWidget);

        await addProduct('bre', 'Bread · 10 available', '1');
        expect(
          find.text('Each product may only be added once.'),
          findsOneWidget,
        );
        expect(find.textContaining('Qty 3'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Review and transfer'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Review and transfer'));
        await tester.pumpAndSettle();
        expect(find.text('Confirm Transfer'), findsNothing);

        await pickDropdownItem(
          tester,
          find.widgetWithText(
            DropdownButtonFormField<String>,
            'Destination branch',
          ),
          'Second',
        );
        await tester.scrollUntilVisible(
          find.text('Review and transfer'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Review and transfer'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm Transfer'));
        await tester.pumpAndSettle();
      }, requests: requests);

      final post = requests.singleWhere(
        (r) => r.method == 'POST' && r.path.endsWith('/stock-transfers/'),
      );
      final body = jsonDecode(post.body) as Map<String, dynamic>;
      expect(body['source_branch_id'], 'b1');
      expect(body['destination_branch_id'], 'b2');
      expect(body['items'], [
        {'product_id': 'p2', 'quantity': '3'},
        {'product_id': 'p3', 'quantity': '2'},
      ]);
    },
  );

  testWidgets(
    'POS payment panel has no overflow on a small screen with large text',
    (tester) async {
      setScreen(tester, const Size(320, 640), textScale: 2.0);
      await tester.pumpWidget(
        testApp(
          BranchManagerPosScreen(
            token: 't',
            branchId: 'b1',
            catalogueLoader: () async => items,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'bre');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Bread'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('POS clears the search after a product is added to the cart', (
    tester,
  ) async {
    setScreen(tester, const Size(411, 891));
    await tester.pumpWidget(
      testApp(
        BranchManagerPosScreen(
          token: 't',
          branchId: 'b1',
          catalogueLoader: () async => items,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'bre');
    await tester.pumpAndSettle();
    expect(find.text('Milk'), findsNothing);

    await tester.tap(find.widgetWithText(ListTile, 'Bread'));
    await tester.pumpAndSettle();

    expect(searchText(tester), isEmpty);
    expect(find.text('Items: 1'), findsOneWidget);

    // Second search/selection leaves the first cart line intact.
    await tester.enterText(find.byType(TextField).first, 'milk');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Milk'));
    await tester.pumpAndSettle();

    expect(searchText(tester), isEmpty);
    expect(find.text('Items: 2'), findsOneWidget);
    expect(find.text('Bread'), findsOneWidget);
    expect(find.text('Milk'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('POS keeps the search when the product cannot be added', (
    tester,
  ) async {
    setScreen(tester, const Size(411, 891));
    const soldOut = PosCatalogueItem(
      id: 'p9',
      name: 'Eggs',
      sku: 'EGG',
      barcode: '',
      availableQuantity: -2,
      unitPrice: 1,
    );
    await tester.pumpWidget(
      testApp(
        BranchManagerPosScreen(
          token: 't',
          branchId: 'b1',
          catalogueLoader: () async => [soldOut],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'egg');
    await tester.pumpAndSettle();
    expect(searchText(tester), 'egg');
    expect(find.text('Items: 0'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Stock receiving clears the search after selection and keeps the '
    'selection and quantity',
    (tester) => withFakeBackend(() async {
      setScreen(tester, const Size(411, 891));
      await tester.pumpWidget(
        testApp(
          const BranchStockReceivingScreen(
            token: 't',
            branchId: 'b1',
            branchName: 'Main',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).at(1), '5');
      await tester.enterText(find.byType(TextField).first, 'bre');
      await tester.pumpAndSettle();

      await pickDropdownItem(
        tester,
        find.byType(DropdownButtonFormField<String>),
        'Bread (BRD)',
      );

      expect(searchText(tester), isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField).at(1)).controller!.text,
        '5',
      );
      expect(
        find.descendant(
          of: find.byType(DropdownButtonFormField<String>),
          matching: find.text('Bread (BRD)'),
        ),
        findsOneWidget,
      );

      // The search resets to the full list so the next product can be found.
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      expect(find.text('Milk (MLK)'), findsOneWidget);
    }),
  );

  testWidgets(
    'Stock receiving keeps the selected product when a later search '
    'excludes it',
    (tester) => withFakeBackend(() async {
      setScreen(tester, const Size(411, 891));
      await tester.pumpWidget(
        testApp(
          const BranchStockReceivingScreen(
            token: 't',
            branchId: 'b1',
            branchName: 'Main',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await pickDropdownItem(
        tester,
        find.byType(DropdownButtonFormField<String>),
        'Bread (BRD)',
      );
      await tester.enterText(find.byType(TextField).first, 'milk');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Bread (BRD)'), findsOneWidget);
    }),
  );

  testWidgets(
    'Stock transfer clears the search after selection and keeps the '
    'product, quantity and added items',
    (tester) => withFakeBackend(() async {
      setScreen(tester, const Size(411, 891));
      await tester.pumpWidget(
        testApp(
          const NewStockTransferScreen(
            token: 't',
            branches: [
              {'id': 'b1', 'name': 'Main'},
              {'id': 'b2', 'name': 'Second'},
            ],
            creditors: [],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final searchField = find.widgetWithText(
        TextField,
        'Search products by name, SKU or barcode',
      );
      TextEditingController search() =>
          tester.widget<TextField>(searchField).controller!;

      await tester.enterText(searchField, 'bre');
      await tester.pumpAndSettle();
      await pickDropdownItem(
        tester,
        find.widgetWithText(DropdownButtonFormField<String>, 'Product'),
        'Bread · 10 available',
      );
      expect(search().text, isEmpty);

      await tester.enterText(find.widgetWithText(TextField, 'Quantity'), '3');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add product'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Qty 3'), findsOneWidget);

      // Next product: search, select, and the added line remains.
      await tester.enterText(searchField, 'milk');
      await tester.pumpAndSettle();
      await pickDropdownItem(
        tester,
        find.widgetWithText(DropdownButtonFormField<String>, 'Product'),
        'Milk · 10 available',
      );
      expect(search().text, isEmpty);
      expect(find.textContaining('Qty 3'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }),
  );
}
