import 'dart:convert';

import 'package:clickcircuit_mobile/screens/branch_manager_daily_figures.dart';
import 'package:clickcircuit_mobile/screens/daily_cash_accounts_screen.dart';
import 'package:clickcircuit_mobile/screens/product_management_screen.dart';
import 'package:clickcircuit_mobile/screens/product_stock_history_screen.dart';
import 'package:clickcircuit_mobile/screens/stock_transfers_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body) => http.Response(jsonEncode(body), 200);

void main() {
  testWidgets('stock history is paginated and marks incomplete coverage', (
    tester,
  ) async {
    var historyRequests = 0;
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: ProductStockHistoryScreen(
              token: 'test',
              productId: 'product-1',
              productName: 'Rice',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Sold 1 item'), findsOneWidget);
        expect(find.textContaining('History is incomplete'), findsOneWidget);
        await tester.tap(find.text('Load older movements'));
        await tester.pumpAndSettle();
        expect(find.text('Received 2 items'), findsOneWidget);
        expect(historyRequests, 2);
      },
      () => MockClient((request) async {
        if (request.url.path.contains('stock-history')) {
          historyRequests++;
          final older = request.url.queryParameters['offset'] == '1';
          return _json({
            'count': 2,
            'next_offset': older ? null : 1,
            'history_complete': false,
            'opening_balance_limitation':
                'Opening stock history is missing or cannot be verified.',
            'results': [
              {
                'id': older ? 'older' : 'newer',
                'description': older ? 'Received 2 items' : 'Sold 1 item',
                'movement_type_display': older ? 'Stock Received' : 'Sale',
                'quantity_change': older ? '2' : '-1',
                'quantity_after': older ? '3' : '1',
                'created_at': '2026-12-12T10:00:00Z',
                'branch_name': 'Main',
              },
            ],
          });
        }
        return _json({});
      }),
    );
  });

  testWidgets('product search filters by name without reloading', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var requests = 0;
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: ProductManagementScreen(initialToken: 'test'),
          ),
        );
        await tester.pumpAndSettle();
        final initialRequests = requests;
        final search = find.byType(TextField).first;
        await tester.enterText(search, 'rIcE');
        await tester.pumpAndSettle();
        expect(find.text('Rice'), findsOneWidget);
        expect(find.text('Soap'), findsNothing);
        await tester.enterText(search, 'missing');
        await tester.pumpAndSettle();
        expect(find.text('No products match your search.'), findsOneWidget);
        await tester.tap(find.byTooltip('Clear search'));
        await tester.pumpAndSettle();
        expect(find.text('Rice'), findsOneWidget);
        expect(find.text('Soap'), findsOneWidget);
        expect(requests, initialRequests);
      },
      () => MockClient((request) async {
        requests++;
        if (request.url.path.contains('daily-summary')) {
          return _json({'stock_cost_complete': true});
        }
        if (request.url.path.contains('branches')) {
          return _json({'branches': []});
        }
        if (request.url.path.contains('products')) {
          return _json({
            'results': [
              {'id': '1', 'name': 'Rice', 'sku': 'R', 'standard_price': '1'},
              {'id': '2', 'name': 'Soap', 'sku': 'S', 'standard_price': '2'},
            ],
          });
        }
        return _json({'results': []});
      }),
    );
  });

  testWidgets(
    'product stock values show incomplete costs without hiding selling value',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var complete = false;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(
              home: ProductManagementScreen(initialToken: 'test'),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Active products'), findsOneWidget);
          expect(find.text('Stock at cost'), findsOneWidget);
          expect(find.text('Stock at selling price'), findsOneWidget);
          expect(find.text('Potential gross profit'), findsOneWidget);
          expect(find.text('Incomplete'), findsNWidgets(2));
          expect(find.text('USD 1,234.50'), findsOneWidget);
          complete = true;
          await tester.tap(find.byTooltip('Refresh products'));
          await tester.pumpAndSettle();
          expect(find.text('USD 800.00'), findsOneWidget);
          expect(find.text('USD 434.50'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path.contains('daily-summary')) {
            return _json({
              'stock_cost_complete': complete,
              'stock_cost_value': complete ? '800.00' : null,
              'stock_selling_value': '1234.50',
              'stock_gross_profit': complete ? '434.50' : null,
            });
          }
          if (request.url.path.contains('branches')) {
            return _json({'branches': []});
          }
          return _json({'results': []});
        }),
      );
    },
  );

  testWidgets(
    'daily cash accounts drill into branch, teller, expenses and drawings',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: DailyCashAccountsScreen(token: 'test')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Net cash sales: USD 1,234.50'), findsOneWidget);
          await tester.tap(find.text('Main Branch'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Teller One'));
          await tester.pumpAndSettle();
          expect(find.text('Cash sales'), findsOneWidget);
          expect(find.text('USD 1,234.50'), findsOneWidget);
          await tester.tap(find.text('Expenses'));
          await tester.pumpAndSettle();
          expect(find.text('USD 12.30'), findsOneWidget);
          expect(find.text('Office supplies'), findsOneWidget);
          expect(find.text('Owner withdrawal'), findsNothing);
          await tester.pageBack();
          await tester.pumpAndSettle();
          await tester.tap(find.text('Drawings'));
          await tester.pumpAndSettle();
          expect(find.text('USD 50.00'), findsOneWidget);
          expect(find.text('Owner withdrawal'), findsOneWidget);
          expect(find.text('Office supplies'), findsNothing);
        },
        () => MockClient((request) async {
          if (request.url.path.endsWith('/1/')) {
            return _json({
              'teller': {'name': 'Teller One', 'branch_name': 'Main Branch'},
              'summary': {
                'cash_received': '2345',
                'net_cash_sales': '1234.5',
                'expenses': '12.3',
                'drawings': '50',
              },
              'cash_out_breakdown': [
                {
                  'time': '10:00',
                  'category': 'Expense',
                  'reason': 'Office supplies',
                  'amount': '12.3',
                },
                {
                  'time': '11:00',
                  'category': 'Drawing',
                  'reason': 'Owner withdrawal',
                  'amount': '50',
                },
              ],
            });
          }
          return _json({
            'branches': [
              {'id': 'b1', 'name': 'Main Branch', 'net_cash_sales': '1234.5'},
            ],
            'tellers': [
              {
                'teller_id': 1,
                'name': 'Teller One',
                'branch_id': 'b1',
                'net_cash_sales': '1234.5',
                'cashbox': '1234.5',
                'credit_sales': '0',
              },
            ],
            'totals': {'cashbox': '1234.5', 'credit_sales': '0'},
          });
        }),
      );
    },
  );

  testWidgets('daily net profit formats amounts and preserves incomplete', (
    tester,
  ) async {
    Object? netProfit = '-1234.5';
    await http.runWithClient(
      () async {
        Future<void> showFigures(String branchId) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: BranchManagerDailyFigures(
                    token: 'test',
                    branchId: branchId,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await showFigures('1');
        expect(find.text('USD -1,234.50'), findsOneWidget);
        netProfit = null;
        await showFigures('2');
        expect(find.text('Incomplete'), findsOneWidget);
        netProfit = 'invalid';
        await showFigures('3');
        expect(find.text('Unavailable'), findsOneWidget);
      },
      () => MockClient((request) async {
        if (request.url.path.contains('daily-summary')) {
          return _json({
            'net_profit': netProfit,
            'cash_sales_total': '0',
            'total_sales': '0',
          });
        }
        if (request.url.path.contains('daily-repayments')) {
          return _json({'total_repayments': '0'});
        }
        if (request.url.path.contains('cash-book')) {
          return _json({
            'cash_available_branches': [
              {'status': 'tracked', 'counted_cash': '0.00'},
            ],
          });
        }
        return _json({'creditors': []});
      }),
    );
  });

  testWidgets('stock transfer details display whole quantities and money', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1600, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(0.5)),
              child: StockTransfersScreen(token: 'test'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final transfer = find.text('TR-1 · Branch to Branch');
        await tester.ensureVisible(transfer);
        await tester.tap(transfer);
        await tester.pumpAndSettle();
        expect(find.text('1,235 × \$1.50 = \$1,851.75'), findsOneWidget);
      },
      () => MockClient((request) async {
        if (request.url.path.contains('stock-transfers')) {
          return _json({
            'results': [
              {
                'reference': 'TR-1',
                'transfer_type_display': 'Branch to Branch',
                'source_branch': 'A',
                'destination_branch': 'B',
                'product_count': 1,
                'performed_by': 'Owner',
                'total_cost': '1851.75',
                'items': [
                  {
                    'product_name': 'Product',
                    'quantity': '1234.500',
                    'unit_cost_price': '1.5',
                    'total_cost': '1851.75',
                  },
                ],
              },
            ],
          });
        }
        return _json({'branches': [], 'creditors': []});
      }),
    );
  });
}
