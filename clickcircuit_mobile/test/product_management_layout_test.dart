import 'package:clickcircuit_mobile/screens/product_management_screen.dart';
import 'package:clickcircuit_mobile/screens/product_stock_history_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_backend.dart';

void main() {
  const sizes = <Size>[
    Size(320, 640),
    Size(360, 740),
    Size(411, 891),
    Size(600, 960),
  ];

  for (final size in sizes) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'Product Management has no overflow at ${size.width}x${size.height} '
        'text scale $scale',
        (tester) => withFakeBackend(() async {
          setScreen(tester, size, textScale: scale);
          await tester.pumpWidget(
            testApp(const ProductManagementScreen(initialToken: 't')),
          );
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.text('Milk'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Deactivate'), findsWidgets);
          expect(tester.takeException(), isNull);

          await tester.scrollUntilVisible(
            find.text('Milk'),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          expect(tester.takeException(), isNull);
        }),
      );
    }
  }

  testWidgets(
    'Product actions are separate, tappable and do not overlap',
    (tester) => withFakeBackend(() async {
      setScreen(tester, const Size(320, 640));
      await tester.pumpWidget(
        testApp(const ProductManagementScreen(initialToken: 't')),
      );
      await tester.pumpAndSettle();

      final history = tester.getRect(find.text('Stock history').first);
      final edit = tester.getRect(find.text('Edit').first);
      final deactivate = tester.getRect(find.text('Deactivate').first);
      expect(history.overlaps(edit), isFalse);
      expect(edit.overlaps(deactivate), isFalse);
      expect(history.overlaps(deactivate), isFalse);

      for (final label in ['Stock history', 'Edit', 'Deactivate']) {
        final button = find.ancestor(
          of: find.text(label).first,
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        );
        expect(tester.getSize(button.first).height, greaterThanOrEqualTo(40));
      }
    }),
  );

  testWidgets(
    'Stock history action still opens the history screen',
    (tester) => withFakeBackend(() async {
      setScreen(tester, const Size(360, 740));
      await tester.pumpWidget(
        testApp(const ProductManagementScreen(initialToken: 't')),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Stock history').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stock history').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('Stock History'), findsWidgets);
      expect(find.byType(ProductStockHistoryScreen), findsOneWidget);
    }),
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'Edit opens a prefilled dialog and saves at text scale $scale',
      (tester) {
        final requests = <RecordedRequest>[];
        return withFakeBackend(() async {
          setScreen(tester, const Size(320, 640), textScale: scale);
          await tester.pumpWidget(
            testApp(const ProductManagementScreen(initialToken: 't')),
          );
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Edit'),
            100,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Edit').first);
          await tester.pumpAndSettle();

          expect(find.text('Edit product'), findsOneWidget);
          expect(find.text(longProductName), findsWidgets);
          await tester.tap(find.text('Save product'));
          await tester.pumpAndSettle();

          final patch = requests.where((r) => r.method == 'PATCH').toList();
          expect(patch, hasLength(1));
          expect(patch.single.path, endsWith('/inventory/products/p1/'));
          expect(patch.single.body, contains(longProductName));
          expect(find.text('Edit product'), findsNothing);
          expect(tester.takeException(), isNull);
        }, requests: requests);
      },
    );
  }

  testWidgets(
    'Deactivate asks for confirmation, cancel sends nothing, confirm posts',
    (tester) {
      final requests = <RecordedRequest>[];
      return withFakeBackend(() async {
        setScreen(tester, const Size(320, 640), textScale: 2.0);
        await tester.pumpWidget(
          testApp(const ProductManagementScreen(initialToken: 't')),
        );
        await tester.pumpAndSettle();
        bool deactivated() =>
            requests.any((r) => r.path.endsWith('/deactivate/'));

        await tester.scrollUntilVisible(
          find.text('Deactivate'),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Deactivate').first);
        await tester.pumpAndSettle();
        expect(find.text('Deactivate product?'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(deactivated(), isFalse);

        await tester.tap(find.text('Deactivate').first);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Deactivate'),
          ),
        );
        await tester.pumpAndSettle();
        final post = requests.where((r) => r.path.endsWith('/deactivate/'));
        expect(post, hasLength(1));
        expect(post.single.path, contains('/products/p1/'));
        expect(tester.takeException(), isNull);
      }, requests: requests);
    },
  );

  testWidgets(
    'Browsing Product Management preserves the search term',
    (tester) => withFakeBackend(() async {
      setScreen(tester, const Size(411, 891));
      await tester.pumpWidget(
        testApp(const ProductManagementScreen(initialToken: 't')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'Bread');
      await tester.pumpAndSettle();
      expect(find.text('Milk'), findsNothing);

      await tester.ensureVisible(find.text('Stock history').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stock history').first);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(field.controller!.text, 'Bread');
      expect(find.text('Bread'), findsWidgets);
      expect(find.text('Milk'), findsNothing);
    }),
  );
}
