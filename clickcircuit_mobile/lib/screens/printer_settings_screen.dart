import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_colors.dart';
import '../services/app_error_handler.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:unified_esc_pos_printer/unified_esc_pos_printer.dart';

import '../services/printer_service.dart';
import '../services/printer_management.dart';

class PrinterSettingsScreen extends StatefulWidget {
  const PrinterSettingsScreen({super.key});

  @override
  State<PrinterSettingsScreen> createState() => _PrinterSettingsScreenState();
}

class _PrinterSettingsScreenState extends State<PrinterSettingsScreen> {
  Color get _ink => context.appColors.ink;
  Color get _blue => context.appColors.primary;
  Color get _green => context.appColors.success;
  Color get _red => context.appColors.danger;

  bool _scanning = false;
  bool _busy = false;
  String? _error;
  PrinterDevice? _selectedDevice;
  List<PrinterDevice> _devices = [];

  @override
  void initState() {
    super.initState();
    _loadPrinters();
  }

  Future<void> _loadPrinters() async {
    try {
      await PrinterService.controller.load();
    } catch (error) {
      if (mounted) {
        setState(() => _error = ClickCircuitErrorHandler.message(error));
      }
    }
  }

  Future<bool> _requestBluetoothPermissions() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      final status = await Permission.bluetooth.request();
      if (status.isGranted || status.isLimited) return true;
      setState(
        () => _error =
            'Allow Bluetooth access in iOS Settings to use a BLE printer.',
      );
      return false;
    }
    if (defaultTargetPlatform != TargetPlatform.android) {
      setState(
        () => _error =
            'Bluetooth printer management is available on Android and BLE is available on iOS.',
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
      if (mounted) setState(() => _selectedDevice = device);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Printer connected and saved.')),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is PrinterLimitReachedException
              ? 'You can save a maximum of five printers. Delete one before adding another.'
              : ClickCircuitErrorHandler.message(error),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testPrinter() async {
    final saved = PrinterService.controller.printers;
    final device =
        _selectedDevice ??
        PrinterService.connectedDevice ??
        (saved.isEmpty ? null : saved.first.toDevice());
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

  Future<void> _connectSaved(SavedBluetoothPrinter printer) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!await _requestBluetoothPermissions()) return;
      await PrinterService.connectSavedPrinter(printer.id);
      if (mounted) setState(() => _selectedDevice = printer.toDevice());
    } catch (error) {
      if (mounted) {
        setState(() => _error = ClickCircuitErrorHandler.message(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    try {
      await PrinterService.disconnect();
      if (mounted) {
        setState(() {
          _selectedDevice = null;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = ClickCircuitErrorHandler.message(error));
      }
    }
  }

  Future<void> _delete(SavedBluetoothPrinter printer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete saved printer?'),
        content: Text('Remove ${printer.name} from this device?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await PrinterService.deleteSavedPrinter(printer.id);
      if (mounted && _selectedDevice != null) {
        final selected = SavedBluetoothPrinter.fromDevice(_selectedDevice!);
        if (selected.id == printer.id) setState(() => _selectedDevice = null);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = ClickCircuitErrorHandler.message(error));
      }
    }
  }

  String _connectionLabel(PrinterDevice device) =>
      device is BluetoothPrinterDevice ? 'Bluetooth Classic' : 'Bluetooth LE';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appColors.background,
      appBar: AppBar(
        title: const Text('Bluetooth printer'),
        backgroundColor: context.appColors.surface,
        foregroundColor: _ink,
      ),
      body: AnimatedBuilder(
        animation: PrinterService.controller,
        builder: (context, _) {
          final controller = PrinterService.controller;
          final savedPrinters = controller.printers;
          final activeId = controller.activePrinterId;
          final savedIds = savedPrinters.map((printer) => printer.id).toSet();
          final activePrinters = savedPrinters.where(
            (printer) => printer.id == activeId,
          );
          final activeName = activePrinters.isEmpty
              ? 'Printer'
              : activePrinters.first.name;
          return SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  elevation: 0,
                  child: ListTile(
                    leading: Icon(
                      activeId == null
                          ? Icons.print_disabled_outlined
                          : Icons.print_outlined,
                      color: activeId == null ? _ink : _green,
                    ),
                    title: Text(
                      'Saved printers (${savedPrinters.length}/${PrinterController.maximumPrinters})',
                    ),
                    subtitle: Text(
                      activeId == null
                          ? 'No printer connected. Printing is optional.'
                          : 'Connected: $activeName',
                    ),
                    trailing: activeId == null
                        ? null
                        : IconButton(
                            tooltip: 'Disconnect printer',
                            onPressed: _busy ? null : _disconnect,
                            icon: const Icon(Icons.link_off),
                          ),
                  ),
                ),
                if (savedPrinters.isEmpty)
                  const Card(
                    elevation: 0,
                    child: ListTile(
                      leading: Icon(Icons.info_outline),
                      title: Text('No saved printers'),
                      subtitle: Text(
                        'Add a Bluetooth printer to reconnect after login.',
                      ),
                    ),
                  )
                else ...[
                  const SizedBox(height: 8),
                  ...savedPrinters.map((printer) {
                    final isActive = printer.id == activeId;
                    final lastSuccess = printer.lastSuccessfulConnection;
                    return Card(
                      elevation: 0,
                      child: ListTile(
                        leading: Icon(
                          isActive
                              ? Icons.bluetooth_connected
                              : Icons.bluetooth,
                          color: isActive ? _green : _blue,
                        ),
                        title: Text(printer.name),
                        subtitle: Text(
                          '${printer.type == 'bluetooth' ? 'Bluetooth Classic' : 'Bluetooth LE'}'
                          ' • ${printer.identifier}\n'
                          '${isActive ? 'Connected' : 'Saved'}'
                          '${lastSuccess == null ? '' : ' • Last connected ${_formatTime(lastSuccess)}'}',
                        ),
                        isThreeLine: true,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!isActive)
                              IconButton(
                                tooltip: 'Connect printer',
                                onPressed: _busy
                                    ? null
                                    : () => _connectSaved(printer),
                                icon: const Icon(Icons.link),
                              ),
                            IconButton(
                              tooltip: 'Delete printer',
                              onPressed: _busy ? null : () => _delete(printer),
                              icon: Icon(
                                Icons.delete_outline,
                                color: _red,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed:
                          _scanning ||
                              _busy ||
                              savedPrinters.length >=
                                  PrinterController.maximumPrinters
                          ? null
                          : _scan,
                      icon: _scanning
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bluetooth_searching),
                      label: Text(
                        _scanning
                            ? 'Searching'
                            : savedPrinters.length >=
                                  PrinterController.maximumPrinters
                            ? 'Printer limit reached'
                            : 'Add printer',
                      ),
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
                  Text(_error!, style: TextStyle(color: _red)),
                  if (_error!.contains('settings'))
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
                  Text(
                    'Available printers',
                    style: TextStyle(
                      color: _ink,
                      fontWeight: FontWeight.w700,
                      fontSize: 17,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ..._devices.map((device) {
                    final savedId = SavedBluetoothPrinter.fromDevice(device).id;
                    if (savedIds.contains(savedId)) {
                      return const SizedBox.shrink();
                    }
                    final selected = savedId == activeId;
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
                            ? Icon(Icons.check_circle, color: _green)
                            : IconButton(
                                tooltip: 'Connect printer',
                                onPressed: _busy
                                    ? null
                                    : () => _connect(device),
                                icon: const Icon(Icons.link),
                              ),
                        onTap: _busy ? null : () => _connect(device),
                      ),
                    );
                  }),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  String _formatTime(DateTime time) {
    final local = time.toLocal();
    return '${local.day.toString().padLeft(2, '0')}/'
        '${local.month.toString().padLeft(2, '0')}/'
        '${local.year} ${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }
}
