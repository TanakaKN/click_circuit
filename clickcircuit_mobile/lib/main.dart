import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:workmanager/workmanager.dart';

import 'app_theme.dart';
import 'services/app_error_handler.dart';
import 'services/appearance_controller.dart';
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
        debugPrint('DewLitePOS background sync: an event remains pending.');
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
      unawaited(lockPortraitOrientation());
      unawaited(PrinterService.reconnectOnResume());
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await lockPortraitOrientation();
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

  final AppearanceController? appearanceController;

  const ClickCircuitApp({
    super.key,
    this.localStorageUnavailable = false,
    this.appearanceController,
  });

  AppearanceController get appearance =>
      appearanceController ?? AppearanceController.instance;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appearance,
      builder: (context, _) => MaterialApp(
        title: 'DewLitePOS',
        debugShowCheckedModeBanner: false,
        builder: applyTextScalePolicy,
        theme: buildAppTheme(),
        darkTheme: buildAppDarkTheme(),
        themeMode: appearance.mode,
        home: LoginScreen(localStorageUnavailable: localStorageUnavailable),
      ),
    );
  }
}
