import 'dart:convert';

import 'package:clickcircuit_mobile/app_theme.dart';
import 'package:clickcircuit_mobile/screens/branch_manager_daily_figures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fake_backend.dart';

class _Backend {
  Map<String, dynamic> cashBook = _cashBook('tracked', '1250.50');
  bool cashBookFails = false;
  final cashBookBranches = <String?>[];
  int cashBookCalls = 0;

  static Map<String, dynamic> _cashBook(String status, String? counted) => {
    'cash_available_branches': [
      {
        'branch_id': 'b1',
        'status': status,
        'counted_cash': counted,
        // Deliberately different from the count: must never be displayed.
        'cash_available_now': '9999.99',
      },
    ],
  };

  void setCount(String status, String? counted) =>
      cashBook = _cashBook(status, counted);

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    Object payload;
    var status = 200;
    if (path.endsWith('/cash-book/')) {
      cashBookCalls++;
      cashBookBranches.add(request.url.queryParameters['branch_id']);
      if (cashBookFails) {
        status = 500;
        payload = {'detail': 'boom'};
      } else {
        payload = cashBook;
      }
    } else if (path.endsWith('/daily-summary/')) {
      payload = {
        'cash_sales_total': '100.00',
        'total_sales': '150.00',
        'transaction_count': 3,
        'expense_total': '20.00',
        'drawing_total': '5.00',
        'net_profit': '25.00',
        'profit_data_complete': true,
      };
    } else if (path.contains('repayments')) {
      payload = {'total_repayments': '40.00', 'payment_count': 2};
    } else if (path.contains('creditors')) {
      payload = {
        'creditors': [
          {'outstanding_balance': '75.00'},
        ],
      };
    } else {
      payload = <String, dynamic>{};
    }
    return http.Response(
      jsonEncode(payload),
      status,
      headers: {'content-type': 'application/json'},
    );
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Backend backend, {
  ThemeMode mode = ThemeMode.light,
  Size size = const Size(360, 640),
  double textScale = 1.0,
  String branchId = 'b1',
}) async {
  setScreen(tester, size, textScale: textScale);
  await http.runWithClient(() async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        darkTheme: buildAppDarkTheme(),
        themeMode: mode,
        builder: applyTextScalePolicy,
        home: Scaffold(
          body: SingleChildScrollView(
            child: BranchManagerDailyFigures(token: 't', branchId: branchId),
          ),
        ),
      ),
    );
    await _settle(tester);
  }, () => MockClient(backend.handle));
}

Future<void> _refresh(WidgetTester tester, _Backend backend) async {
  await http.runWithClient(() async {
    await tester.tap(find.byTooltip('Refresh daily summary'));
    await _settle(tester);
  }, () => MockClient(backend.handle));
}

void main() {
  testWidgets('shows the Cash Book count under Today\'s Summary', (
    tester,
  ) async {
    final backend = _Backend();
    await _pump(tester, backend);

    expect(find.text("Today's Summary"), findsOneWidget);
    final heading = find.text('Physical Cash Count');
    await tester.scrollUntilVisible(
      heading,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(heading, findsOneWidget);
    expect(find.text('Last recorded count from Cash Book'), findsOneWidget);
    expect(find.text('USD 1,250.50'), findsOneWidget);
    // Never the cash-available figure.
    expect(find.textContaining('9,999.99'), findsNothing);
    expect(backend.cashBookBranches, ['b1']);
  });

  testWidgets('refresh shows an updated Cash Book count and leaves other '
      'figures unchanged', (tester) async {
    final backend = _Backend();
    await _pump(tester, backend);
    expect(find.text('USD 1,250.50', skipOffstage: false), findsOneWidget);
    expect(find.text('USD 100.00', skipOffstage: false), findsOneWidget);

    backend.setCount('tracked', '800.00');
    await _refresh(tester, backend);

    expect(find.text('USD 800.00', skipOffstage: false), findsOneWidget);
    expect(find.text('USD 1,250.50', skipOffstage: false), findsNothing);
    // Existing figures: cash sales, credit sales, repayments, creditors,
    // expenses, drawings and net profit.
    for (final text in [
      'USD 100.00',
      'USD 50.00',
      'USD 40.00',
      'USD 75.00',
      'USD 20.00',
      'USD 5.00',
      'USD 25.00',
    ]) {
      expect(find.text(text, skipOffstage: false), findsWidgets, reason: text);
    }
  });

  testWidgets('a recorded zero count is shown as zero', (tester) async {
    final backend = _Backend()..setCount('tracked', '0.00');
    await _pump(tester, backend);
    expect(find.text('USD 0.00', skipOffstage: false), findsOneWidget);
  });

  testWidgets('no recorded count is not shown as zero', (tester) async {
    final backend = _Backend()..setCount('not_counted', null);
    await _pump(tester, backend);
    expect(find.text('No count recorded', skipOffstage: false), findsOneWidget);
  });

  testWidgets('unverified Cash Book records show unavailable', (tester) async {
    final backend = _Backend()..setCount('incomplete_unverified_time', null);
    await _pump(tester, backend);
    expect(find.text('Unavailable', skipOffstage: false), findsOneWidget);
  });

  testWidgets('API failure does not fabricate or keep a stale count', (
    tester,
  ) async {
    final backend = _Backend();
    await _pump(tester, backend);
    expect(find.text('USD 1,250.50', skipOffstage: false), findsOneWidget);

    backend.cashBookFails = true;
    await _refresh(tester, backend);

    expect(find.text('USD 1,250.50', skipOffstage: false), findsNothing);
    expect(find.text('USD 0.00', skipOffstage: false), findsNothing);
    expect(find.text('Unable to load', skipOffstage: false), findsOneWidget);
    // Other cards still load.
    expect(find.text('USD 100.00', skipOffstage: false), findsOneWidget);
  });

  testWidgets('requests the Cash Book for the given branch', (tester) async {
    final backend = _Backend();
    await _pump(tester, backend, branchId: 'branch-xyz');
    expect(backend.cashBookBranches, ['branch-xyz']);
  });

  for (final mode in ThemeMode.values.where((m) => m != ThemeMode.system)) {
    testWidgets('renders without overflow on a small screen ($mode)', (
      tester,
    ) async {
      final backend = _Backend();
      await _pump(
        tester,
        backend,
        mode: mode,
        size: const Size(320, 568),
        textScale: 1.6,
      );
      expect(find.text('Physical Cash Count', skipOffstage: false), findsOne);
      expect(tester.takeException(), isNull);
    });
  }
}
