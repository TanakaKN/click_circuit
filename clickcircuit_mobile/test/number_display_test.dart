import 'dart:convert';

import 'package:clickcircuit_mobile/screens/branch_manager_daily_figures.dart';
import 'package:clickcircuit_mobile/screens/daily_cash_accounts_screen.dart';
import 'package:clickcircuit_mobile/screens/stock_transfers_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body) => http.Response(jsonEncode(body), 200);

void main() {
  testWidgets('daily cash accounts format summary and detail amounts', (
    tester,
  ) async {
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          const MaterialApp(
            home: DailyCashAccountsScreen(
              token: 'test',
              branchId: '1',
              allowBranchSelection: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('USD 1,234.50'), findsWidgets);

        await tester.tap(find.text('Teller One'));
        await tester.pumpAndSettle();
        expect(find.text('USD 2,345.00'), findsOneWidget);
        expect(find.text('USD 12.30'), findsOneWidget);
      },
      () => MockClient((request) async {
        if (request.url.path.endsWith('/1/')) {
          return _json({
            'teller': {'name': 'Teller One'},
            'summary': {'cash_received': '2345'},
            'cash_out_breakdown': [
              {'time': '10:00', 'category': 'Expense', 'amount': '12.3'},
            ],
          });
        }
        return _json({
          'branches': [],
          'tellers': [
            {
              'teller_id': 1,
              'name': 'Teller One',
              'cashbox': '1234.5',
              'credit_sales': '0',
            },
          ],
          'totals': {'cashbox': '1234.5', 'credit_sales': '0'},
        });
      }),
    );
  });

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
