import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unified_esc_pos_printer/unified_esc_pos_printer.dart';

class SavedBluetoothPrinter {
  const SavedBluetoothPrinter({
    required this.type,
    required this.name,
    required this.identifier,
    this.lastSuccessfulConnection,
  });

  final String type;
  final String name;
  final String identifier;
  final DateTime? lastSuccessfulConnection;

  String get id => '$type:${identifier.toLowerCase()}';

  PrinterDevice toDevice() => switch (type) {
    'bluetooth' => BluetoothPrinterDevice(name: name, address: identifier),
    'ble' => BlePrinterDevice(name: name, deviceId: identifier),
    _ => throw FormatException('Unsupported saved printer type: $type'),
  };

  factory SavedBluetoothPrinter.fromDevice(PrinterDevice device) =>
      switch (device) {
        BluetoothPrinterDevice() => SavedBluetoothPrinter(
          type: 'bluetooth',
          name: device.name,
          identifier: device.address,
        ),
        BlePrinterDevice() => SavedBluetoothPrinter(
          type: 'ble',
          name: device.name,
          identifier: device.deviceId,
        ),
        _ => throw ArgumentError.value(device, 'device', 'Must be Bluetooth'),
      };

  factory SavedBluetoothPrinter.fromJson(Map<String, dynamic> json) {
    final printer = SavedBluetoothPrinter(
      type: json['type'] as String,
      name: json['name'] as String,
      identifier: json['identifier'] as String,
      lastSuccessfulConnection: DateTime.tryParse(
        json['lastSuccessfulConnection']?.toString() ?? '',
      ),
    );
    if (!{'bluetooth', 'ble'}.contains(printer.type) ||
        printer.name.trim().isEmpty ||
        printer.identifier.trim().isEmpty) {
      throw const FormatException('Invalid saved Bluetooth printer.');
    }
    return printer;
  }

  Map<String, dynamic> toJson() => {
    'type': type,
    'name': name,
    'identifier': identifier,
    if (lastSuccessfulConnection != null)
      'lastSuccessfulConnection': lastSuccessfulConnection!
          .toUtc()
          .toIso8601String(),
  };

  SavedBluetoothPrinter connectedAt(DateTime time) => SavedBluetoothPrinter(
    type: type,
    name: name,
    identifier: identifier,
    lastSuccessfulConnection: time,
  );
}

abstract interface class PrinterPersistence {
  Future<List<SavedBluetoothPrinter>> load();

  Future<void> save(List<SavedBluetoothPrinter> printers);
}

class SharedPreferencesPrinterPersistence implements PrinterPersistence {
  static const _key = 'saved_bluetooth_printers_v1';

  @override
  Future<List<SavedBluetoothPrinter>> load() async {
    final preferences = await SharedPreferences.getInstance();
    final encoded = preferences.getString(_key);
    if (encoded != null) {
      final decoded = jsonDecode(encoded);
      if (decoded is! List) {
        throw const FormatException('Saved printer data must be a list.');
      }
      final printers = decoded
          .map((item) {
            if (item is! Map) {
              throw const FormatException('Invalid saved printer entry.');
            }
            return SavedBluetoothPrinter.fromJson(
              Map<String, dynamic>.from(item),
            );
          })
          .cast<SavedBluetoothPrinter>()
          .toList();
      _validate(printers);
      return printers;
    }

    final legacyType = preferences.getString('printer_type');
    final legacyName =
        preferences.getString('printer_name') ?? 'Receipt printer';
    final legacyIdentifier = legacyType == 'bluetooth'
        ? preferences.getString('printer_address')
        : legacyType == 'ble'
        ? preferences.getString('printer_device_id')
        : null;
    if (legacyType == null ||
        legacyIdentifier == null ||
        legacyIdentifier.trim().isEmpty) {
      return [];
    }

    final migrated = [
      SavedBluetoothPrinter(
        type: legacyType,
        name: legacyName,
        identifier: legacyIdentifier,
      ),
    ];
    await save(migrated);
    return migrated;
  }

  @override
  Future<void> save(List<SavedBluetoothPrinter> printers) async {
    _validate(printers);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _key,
      jsonEncode(printers.map((printer) => printer.toJson()).toList()),
    );
    await preferences.remove('printer_type');
    await preferences.remove('printer_name');
    await preferences.remove('printer_address');
    await preferences.remove('printer_device_id');
  }

  void _validate(List<SavedBluetoothPrinter> printers) {
    if (printers.length > PrinterController.maximumPrinters) {
      throw StateError('At most five Bluetooth printers may be saved.');
    }
    final ids = printers.map((printer) => printer.id).toSet();
    if (ids.length != printers.length) {
      throw StateError('Duplicate Bluetooth printers cannot be saved.');
    }
  }
}

abstract interface class PrinterConnectionDriver {
  bool get isConnected;

  PrinterDevice? get connectedDevice;

  Future<List<PrinterDevice>> scan();

  Future<void> connect(PrinterDevice device, {required Duration timeout});

  Future<void> cancelConnect();

  Future<void> disconnect();
}

class PrinterController extends ChangeNotifier {
  PrinterController(
    this._persistence,
    this._driver, {
    DateTime Function()? clock,
    this.attemptTimeout = const Duration(seconds: 5),
  }) : _clock = clock ?? DateTime.now;

  static const maximumPrinters = 5;

  final PrinterPersistence _persistence;
  final PrinterConnectionDriver _driver;
  final DateTime Function() _clock;
  final Duration attemptTimeout;

  List<SavedBluetoothPrinter> _printers = [];
  Future<void>? _loadFuture;
  Future<void>? _reconnection;
  int _generation = 0;
  String? _attemptingPrinterId;
  String? _activePrinterId;
  bool _loggedIn = false;
  bool _notifiedUnavailable = false;
  bool _autoReconnectSuppressed = false;

  List<SavedBluetoothPrinter> get printers =>
      List<SavedBluetoothPrinter>.unmodifiable(_printers);

  String? get activePrinterId =>
      _driver.isConnected ? _idForDevice(_driver.connectedDevice) : null;

  bool get isConnected => _driver.isConnected;

  String? get lastConnectedPrinterId {
    final connected =
        _printers
            .where((printer) => printer.lastSuccessfulConnection != null)
            .toList()
          ..sort(
            (a, b) => b.lastSuccessfulConnection!.compareTo(
              a.lastSuccessfulConnection!,
            ),
          );
    return connected.isEmpty ? null : connected.first.id;
  }

  Future<void> load() {
    if (_loadFuture != null) return _loadFuture!;
    final future = _persistence.load().then((printers) {
      _printers = printers;
      _syncActivePrinter();
      notifyListeners();
    });
    _loadFuture = future;
    return future;
  }

  Future<List<PrinterDevice>> scan() => _driver.scan();

  Future<void> connectAndSave(PrinterDevice device) async {
    await load();
    final printer = SavedBluetoothPrinter.fromDevice(device);
    final existing = _find(printer.id);
    if (existing == null && _printers.length >= maximumPrinters) {
      throw const PrinterLimitReachedException();
    }
    await cancelReconnection();
    final wasSuppressed = _autoReconnectSuppressed;
    _autoReconnectSuppressed = true;
    final generation = ++_generation;
    _notifiedUnavailable = false;
    try {
      await _connectAndRecord(existing ?? printer, generation);
    } finally {
      _autoReconnectSuppressed = wasSuppressed;
    }
  }

  Future<void> connectSaved(String id) async {
    await load();
    final printer = _find(id);
    if (printer == null) {
      throw StateError('The saved printer no longer exists.');
    }
    await cancelReconnection();
    final wasSuppressed = _autoReconnectSuppressed;
    _autoReconnectSuppressed = true;
    final generation = ++_generation;
    _notifiedUnavailable = false;
    try {
      await _connectAndRecord(printer, generation);
    } finally {
      _autoReconnectSuppressed = wasSuppressed;
    }
  }

  Future<void> _connectAndRecord(
    SavedBluetoothPrinter printer,
    int generation,
  ) async {
    _attemptingPrinterId = printer.id;
    notifyListeners();
    try {
      await _driver.connect(printer.toDevice(), timeout: attemptTimeout);
      if (generation != _generation) {
        await _driver.disconnect();
        return;
      }

      final updated = printer.connectedAt(_clock());
      final updatedPrinters = [
        for (final saved in _printers)
          if (saved.id == printer.id) updated else saved,
      ];
      if (!updatedPrinters.any((saved) => saved.id == printer.id)) {
        if (updatedPrinters.length >= maximumPrinters) {
          await _driver.disconnect();
          throw const PrinterLimitReachedException();
        }
        updatedPrinters.add(updated);
      }
      await _persistence.save(updatedPrinters);
      _printers = updatedPrinters;
      _activePrinterId = updated.id;
      _notifiedUnavailable = false;
      notifyListeners();
    } finally {
      if (_attemptingPrinterId == printer.id) {
        _attemptingPrinterId = null;
        notifyListeners();
      }
    }
  }

  Future<void> reconnectSaved({required VoidCallback onAllFailed}) async {
    await load();
    if (_printers.isEmpty) return;
    final running = _reconnection;
    if (running != null) return running;

    final generation = ++_generation;
    final future = _runReconnection(generation, onAllFailed);
    _reconnection = future;
    try {
      await future;
    } finally {
      if (identical(_reconnection, future)) _reconnection = null;
    }
  }

  Future<void> _runReconnection(
    int generation,
    VoidCallback onAllFailed,
  ) async {
    final ordered = [..._printers]
      ..sort((a, b) {
        final aTime = a.lastSuccessfulConnection;
        final bTime = b.lastSuccessfulConnection;
        if (aTime == null && bTime == null) return 0;
        if (aTime == null) return 1;
        if (bTime == null) return -1;
        return bTime.compareTo(aTime);
      });

    for (final printer in ordered) {
      if (generation != _generation) return;
      try {
        await _connectAndRecord(printer, generation);
        if (generation == _generation && _driver.isConnected) return;
      } catch (_) {
        if (generation != _generation) return;
      }
    }

    if (generation == _generation && !_notifiedUnavailable) {
      _notifiedUnavailable = true;
      onAllFailed();
    }
  }

  Future<void> cancelReconnection() async {
    _generation++;
    final task = _reconnection;
    if (_attemptingPrinterId != null) {
      await _driver.cancelConnect();
    }
    if (task != null) await task;
  }

  Future<void> delete(String id) async {
    await load();
    final printer = _find(id);
    if (printer == null) return;
    final wasSuppressed = _autoReconnectSuppressed;
    _autoReconnectSuppressed = true;
    final wasAttempting = _attemptingPrinterId == id;
    try {
      await cancelReconnection();
      if (wasAttempting) await _driver.cancelConnect();
      if (activePrinterId == id) await _driver.disconnect();

      final remaining = _printers.where((saved) => saved.id != id).toList();
      await _persistence.save(remaining);
      _printers = remaining;
      if (_activePrinterId == id) _activePrinterId = null;
      _syncActivePrinter();
      notifyListeners();
    } finally {
      _autoReconnectSuppressed = wasSuppressed;
    }
  }

  Future<void> disconnect() async {
    _autoReconnectSuppressed = true;
    await cancelReconnection();
    await _driver.disconnect();
    _activePrinterId = null;
    notifyListeners();
  }

  Future<void> clearAll() async {
    _autoReconnectSuppressed = true;
    await cancelReconnection();
    await _driver.disconnect();
    await _persistence.save([]);
    _printers = [];
    _activePrinterId = null;
    notifyListeners();
  }

  Future<void> startAfterLogin({required VoidCallback onAllFailed}) async {
    if (!_loggedIn) {
      _loggedIn = true;
      _notifiedUnavailable = false;
      _autoReconnectSuppressed = false;
    }
    await reconnectSaved(onAllFailed: onAllFailed);
  }

  Future<void> signOut() async {
    _loggedIn = false;
    _notifiedUnavailable = false;
    _autoReconnectSuppressed = true;
    await cancelReconnection();
  }

  Future<void> reconnectOnResume({required VoidCallback onAllFailed}) async {
    if (_loggedIn && !_autoReconnectSuppressed) {
      await reconnectSaved(onAllFailed: onAllFailed);
    }
  }

  void refreshConnectionState() {
    _syncActivePrinter();
    notifyListeners();
  }

  void _syncActivePrinter() {
    if (!_driver.isConnected) {
      _activePrinterId = null;
      return;
    }
    _activePrinterId = _idForDevice(_driver.connectedDevice);
  }

  String? _idForDevice(PrinterDevice? device) {
    if (device == null) return null;
    try {
      return SavedBluetoothPrinter.fromDevice(device).id;
    } on ArgumentError {
      return null;
    }
  }

  SavedBluetoothPrinter? _find(String id) {
    for (final printer in _printers) {
      if (printer.id == id) return printer;
    }
    return null;
  }
}

class PrinterLimitReachedException implements Exception {
  const PrinterLimitReachedException();

  @override
  String toString() => 'You can save a maximum of five printers.';
}
