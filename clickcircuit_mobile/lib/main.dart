import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:workmanager/workmanager.dart';

import 'services/app_error_handler.dart';
import 'services/local_auth_service.dart';
import 'services/offline_store.dart';
import 'screens/login_screen.dart';
import 'services/printer_service.dart';
import 'services/transaction_sync_service.dart';

@pragma('vm:entry-point')
void syncTaskDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      DartPluginRegistrant.ensureInitialized();
      await TransactionSyncService.runBackgroundSync();
      if (TransactionSyncService.lastError != null) {
        debugPrint('ClickCircuit background sync: an event remains pending.');
        return true;
      }
      return true;
    } catch (error, stackTrace) {
      ClickCircuitErrorHandler.log(
        'background task failed',
        error,
        stackTrace: stackTrace,
      );
      return false;
    }
  });
}

class _PrinterLifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(PrinterService.reconnectOnResume());
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  WidgetsBinding.instance.addObserver(_PrinterLifecycleObserver());
  ErrorWidget.builder = (_) => const Material(
    child: Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(ClickCircuitErrorHandler.unexpectedMessage),
      ),
    ),
  );
  FlutterError.onError = (details) {
    ClickCircuitErrorHandler.log(
      'Flutter framework failure',
      details.exception,
      stackTrace: details.stack,
    );
  };
  var localStorageUnavailable = false;
  try {
    await OfflineStore.initialize();
  } catch (error, stackTrace) {
    localStorageUnavailable = true;
    ClickCircuitErrorHandler.log(
      'local storage initialization failed',
      error,
      stackTrace: stackTrace,
    );
  }
  try {
    await PrinterService.initialize();
  } catch (error, stackTrace) {
    ClickCircuitErrorHandler.log(
      'saved printer settings could not be loaded',
      error,
      stackTrace: stackTrace,
    );
  }
  if (!localStorageUnavailable) {
    try {
      await LocalAuthService.retireCachedBranchManagers();
    } catch (error, stackTrace) {
      ClickCircuitErrorHandler.log(
        'legacy offline account cleanup failed',
        error,
        stackTrace: stackTrace,
      );
    }
  }
  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    try {
      await Workmanager().initialize(syncTaskDispatcher);
    } catch (error, stackTrace) {
      ClickCircuitErrorHandler.log(
        'background sync initialization failed',
        error,
        stackTrace: stackTrace,
      );
    }
  }
  runApp(ClickCircuitApp(localStorageUnavailable: localStorageUnavailable));
}

class ClickCircuitApp extends StatelessWidget {
  final bool localStorageUnavailable;

  const ClickCircuitApp({super.key, this.localStorageUnavailable = false});

  @override
  Widget build(BuildContext context) {
    const primaryBlue = Color(0xFF315A88);
    const accentOrange = Color(0xFFCF7B32);
    const ink = Color(0xFF172033);
    const surfaceBorder = Color(0xFFE4E8EF);

    return MaterialApp(
      title: 'DewlitePOS',
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        final mediaQuery = MediaQuery.of(context);
        return MediaQuery(
          data: mediaQuery.copyWith(textScaler: TextScaler.noScaling),
          child: child ?? const SizedBox.shrink(),
        );
      },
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
      home: LoginScreen(localStorageUnavailable: localStorageUnavailable),
    );
  }
}
