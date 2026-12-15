import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clickcircuit_mobile/app_theme.dart';

const longProductName =
    'Premium Extra Long Product Name For Overflow Verification 5 Litre Bottle';

final fakeProducts = [
  {
    'id': 'p1',
    'name': longProductName,
    'sku': 'SKU-LONG-0001',
    'barcode': '600123456789',
    'category': 'Beverages and household supplies',
    'standard_price': '1250.50',
    'cost_price': '1000.00',
    'active': true,
  },
  {
    'id': 'p2',
    'name': 'Bread',
    'sku': 'BRD',
    'standard_price': '2.00',
    'cost_price': '1.00',
    'active': true,
  },
  {
    'id': 'p3',
    'name': 'Milk',
    'sku': 'MLK',
    'standard_price': '3.00',
    'cost_price': '2.00',
    'active': true,
  },
];

final fakeBranches = [
  {
    'id': 'b1',
    'name': 'Main Branch With A Rather Long Name',
    'status': 'active',
  },
  {'id': 'b2', 'name': 'Second Branch', 'status': 'active'},
];

final fakeStock = [
  for (final product in fakeProducts)
    for (final branch in fakeBranches)
      {
        'product': product['id'],
        'branch': branch['id'],
        'product_id': product['id'],
        'branch_id': branch['id'],
        'quantity': '10',
      },
];

class RecordedRequest {
  final String method;
  final String path;
  final String body;

  RecordedRequest(this.method, this.path, this.body);
}

/// Runs [body] with every package:http call answered by an in-memory backend.
Future<T> withFakeBackend<T>(
  Future<T> Function() body, {
  List<RecordedRequest>? requests,
}) {
  return http.runWithClient(
    body,
    () => MockClient((request) async {
      requests?.add(
        RecordedRequest(request.method, request.url.path, request.body),
      );
      final path = request.url.path;
      Object payload;
      if (path.endsWith('/inventory/products/')) {
        payload = {'results': fakeProducts};
      } else if (path.endsWith('/owners/branches/')) {
        payload = {'branches': fakeBranches};
      } else if (path.endsWith('/inventory/stock/')) {
        payload = {'results': fakeStock};
      } else if (path.endsWith('/stock-transfers/') &&
          request.method == 'POST') {
        payload = {
          'transfer': {'reference': 'TR-1'},
        };
      } else {
        payload = <String, dynamic>{};
      }
      return http.Response(
        jsonEncode(payload),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
}

/// Wraps [child] in an app configured like production (theme + text policy).
Widget testApp(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  builder: applyTextScalePolicy,
  home: child,
);

void setScreen(
  WidgetTester tester,
  Size logicalSize, {
  double textScale = 1.0,
}) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = logicalSize;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });
}
