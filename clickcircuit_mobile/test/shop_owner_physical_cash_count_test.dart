import 'dart:async';
import 'dart:convert';

import 'package:clickcircuit_mobile/screens/shop_owner_dashboard.dart';
import 'package:clickcircuit_mobile/services/offline_store.dart';
import 'package:clickcircuit_mobile/services/transaction_sync_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_backend.dart';

class _Backend {
  final positions = <String, Map<String, dynamic>>{
    'b1': _position('b1', 'tracked', '1250.50'),
    'b2': _position('b2', 'tracked', '300.00'),
  };
  final branches = [
    for (final branch in fakeBranches) Map<String, dynamic>.of(branch),
  ];
  // A held Cash Book request is answered only once its completer completes.
  final holds = <String, Completer<void>>{};
  final cashBookBranches = <String?>[];
  bool cashBookFails = false;

  void setStatus(String id, String status) =>
      branches.firstWhere((b) => b['id'] == id)['status'] = status;

  static Map<String, dynamic> _position(
    String id,
    String status,
    String? counted,
  ) => {
    'branch_id': id,
    'status': status,
    'counted_cash': counted,
    'last_cash_count_at': counted == null ? null : '2026-12-10T08:05:00+00:00',
    // Must never be displayed.
    'cash_available_now': '9999.99',
  };

  void set(String id, String status, String? counted) =>
      positions[id] = _position(id, status, counted);

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    Object payload = <String, dynamic>{};
    var status = 200;
    if (path.endsWith('/cash-book/')) {
      final id = request.url.queryParameters['branch_id'];
      cashBookBranches.add(id);
      final hold = holds[id];
      // The response body is chosen when the request arrives, not when released.
      final body = {
        'cash_available_branches': [if (positions[id] != null) positions[id]],
      };
      if (hold != null) await hold.future;
      if (cashBookFails) {
        status = 500;
        payload = {'detail': 'boom'};
      } else {
        payload = body;
      }
    } else if (path.endsWith('/owners/dashboard/')) {
      payload = {'username': 'owner', 'shops': <Object>[]};
    } else if (path.endsWith('/sync-settings/')) {
      payload = {'sync_interval': 'manual'};
    } else if (path.endsWith('/owners/branches/')) {
      payload = {'branches': branches};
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
  Size size = const Size(800, 1600),
  double textScale = 1.0,
}) async {
  SharedPreferences.setMockInitialValues({});
  OfflineStore.testMemorySnapshots = {};
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  TransactionSyncService.pendingEventCountOverride = () async => 0;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity'),
    (_) async => <String>['wifi'],
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    (_) async => null,
  );
  addTearDown(() async {
    OfflineStore.testMemorySnapshots = null;
    debugDefaultTargetPlatformOverride = null;
    await TransactionSyncService.resetForTesting();
  });
  setScreen(tester, size, textScale: textScale);
  await http.runWithClient(() async {
    await tester.pumpWidget(
      testApp(const ShopOwnerDashboard(initialToken: 't')),
    );
    await _settle(tester);
  }, () => MockClient(backend.handle));
  addTearDown(() => tester.pumpWidget(const SizedBox()));
}

Future<void> _selectSecondBranch(WidgetTester tester, _Backend backend) =>
    http.runWithClient(() async {
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pump();
      await tester.tap(find.text('Second Branch').last);
      await _settle(tester);
    }, () => MockClient(backend.handle));

Future<void> _pullToRefresh(WidgetTester tester, _Backend backend) =>
    http.runWithClient(() async {
      await tester.fling(
        find.byType(ListView).first,
        const Offset(0, 400),
        1000,
      );
      await _settle(tester);
    }, () => MockClient(backend.handle));

Finder get _heading => find.text('Physical Cash Count', skipOffstage: false);

// Limits matches to the Physical Cash Count card; other cards share text.
Finder _inCard(String text) => find.descendant(
  of: find.ancestor(of: _heading, matching: find.byType(Card)),
  matching: find.textContaining(text, skipOffstage: false),
);

// The platform override must be cleared before the framework's own checks.
void _test(String name, Future<void> Function(WidgetTester) body) {
  testWidgets(name, (tester) async {
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void main() {
  _test('shows the recorded Cash Book count with its date and time', (
    tester,
  ) async {
    final backend = _Backend();
    await _pump(tester, backend);

    expect(_heading, findsOneWidget);
    expect(
      find.text('Last recorded count from Cash Book', skipOffstage: false),
      findsOneWidget,
    );
    expect(_inCard('USD 1,250.50'), findsOneWidget);
    expect(_inCard('Counted 10/12/2026'), findsOneWidget);
    expect(find.textContaining('9,999.99', skipOffstage: false), findsNothing);
    expect(backend.cashBookBranches, ['b1']);
  });

  _test('a recorded zero count is shown as zero', (tester) async {
    await _pump(tester, _Backend()..set('b1', 'tracked', '0.00'));
    expect(_inCard('USD 0.00'), findsOneWidget);
  });

  _test('no recorded count shows No count recorded', (tester) async {
    await _pump(tester, _Backend()..set('b1', 'not_counted', null));
    expect(_inCard('No count recorded'), findsOneWidget);
    expect(_inCard('USD'), findsNothing);
    expect(_inCard('Counted '), findsNothing);
  });

  _test('selecting a branch shows only that branch count', (tester) async {
    final backend = _Backend();
    await _pump(tester, backend);

    await http.runWithClient(() async {
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pump();
      await tester.tap(find.text('Second Branch').last);
      await _settle(tester);
    }, () => MockClient(backend.handle));

    expect(_inCard('USD 300.00'), findsOneWidget);
    expect(_inCard('USD 1,250.50'), findsNothing);
    expect(backend.cashBookBranches, ['b1', 'b2']);
  });

  _test('pull to refresh reloads the count', (tester) async {
    final backend = _Backend();
    await _pump(tester, backend);

    backend.set('b1', 'tracked', '800.00');
    await http.runWithClient(() async {
      await tester.fling(
        find.byType(ListView).first,
        const Offset(0, 400),
        1000,
      );
      await _settle(tester);
    }, () => MockClient(backend.handle));

    expect(_inCard('USD 800.00'), findsOneWidget);
    expect(_inCard('USD 1,250.50'), findsNothing);
  });

  _test('an unverified Cash Book record is unavailable and shows no amount', (
    tester,
  ) async {
    await _pump(
      tester,
      _Backend()..set('b1', 'incomplete_unverified_time', '777.00'),
    );
    expect(_inCard('Unavailable'), findsOneWidget);
    expect(_inCard('777.00'), findsNothing);
    expect(_inCard('USD'), findsNothing);
    expect(_inCard('Counted '), findsNothing);
  });

  _test('renders without overflow at 320px wide and 1.6x text', (tester) async {
    await _pump(tester, _Backend(), size: const Size(320, 640), textScale: 1.6);
    expect(_inCard('USD 1,250.50'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  _test('a selected branch that becomes inactive falls back to an active one', (
    tester,
  ) async {
    final backend = _Backend();
    await _pump(tester, backend);
    await _selectSecondBranch(tester, backend);
    expect(_inCard('USD 300.00'), findsOneWidget);

    backend.setStatus('b2', 'suspended');
    await _pullToRefresh(tester, backend);

    expect(tester.takeException(), isNull);
    expect(_inCard('USD 1,250.50'), findsOneWidget);
    expect(_inCard('USD 300.00'), findsNothing);
    expect(backend.cashBookBranches.last, 'b1');
    // One active branch remains, so there is no dropdown to hold a stale value.
    expect(find.byType(DropdownButton<String>), findsNothing);
  });

  _test('no active branches leaves no old count and no dropdown value', (
    tester,
  ) async {
    final backend = _Backend();
    await _pump(tester, backend);
    await _selectSecondBranch(tester, backend);

    backend.setStatus('b1', 'suspended');
    backend.setStatus('b2', 'closed');
    final requestsBefore = backend.cashBookBranches.length;
    await _pullToRefresh(tester, backend);

    expect(tester.takeException(), isNull);
    expect(_inCard('Unavailable'), findsOneWidget);
    expect(_inCard('USD'), findsNothing);
    expect(_inCard('Counted '), findsNothing);
    expect(find.byType(DropdownButton<String>), findsNothing);
    expect(backend.cashBookBranches.length, requestsBefore);
  });

  _test('a late response for a previous branch cannot overwrite the count', (
    tester,
  ) async {
    final backend = _Backend();
    await _pump(tester, backend);

    // Refresh re-requests b1 and holds the response.
    final hold = backend.holds['b1'] = Completer<void>();
    backend.set('b1', 'tracked', '999.00');
    await _pullToRefresh(tester, backend);
    await _selectSecondBranch(tester, backend);
    expect(_inCard('USD 300.00'), findsOneWidget);

    hold.complete();
    await http.runWithClient(
      () => _settle(tester),
      () => MockClient(backend.handle),
    );

    expect(_inCard('USD 300.00'), findsOneWidget);
    expect(_inCard('999.00'), findsNothing);
  });

  _test('a failed Cash Book request is unavailable, not zero', (tester) async {
    await _pump(tester, _Backend()..cashBookFails = true);
    expect(_inCard('Unavailable'), findsOneWidget);
    expect(_inCard('USD 0.00'), findsNothing);
  });
}
