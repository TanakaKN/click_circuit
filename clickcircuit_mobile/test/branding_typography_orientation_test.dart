import 'dart:io';

import 'package:clickcircuit_mobile/app_theme.dart';
import 'package:clickcircuit_mobile/main.dart';
import 'package:clickcircuit_mobile/services/printer_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_backend.dart';

void main() {
  const brand = 'DewLitePOS';

  group('branding', () {
    testWidgets('application title and login screen use $brand', (
      tester,
    ) async {
      await tester.pumpWidget(const ClickCircuitApp());
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).title, brand);
      expect(find.text(brand), findsOneWidget);
      expect(find.bySemanticsLabel('$brand logo'), findsOneWidget);
    });

    test('receipt brand constants use the official casing', () {
      expect(receiptBrandName, brand);
      expect(receiptPoweredBy, 'Powered by $brand');
    });

    test(
      'footer credit is not repeated when the header already says $brand',
      () {
        expect(receiptShowsPoweredBy({}), isFalse);
        expect(receiptShowsPoweredBy({'business_name': brand}), isFalse);
        expect(receiptShowsPoweredBy({'business_name': 'Corner Shop'}), isTrue);
      },
    );

    test('platform metadata uses the official name and keeps the app ID', () {
      String read(String path) => File(path).readAsStringSync();
      expect(
        read('android/app/src/main/res/values/strings.xml'),
        contains('>$brand<'),
      );
      expect(
        read('ios/Runner/Info.plist'),
        contains('<string>$brand</string>'),
      );
      expect(read('web/manifest.json'), contains('"name": "$brand"'));
      expect(read('web/index.html'), contains('<title>$brand</title>'));
      expect(
        read('android/app/build.gradle.kts'),
        contains('com.example.clickcircuit_mobile'),
      );
    });

    test('no user-facing legacy spellings remain in Dart sources', () {
      final legacy = RegExp(
        r'DewlitePOS|Dewlitepos|CLICKCIRCUIT|Click Circuit',
      );
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.endsWith('.g.dart')) continue;
        expect(
          legacy.hasMatch(entity.readAsStringSync()),
          isFalse,
          reason: entity.path,
        );
      }
    });
  });

  group('typography', () {
    test('theme locks the bundled font family', () {
      final theme = buildAppTheme();
      expect(kAppFontFamily, 'Roboto');
      expect(theme.textTheme.bodyMedium!.fontFamily, kAppFontFamily);
      expect(theme.textTheme.titleLarge!.fontFamily, kAppFontFamily);
      expect(theme.primaryTextTheme.labelLarge!.fontFamily, kAppFontFamily);
    });

    test('font files are bundled and registered in pubspec.yaml', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('family: $kAppFontFamily'));
      for (final font in ['Regular', 'Medium', 'Bold', 'Italic']) {
        expect(pubspec, contains('assets/fonts/Roboto-$font.ttf'));
        expect(File('assets/fonts/Roboto-$font.ttf').existsSync(), isTrue);
      }
    });

    testWidgets('widgets render with the app font, ignoring system fonts', (
      tester,
    ) async {
      await tester.pumpWidget(
        testApp(
          Scaffold(
            body: Column(
              children: [
                const Text('Body'),
                ElevatedButton(onPressed: () {}, child: const Text('Button')),
                const TextField(
                  decoration: InputDecoration(labelText: 'Input'),
                ),
              ],
            ),
          ),
        ),
      );
      for (final label in ['Body', 'Button']) {
        final style = DefaultTextStyle.of(
          tester.element(find.text(label)),
        ).style;
        expect(style.fontFamily, kAppFontFamily, reason: label);
      }
      final input = tester.widget<EditableText>(find.byType(EditableText));
      expect(input.style.fontFamily, kAppFontFamily);
    });

    testWidgets('system text scale is clamped to the policy range', (
      tester,
    ) async {
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final entry in {
        0.5: kMinTextScale,
        1.0: 1.0,
        2.0: kMaxTextScale,
      }.entries) {
        tester.platformDispatcher.textScaleFactorTestValue = entry.key;
        late TextScaler scaler;
        await tester.pumpWidget(
          MaterialApp(
            builder: applyTextScalePolicy,
            home: Builder(
              builder: (context) {
                scaler = MediaQuery.textScalerOf(context);
                return const SizedBox();
              },
            ),
          ),
        );
        expect(scaler.scale(10), closeTo(10 * entry.value, 0.001));
      }
    });
  });

  group('orientation', () {
    test('only portrait is allowed', () {
      expect(kAllowedOrientations, [DeviceOrientation.portraitUp]);
    });

    testWidgets('lockPortraitOrientation sends the portrait-only preference', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          calls.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await lockPortraitOrientation();
      final call = calls.singleWhere(
        (c) => c.method == 'SystemChrome.setPreferredOrientations',
      );
      expect(call.arguments, ['DeviceOrientation.portraitUp']);
    });

    test('Android and iOS manifests are portrait only', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(manifest, contains('android:screenOrientation="portrait"'));
      final plist = File('ios/Runner/Info.plist').readAsStringSync();
      expect(plist, contains('UIInterfaceOrientationPortrait'));
      expect(plist, isNot(contains('UIInterfaceOrientationLandscape')));
      expect(
        plist,
        isNot(contains('UIInterfaceOrientationPortraitUpsideDown')),
      );
    });
  });
}
