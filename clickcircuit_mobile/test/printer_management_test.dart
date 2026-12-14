import 'dart:async';

import 'package:clickcircuit_mobile/services/printer_management.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unified_esc_pos_printer/unified_esc_pos_printer.dart';

class _MemoryPrinterPersistence implements PrinterPersistence {
  _MemoryPrinterPersistence([List<SavedBluetoothPrinter>? initial])
    : printers = initial ?? [];

  List<SavedBluetoothPrinter> printers;

  @override
  Future<List<SavedBluetoothPrinter>> load() async => [...printers];

  @override
  Future<void> save(List<SavedBluetoothPrinter> printers) async {
    this.printers = [...printers];
  }
}

class _FakePrinterDriver implements PrinterConnectionDriver {
  final List<String> attempts = [];
  final List<Duration> timeouts = [];
  final Set<String> failedIds = {};
  final Set<String> blockedIds = {};
  final Set<String> cancelledIds = {};
  final Map<String, Completer<void>> connectionStarted = {};
  final Map<String, Completer<void>> releaseConnection = {};
  PrinterDevice? _connectedDevice;
  String? _activeAttemptId;
  bool connecting = false;
  int disconnectCount = 0;
  int cancelCount = 0;

  @override
  bool get isConnected => _connectedDevice != null;

  @override
  PrinterDevice? get connectedDevice => _connectedDevice;

  @override
  Future<List<PrinterDevice>> scan() async => [];

  @override
  Future<void> connect(
    PrinterDevice device, {
    required Duration timeout,
  }) async {
    if (connecting) {
      throw StateError('Overlapping printer connection attempts.');
    }
    connecting = true;
    final saved = SavedBluetoothPrinter.fromDevice(device);
    attempts.add(saved.id);
    timeouts.add(timeout);
    try {
      if (blockedIds.contains(saved.id)) {
        final started = connectionStarted.putIfAbsent(
          saved.id,
          Completer<void>.new,
        );
        final release = releaseConnection.putIfAbsent(
          saved.id,
          Completer<void>.new,
        );
        _activeAttemptId = saved.id;
        if (!started.isCompleted) started.complete();
        await release.future;
        if (cancelledIds.contains(saved.id)) {
          throw TimeoutException('Native connection was cancelled.');
        }
      }
      if (failedIds.contains(saved.id)) {
        throw TimeoutException('Native connection timed out.');
      }
      _connectedDevice = device;
    } finally {
      _activeAttemptId = null;
      connecting = false;
    }
  }

  @override
  Future<void> cancelConnect() async {
    cancelCount++;
    final id = _activeAttemptId;
    if (id != null) {
      cancelledIds.add(id);
      final release = releaseConnection[id];
      if (release != null && !release.isCompleted) release.complete();
    }
  }

  @override
  Future<void> disconnect() async {
    disconnectCount++;
    _connectedDevice = null;
  }
}

BluetoothPrinterDevice _device(int number) => BluetoothPrinterDevice(
  name: 'Printer $number',
  address: '00:11:22:33:44:${number.toString().padLeft(2, '0')}',
);

SavedBluetoothPrinter _saved(int number, {DateTime? lastConnected}) =>
    SavedBluetoothPrinter.fromDevice(
      _device(number),
    ).connectedAt(lastConnected ?? DateTime.utc(2025, 1, number));

void main() {
  test(
    'saves printers, rejects duplicates, and enforces five entries',
    () async {
      final persistence = _MemoryPrinterPersistence();
      final driver = _FakePrinterDriver();
      final connectedAt = DateTime.utc(2025, 2, 1, 12);
      final controller = PrinterController(
        persistence,
        driver,
        clock: () => connectedAt,
      );

      await controller.connectAndSave(_device(1));
      expect(controller.printers.single.lastSuccessfulConnection, connectedAt);
      await controller.connectAndSave(_device(1));
      expect(controller.printers, hasLength(1));
      expect(persistence.printers, hasLength(1));

      for (var index = 2; index <= 5; index++) {
        await controller.connectAndSave(_device(index));
      }
      expect(controller.printers, hasLength(5));
      final attemptsBeforeSixth = driver.attempts.length;
      await expectLater(
        controller.connectAndSave(_device(6)),
        throwsA(isA<PrinterLimitReachedException>()),
      );
      expect(driver.attempts, hasLength(attemptsBeforeSixth));
    },
  );

  test(
    'persists saved printers and migrates the former single-printer keys',
    () async {
      SharedPreferences.setMockInitialValues({});
      final persistence = SharedPreferencesPrinterPersistence();
      final saved = [_saved(1), _saved(2)];

      await persistence.save(saved);
      final reloaded = await SharedPreferencesPrinterPersistence().load();
      expect(
        reloaded.map((printer) => printer.id),
        saved.map((printer) => printer.id),
      );

      SharedPreferences.setMockInitialValues({
        'printer_type': 'bluetooth',
        'printer_name': 'Legacy printer',
        'printer_address': '00:11:22:33:44:55',
      });
      final migrated = await SharedPreferencesPrinterPersistence().load();
      expect(migrated.single.name, 'Legacy printer');
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('printer_type'), isNull);
      expect(preferences.getString('saved_bluetooth_printers_v1'), isNotNull);
    },
  );

  test(
    'deleting the active printer disconnects and removes its entry',
    () async {
      final persistence = _MemoryPrinterPersistence();
      final driver = _FakePrinterDriver();
      final controller = PrinterController(persistence, driver);
      await controller.connectAndSave(_device(1));
      final activeId = controller.activePrinterId!;

      await controller.delete(activeId);

      expect(driver.isConnected, isFalse);
      expect(driver.disconnectCount, 1);
      expect(controller.activePrinterId, isNull);
      expect(controller.printers, isEmpty);
      expect(persistence.printers, isEmpty);
    },
  );

  test(
    'retries sequentially from most recent success and stops on connect',
    () async {
      final persistence = _MemoryPrinterPersistence([
        _saved(1, lastConnected: DateTime.utc(2025, 1, 1)),
        _saved(2, lastConnected: DateTime.utc(2025, 1, 3)),
        _saved(3, lastConnected: DateTime.utc(2025, 1, 2)),
      ]);
      final driver = _FakePrinterDriver()
        ..failedIds.add(SavedBluetoothPrinter.fromDevice(_device(2)).id);
      final controller = PrinterController(persistence, driver);

      await controller.reconnectSaved(
        onAllFailed: () => fail('unexpected failure'),
      );

      expect(driver.attempts, [
        SavedBluetoothPrinter.fromDevice(_device(2)).id,
        SavedBluetoothPrinter.fromDevice(_device(3)).id,
      ]);
      expect(driver.timeouts, everyElement(const Duration(seconds: 5)));
      expect(controller.activePrinterId, driver.attempts.last);
      expect(driver.connecting, isFalse);
    },
  );

  test(
    'all failed reconnect attempts notify once without blocking caller',
    () async {
      final persistence = _MemoryPrinterPersistence([_saved(1), _saved(2)]);
      final driver = _FakePrinterDriver()
        ..failedIds.addAll([
          SavedBluetoothPrinter.fromDevice(_device(1)).id,
          SavedBluetoothPrinter.fromDevice(_device(2)).id,
        ]);
      final controller = PrinterController(persistence, driver);
      var notifications = 0;

      await controller.reconnectSaved(onAllFailed: () => notifications++);
      await controller.reconnectSaved(onAllFailed: () => notifications++);

      expect(driver.attempts, hasLength(4));
      expect(notifications, 1);
      expect(controller.isConnected, isFalse);
    },
  );

  test(
    'deleting a printer cancels its pending reconnect before returning',
    () async {
      final printer = _saved(1);
      final id = printer.id;
      final persistence = _MemoryPrinterPersistence([printer]);
      final driver = _FakePrinterDriver()..blockedIds.add(id);
      final controller = PrinterController(persistence, driver);
      final reconnect = controller.reconnectSaved(onAllFailed: () {});
      await driver.connectionStarted
          .putIfAbsent(id, Completer<void>.new)
          .future;

      await controller.delete(id);
      await reconnect;

      expect(driver.cancelCount, greaterThan(0));
      expect(driver.attempts, [id]);
      expect(driver.connecting, isFalse);
      expect(controller.printers, isEmpty);
      expect(persistence.printers, isEmpty);
    },
  );
}
