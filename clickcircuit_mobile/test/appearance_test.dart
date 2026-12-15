import 'package:clickcircuit_mobile/app_colors.dart';
import 'package:clickcircuit_mobile/app_theme.dart';
import 'package:clickcircuit_mobile/main.dart';
import 'package:clickcircuit_mobile/screens/appearance_selector.dart';
import 'package:clickcircuit_mobile/screens/branch_stock_receiving_screen.dart';
import 'package:clickcircuit_mobile/screens/product_management_screen.dart';
import 'package:clickcircuit_mobile/screens/stock_transfers_screen.dart';
import 'package:clickcircuit_mobile/services/appearance_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_backend.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'signed-out and Teller sessions are Light and cannot enable Dark',
    () async {
      final c = AppearanceController();
      expect(c.mode, ThemeMode.light);
      expect(c.canChange, isFalse);
      await c.setOwnerMode(ThemeMode.dark);
      expect(c.mode, ThemeMode.light);

      await c.startSession(isShopOwner: false, username: 'teller1');
      expect(c.canChange, isFalse);
      await c.setOwnerMode(ThemeMode.dark);
      expect(c.mode, ThemeMode.light);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    },
  );

  test('owner can choose Light and Dark and the choice persists', () async {
    final c = AppearanceController();
    await c.startSession(isShopOwner: true, username: 'Owner');
    expect(c.canChange, isTrue);
    expect(c.mode, ThemeMode.light);

    await c.setOwnerMode(ThemeMode.dark);
    expect(c.mode, ThemeMode.dark);
    await c.setOwnerMode(ThemeMode.light);
    expect(c.mode, ThemeMode.light);
    await c.setOwnerMode(ThemeMode.dark);

    // A brand new controller simulates closing and reopening the app.
    final reopened = AppearanceController();
    expect(reopened.mode, ThemeMode.light, reason: 'Light until login');
    await reopened.startSession(isShopOwner: true, username: 'owner');
    expect(reopened.mode, ThemeMode.dark, reason: 'restored on login');
  });

  test('account switching never leaks Dark mode', () async {
    final c = AppearanceController();
    await c.startSession(isShopOwner: true, username: 'ownerA');
    await c.setOwnerMode(ThemeMode.dark);

    c.endSession(); // logout
    expect(c.mode, ThemeMode.light);

    await c.startSession(isShopOwner: false, username: 'ownerA');
    expect(c.mode, ThemeMode.light, reason: 'same name as Teller stays Light');

    c.endSession();
    await c.startSession(isShopOwner: true, username: 'ownerB');
    expect(c.mode, ThemeMode.light, reason: 'other owner has no preference');
    await c.setOwnerMode(ThemeMode.light);

    c.endSession();
    await c.startSession(isShopOwner: true, username: 'ownerA');
    expect(c.mode, ThemeMode.dark, reason: 'owner A preference restored');
  });

  test('a stale owner read cannot override a newer Teller session', () async {
    SharedPreferences.setMockInitialValues({'appearance.owner.owner': 'dark'});
    final c = AppearanceController();
    final pending = c.startSession(isShopOwner: true, username: 'owner');
    await c.startSession(isShopOwner: false, username: 'teller');
    await pending;
    expect(c.mode, ThemeMode.light);
    expect(c.canChange, isFalse);
  });

  test(
    'preference is keyed by user id, so a username change keeps it',
    () async {
      final c = AppearanceController();
      await c.startSession(isShopOwner: true, username: 'owner', userId: '7');
      await c.setOwnerMode(ThemeMode.dark);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appearance.owner.id.7'), 'dark');
      expect(prefs.getString('appearance.owner.owner'), isNull);

      c.endSession();
      // Same id after the owner renamed the account.
      await c.startSession(isShopOwner: true, username: 'renamed', userId: '7');
      expect(c.mode, ThemeMode.dark);
    },
  );

  test('two owners reusing a username never share a preference', () async {
    final c = AppearanceController();
    await c.startSession(isShopOwner: true, username: 'owner', userId: '7');
    await c.setOwnerMode(ThemeMode.dark);
    c.endSession();

    await c.startSession(isShopOwner: true, username: 'owner', userId: '8');
    expect(c.mode, ThemeMode.light);
    await c.setOwnerMode(ThemeMode.light);
    c.endSession();

    await c.startSession(isShopOwner: true, username: 'other', userId: '7');
    expect(c.mode, ThemeMode.dark);
  });

  test('a legacy username preference migrates to the user id', () async {
    SharedPreferences.setMockInitialValues({'appearance.owner.owner': 'dark'});
    final c = AppearanceController();
    await c.startSession(isShopOwner: true, username: 'Owner', userId: '7');
    expect(c.mode, ThemeMode.dark);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('appearance.owner.id.7'), 'dark');
    expect(prefs.getString('appearance.owner.owner'), isNull);
  });

  test(
    'offline login (no id) resolves the id from the last online login',
    () async {
      final c = AppearanceController();
      await c.startSession(isShopOwner: true, username: 'owner', userId: '7');
      await c.setOwnerMode(ThemeMode.dark);
      c.endSession();

      await c.startSession(isShopOwner: true, username: 'owner');
      expect(c.mode, ThemeMode.dark);
      await c.setOwnerMode(ThemeMode.light);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('appearance.owner.id.7'), 'light');
    },
  );

  test('a Teller with an owner id and saved Dark is still Light', () async {
    SharedPreferences.setMockInitialValues({
      'appearance.owner.id.7': 'dark',
      'appearance.alias.owner': '7',
    });
    final c = AppearanceController();
    await c.startSession(isShopOwner: false, username: 'owner', userId: '7');
    expect(c.mode, ThemeMode.light);
    expect(c.canChange, isFalse);
  });

  testWidgets('selector is shown to owners only and switches the mode', (
    tester,
  ) async {
    final c = AppearanceController();
    Widget app() => MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(body: AppearanceSelector(controller: c)),
    );

    await c.startSession(isShopOwner: false, username: 'teller');
    await tester.pumpWidget(app());
    expect(find.text('Appearance'), findsNothing);
    expect(find.text('Dark'), findsNothing);

    await c.startSession(isShopOwner: true, username: 'owner');
    await tester.pump();
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Light'), findsOneWidget);

    await tester.tap(find.text('Dark'));
    await tester.pump();
    expect(c.mode, ThemeMode.dark);
    await tester.tap(find.text('Light'));
    await tester.pump();
    expect(c.mode, ThemeMode.light);

    c.endSession();
    await tester.pump();
    expect(find.text('Appearance'), findsNothing);
  });

  testWidgets('the app theme follows the controller', (tester) async {
    final c = AppearanceController();
    await tester.pumpWidget(ClickCircuitApp(appearanceController: c));
    ThemeMode mode() =>
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode!;
    expect(mode(), ThemeMode.light);
    await c.startSession(isShopOwner: true, username: 'owner');
    await c.setOwnerMode(ThemeMode.dark);
    await tester.pump();
    expect(mode(), ThemeMode.dark);
    c.endSession();
    await tester.pump();
    expect(mode(), ThemeMode.light);
  });

  test('palettes: light keeps the brand values, dark is not pure black', () {
    expect(AppColors.light.background, const Color(0xFFF5F7FB));
    expect(AppColors.light.surface, Colors.white);
    final dark = buildAppDarkTheme();
    expect(dark.brightness, Brightness.dark);
    expect(dark.scaffoldBackgroundColor, isNot(Colors.black));
    expect(AppColors.dark.surface, isNot(Colors.black));
    expect(
      AppColors.dark.surface.computeLuminance(),
      greaterThan(AppColors.dark.background.computeLuminance()),
      reason: 'cards sit lighter than the page',
    );
    // Financial status colours keep their meaning in dark mode.
    expect(AppColors.dark.success.g, greaterThan(AppColors.dark.success.r));
    expect(AppColors.dark.danger.r, greaterThan(AppColors.dark.danger.g));
    for (final c in [AppColors.light, AppColors.dark]) {
      double lum(Color x) => x.computeLuminance();
      double ratio(Color a, Color b) {
        final hi = lum(a) > lum(b) ? a : b;
        final lo = hi == a ? b : a;
        return (lum(hi) + 0.05) / (lum(lo) + 0.05);
      }

      expect(ratio(c.ink, c.surface), greaterThan(7));
      expect(ratio(c.muted, c.surface), greaterThan(4.5));
      expect(ratio(c.danger, c.surface), greaterThan(3));
      expect(ratio(c.success, c.surface), greaterThan(3));
    }
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'Stock Transfers and Stock Receiving render in Dark at text scale $scale',
      (tester) => withFakeBackend(() async {
        setScreen(tester, const Size(360, 740), textScale: scale);
        for (final screen in <Widget>[
          const NewStockTransferScreen(
            token: 't',
            branches: [
              {'id': 'b1', 'name': 'Main'},
              {'id': 'b2', 'name': 'Second'},
            ],
            creditors: [],
          ),
          const BranchStockReceivingScreen(
            token: 't',
            branchId: 'b1',
            branchName: 'Main',
          ),
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              darkTheme: buildAppDarkTheme(),
              themeMode: ThemeMode.dark,
              builder: applyTextScalePolicy,
              home: screen,
            ),
          );
          await tester.pumpAndSettle();
          final ctx = tester.element(find.byType(Scaffold).first);
          expect(Theme.of(ctx).brightness, Brightness.dark);
          expect(
            Theme.of(ctx).scaffoldBackgroundColor.computeLuminance(),
            lessThan(0.2),
          );
          expect(tester.takeException(), isNull);
        }
      }),
    );
  }

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets(
      'Product Management renders in $mode without overflow',
      (tester) => withFakeBackend(() async {
        setScreen(tester, const Size(360, 740));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            darkTheme: buildAppDarkTheme(),
            themeMode: mode,
            builder: applyTextScalePolicy,
            home: const ProductManagementScreen(initialToken: 'test'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Stock history'), findsWidgets);
        expect(find.text('Deactivate'), findsWidgets);
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        final theme = Theme.of(tester.element(find.byType(Scaffold).first));
        expect(
          theme.brightness,
          mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
        );
        expect(scaffold, isNotNull);
        expect(tester.takeException(), isNull);
      }),
    );
  }
}
