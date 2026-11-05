import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:workmanager/workmanager.dart';

import 'screens/login_screen.dart';
import 'services/transaction_sync_service.dart';

@pragma('vm:entry-point')
void syncTaskDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      DartPluginRegistrant.ensureInitialized();
      await TransactionSyncService.syncPending();
      if (TransactionSyncService.lastError != null) {
        debugPrint(
          'ClickCircuit background sync: '
          '${TransactionSyncService.lastError}',
        );
        return false;
      }
      return true;
    } catch (error, stackTrace) {
      debugPrint('ClickCircuit background task failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      return false;
    }
  });
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    try {
      await Workmanager().initialize(syncTaskDispatcher);
    } catch (error, stackTrace) {
      // Keep the login and POS usable if background scheduling fails.
      debugPrint('ClickCircuit Workmanager initialization failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }
  runApp(const ClickCircuitApp());
}

class ClickCircuitApp extends StatelessWidget {
  const ClickCircuitApp({super.key});

  @override
  Widget build(BuildContext context) {
    const primaryBlue = Color(0xFF315A88);
    const accentOrange = Color(0xFFCF7B32);
    const ink = Color(0xFF172033);
    const surfaceBorder = Color(0xFFE4E8EF);

    return MaterialApp(
      title: 'ClickCircuit',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: primaryBlue,
          primary: primaryBlue,
          secondary: accentOrange,
        ),
        scaffoldBackgroundColor: const Color(0xFFF6F7F9),
        cardTheme: CardThemeData(
          color: Colors.white,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: surfaceBorder),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: surfaceBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: surfaceBorder),
          ),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: ink,
          elevation: 0,
          centerTitle: false,
        ),
      ),
      home: const LoginScreen(),
    );
  }
}
