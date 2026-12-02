import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/app_error_handler.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:unified_esc_pos_printer/unified_esc_pos_printer.dart';

import '../services/printer_service.dart';

class PrinterSettingsScreen extends StatefulWidget {
  const PrinterSettingsScreen({super.key});

  @override
  State<PrinterSettingsScreen> createState() => _PrinterSettingsScreenState();
}

class _PrinterSettingsScreenState extends State<PrinterSettingsScreen> {
  static const _ink = Color(0xFF172033);
  static const _blue = Color(0xFF155EEF);
  static const _green = Color(0xFF067647);
  static const _red = Color(0xFFB42318);

  bool _scanning = false;
  bool _busy = false;
  String? _error;
  PrinterDevice? _savedDevice;
  PrinterDevice? _selectedDevice;
  List<PrinterDevice> _devices = [];

  @override
  void initState() {
    super.initState();
    _loadSavedDevice();
  }

  Future<void> _loadSavedDevice() async {
    final device = await PrinterService.savedDevice();
    if (mounted) setState(() => _savedDevice = device);
  }

  Future<bool> _requestBluetoothPermissions() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      setState(
        () => _error =
            'Bluetooth printer discovery is available on Android devices.',
      );
      return false;
    }
    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ].request();
    final granted = statuses.values.every((status) => status.isGranted);
    if (!granted) {
      setState(() {
        _error = statuses.values.any((status) => status.isPermanentlyDenied)
            ? 'Bluetooth access is blocked. Enable Nearby devices permission in Android settings.'
            : 'Allow Nearby devices access to search for printers.';
      });
    }
    return granted;
  }

  Future<void> _scan() async {
    if (_scanning || _busy) return;
    setState(() {
      _scanning = true;
      _error = null;
      _devices = [];
    });
    try {
      if (!await _requestBluetoothPermissions()) return;
      final devices = await PrinterService.scan();
      if (!mounted) return;
      setState(() => _devices = devices);
      if (devices.isEmpty) {
        setState(
          () => _error =
              'No Bluetooth printers found. Check that the printer is powered on and discoverable.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = ClickCircuitErrorHandler.message(error));
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _connect(PrinterDevice device) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _selectedDevice = device;
    });
    try {
      if (!await _requestBluetoothPermissions()) return;
      await PrinterService.connect(device);
      await _loadSavedDevice();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Printer connected and saved.')),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = ClickCircuitErrorHandler.message(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testPrinter() async {
    final device = _selectedDevice ?? _savedDevice;
    if (device == null) {
      setState(
        () => _error = 'Connect a printer before printing a test receipt.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!await _requestBluetoothPermissions()) return;
      await PrinterService.printTestReceipt(device);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Test receipt sent to printer.')),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = ClickCircuitErrorHandler.message(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgetPrinter() async {
    await PrinterService.clearSavedDevice();
    if (mounted) {
      setState(() {
        _savedDevice = null;
        _selectedDevice = null;
      });
    }
  }

  String _connectionLabel(PrinterDevice device) =>
      device is BluetoothPrinterDevice ? 'Bluetooth Classic' : 'Bluetooth LE';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FB),
      appBar: AppBar(
        title: const Text('Bluetooth printer'),
        backgroundColor: Colors.white,
        foregroundColor: _ink,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_savedDevice != null)
              Card(
                elevation: 0,
                child: ListTile(
                  leading: const Icon(Icons.print_outlined, color: _green),
                  title: Text(_savedDevice!.name),
                  subtitle: Text(
                    '${_connectionLabel(_savedDevice!)} • Saved printer',
                  ),
                  trailing: IconButton(
                    tooltip: 'Forget printer',
                    onPressed: _busy ? null : _forgetPrinter,
                    icon: const Icon(Icons.link_off),
                  ),
                ),
              )
            else
              const Card(
                elevation: 0,
                child: ListTile(
                  leading: Icon(Icons.print_disabled_outlined),
                  title: Text('No printer connected'),
                  subtitle: Text('Search for a nearby ESC/POS printer.'),
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _scanning || _busy ? null : _scan,
                  icon: _scanning
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bluetooth_searching),
                  label: Text(_scanning ? 'Searching' : 'Search printers'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _testPrinter,
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: const Text('Print test'),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: _red)),
              if (_error!.contains('Android settings'))
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: openAppSettings,
                    icon: const Icon(Icons.settings_outlined),
                    label: const Text('Open app settings'),
                  ),
                ),
            ],
            if (_devices.isNotEmpty) ...[
              const SizedBox(height: 20),
              const Text(
                'Available printers',
                style: TextStyle(
                  color: _ink,
                  fontWeight: FontWeight.w700,
                  fontSize: 17,
                ),
              ),
              const SizedBox(height: 8),
              ..._devices.map((device) {
                final selected = identical(device, _selectedDevice);
                return Card(
                  elevation: 0,
                  child: ListTile(
                    leading: Icon(
                      device is BluetoothPrinterDevice
                          ? Icons.bluetooth
                          : Icons.bluetooth_connected,
                      color: selected ? _green : _blue,
                    ),
                    title: Text(device.name),
                    subtitle: Text(_connectionLabel(device)),
                    trailing: selected
                        ? const Icon(Icons.check_circle, color: _green)
                        : IconButton(
                            tooltip: 'Connect printer',
                            onPressed: _busy ? null : () => _connect(device),
                            icon: const Icon(Icons.link),
                          ),
                    onTap: _busy ? null : () => _connect(device),
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }
}
