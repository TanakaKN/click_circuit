import 'dart:convert';

import 'package:clickcircuit_mobile/app_colors.dart';
import 'package:clickcircuit_mobile/app_theme.dart';
import 'package:clickcircuit_mobile/screens/business_reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fake_backend.dart';

Map<String, dynamic> _report({
  int fallback = 7,
  int legacy = 2,
  int unverified = 0,
  String status = 'incomplete',
}) => {
  'summary': {
    'total_sales': '1234567.89',
    'transaction_count': 12,
    'cost_total': '500.00',
    'gross_profit': '700.00',
    'expense_total': '100.00',
    'drawing_total': '50.00',
    'creditor_repayments': '9876543.21',
    'creditor_payment_reversals': '10.00',
    'creditor_repayments_net': '9876533.21',
    'net_profit': '550.00',
    'profit_data_complete': true,
  },
  'transaction_time_integrity': {
    'status': status,
    'server_recorded_fallback_count': fallback,
    'legacy_server_recorded_count': legacy,
    'unverified_count': unverified,
    'server_acceptance_count': 0,
  },
};

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpReports(
  WidgetTester tester,
  Map<String, dynamic> report, {
  ThemeMode mode = ThemeMode.light,
  Size size = const Size(411, 800),
  double textScale = 1.0,
  bool policy = true,
}) async {
  setScreen(tester, size, textScale: textScale);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildAppDarkTheme(),
      themeMode: mode,
      builder: policy ? applyTextScalePolicy : null,
      home: const Scaffold(body: BusinessReportsScreen(token: 't')),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await _settle(tester);
}

Future<void> _withReport(
  Map<String, dynamic> report,
  Future<void> Function() body,
) => http.runWithClient(
  body,
  () => MockClient((request) async {
    final path = request.url.path;
    Object payload = <String, dynamic>{};
    if (path.endsWith('/business-report/')) payload = report;
    if (path.endsWith('/daily-summary/')) {
      payload = {'cash_available_status': 'tracked', 'cash_available_now': 10};
    }
    return http.Response(
      jsonEncode(payload),
      200,
      headers: {'content-type': 'application/json'},
    );
  }),
);

void main() {
  const gross = 'Creditor repayments (gross)';

  for (final size in const [
    Size(320, 640),
    Size(360, 740),
    Size(411, 800),
    Size(800, 1000),
  ]) {
    for (final scale in const [1.0, 1.15, 2.0]) {
      testWidgets('summary cards fit at ${size.width}px, text scale $scale', (
        tester,
      ) async {
        await _withReport(_report(), () async {
          await _pumpReports(tester, _report(), size: size, textScale: scale);
          expect(tester.takeException(), isNull);
          final label = find.text(gross);
          await tester.scrollUntilVisible(
            label,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(label, findsOneWidget);
          // The full, unclipped amount is present as one text widget.
          expect(find.textContaining('9,876,543.21'), findsWidgets);
          expect(tester.takeException(), isNull);
        });
      });
    }
  }

  testWidgets('cards use two columns normally and one on narrow screens', (
    tester,
  ) async {
    await _withReport(_report(), () async {
      await _pumpReports(tester, _report());
      await tester.scrollUntilVisible(
        find.text('Sales'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      final salesX = tester.getTopLeft(find.text('Sales')).dx;
      final txX = tester.getTopLeft(find.text('Transactions')).dx;
      expect(txX, greaterThan(salesX + 50), reason: 'two columns at 411px');
      await tester.pumpWidget(const SizedBox());

      await _pumpReports(tester, _report(), size: const Size(280, 640));
      final salesX2 = tester.getTopLeft(find.text('Sales')).dx;
      final txX2 = tester.getTopLeft(find.text('Transactions')).dx;
      expect(txX2, salesX2, reason: 'single column at 280px');
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('cards survive unclamped 2.0x text and wrap long labels', (
    tester,
  ) async {
    await _withReport(_report(), () async {
      await _pumpReports(
        tester,
        _report(),
        size: const Size(360, 740),
        textScale: 2.0,
        policy: false,
      );
      await tester.scrollUntilVisible(
        find.text(gross),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(gross), findsOneWidget);
      expect(find.text('USD 9,876,543.21'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('live cash explanation stays visible', (tester) async {
    await _withReport(_report(), () async {
      await _pumpReports(tester, _report());
      await tester.scrollUntilVisible(
        find.textContaining('not affected by the report date filter'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.textContaining('not affected by the report date filter'),
        findsOneWidget,
      );
    });
  });

  testWidgets('notice collapses/expands and shows the dynamic count', (
    tester,
  ) async {
    final report = _report(fallback: 41, legacy: 3, unverified: 5);
    await _withReport(report, () async {
      await _pumpReports(tester, report, size: const Size(320, 640));
      final row = find.text('Financial record information');
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('44 record(s)'), findsNothing);

      await tester.tap(row);
      await _settle(tester);
      expect(find.textContaining('44 record(s)'), findsOneWidget);
      expect(find.textContaining('5 '), findsWidgets);
      expect(find.textContaining('111'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(row);
      await _settle(tester);
      expect(find.textContaining('44 record(s)'), findsNothing);
    });
  });

  testWidgets('notice is hidden when timestamps are complete', (tester) async {
    final report = _report(fallback: 0, legacy: 0, status: 'complete');
    await _withReport(report, () async {
      await _pumpReports(tester, report);
      expect(find.text('Financial record information'), findsNothing);
    });
  });

  testWidgets('notice is neutral and readable in dark mode', (tester) async {
    final report = _report();
    await _withReport(report, () async {
      await _pumpReports(tester, report, mode: ThemeMode.dark);
      final row = find.text('Financial record information');
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(row);
      await _settle(tester);
      final colors = tester.element(row).appColors;
      expect(colors, same(AppColors.dark));
      final text = tester.widget<Text>(row);
      final background = colors.surfaceAlt;
      final foreground = text.style?.color ?? colors.ink;
      double lum(Color c) => c.computeLuminance();
      final hi = lum(foreground) > lum(background) ? foreground : background;
      final lo = hi == foreground ? background : foreground;
      final contrast = (lum(hi) + 0.05) / (lum(lo) + 0.05);
      expect(contrast, greaterThan(4.5));
      expect(colors.warning, isNot(colors.surfaceAlt));
      expect(tester.takeException(), isNull);
    });
  });
}
