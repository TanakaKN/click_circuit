import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unified_esc_pos_printer/unified_esc_pos_printer.dart';

import 'app_error_handler.dart';
import 'platform_admin_api.dart';

class PrinterService {
  PrinterService._();

  static final PrinterManager _manager = PrinterManager();

  static Future<List<PrinterDevice>> scan() {
    return _manager.scanPrinters(
      timeout: const Duration(seconds: 8),
      types: const {PrinterConnectionType.bluetooth, PrinterConnectionType.ble},
    );
  }

  static Future<void> connect(PrinterDevice device) async {
    await _manager.connect(device);
    await _saveDevice(device);
  }

  static Future<void> disconnect() => _manager.disconnect();

  static Future<PrinterDevice?> savedDevice() async {
    final preferences = await SharedPreferences.getInstance();
    final type = preferences.getString('printer_type');
    final name = preferences.getString('printer_name') ?? 'Receipt printer';
    if (type == 'bluetooth') {
      final address = preferences.getString('printer_address');
      if (address != null && address.isNotEmpty) {
        return BluetoothPrinterDevice(name: name, address: address);
      }
    } else if (type == 'ble') {
      final deviceId = preferences.getString('printer_device_id');
      if (deviceId != null && deviceId.isNotEmpty) {
        return BlePrinterDevice(name: name, deviceId: deviceId);
      }
    }
    return null;
  }

  static Future<void> clearSavedDevice() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove('printer_type');
    await preferences.remove('printer_name');
    await preferences.remove('printer_address');
    await preferences.remove('printer_device_id');
    await disconnect();
  }

  static Future<Map<String, String>> _receiptSettings(
    String? token,
    String? branchId,
  ) async {
    if (token == null ||
        branchId == null ||
        token.isEmpty ||
        branchId.isEmpty) {
      return {};
    }
    try {
      final response = await http
          .get(
            Uri.parse(
              '${PlatformAdminApi.baseUrl}/api/shops/branches/$branchId/receipt-settings/',
            ),
            headers: {'Authorization': 'Token $token'},
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        ClickCircuitErrorHandler.log(
          'receipt configuration request failed',
          ClickCircuitErrorHandler.responseException(response),
        );
        return {};
      }
      final data = ClickCircuitErrorHandler.decodeResponse(response);
      if (data is! Map) {
        ClickCircuitErrorHandler.log(
          'receipt configuration response was invalid',
          const ClickCircuitException(ClickCircuitErrorKind.unexpected),
        );
        return {};
      }
      return data.map(
        (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
      );
    } catch (error, stackTrace) {
      ClickCircuitErrorHandler.log(
        'receipt configuration unavailable; using receipt defaults',
        error,
        stackTrace: stackTrace,
      );
      return {};
    }
  }

  static String _money(dynamic raw) {
    final amount =
        double.tryParse(
          (raw ?? '0')
              .toString()
              .replaceAll(',', '')
              .replaceAll('USD', '')
              .trim(),
        ) ??
        0;
    final fixed = amount.abs().toStringAsFixed(2).split('.');
    final grouped = fixed.first.replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'),
      (_) => ',',
    );
    return '${amount < 0 ? '-' : ''}USD $grouped.${fixed.last}';
  }

  static String _signedBalance(dynamic raw) {
    final amount = double.tryParse((raw ?? '0').toString()) ?? 0;
    return amount < 0
        ? '+${_money(-amount)} (CUSTOMER CREDIT)'
        : '${_money(amount)} (OWING)';
  }

  static String paymentBalanceLabel(String? balance, {bool estimated = false}) {
    return balance == null
        ? 'Balance left: Pending sync'
        : 'Balance left${estimated ? ' (estimated)' : ''}: ${_money(balance)}';
  }

  static void _header(
    Ticket ticket,
    Map<String, String> config,
    String fallbackBranch,
  ) {
    ticket.text(
      config['business_name']?.isNotEmpty == true
          ? config['business_name']!
          : 'CLICKCIRCUIT',
      align: PrintAlign.center,
      style: const PrintTextStyle(bold: true),
    );
    ticket.text(
      config['branch_name']?.isNotEmpty == true
          ? config['branch_name']!
          : fallbackBranch,
      align: PrintAlign.center,
    );
    for (final key in ['phone_numbers', 'address']) {
      final value = config[key];
      if (value != null && value.trim().isNotEmpty) {
        ticket.text(value, align: PrintAlign.center);
      }
    }
    ticket.separator();
  }

  static void _footer(Ticket ticket, Map<String, String> config) {
    ticket.separator();
    ticket.text(
      config['footer_message']?.isNotEmpty == true
          ? config['footer_message']!
          : 'Thank you for shopping with us!',
      align: PrintAlign.center,
    );
    ticket.feed(2);
    ticket.cut();
  }

  static Future<void> printTestReceipt(PrinterDevice device) async {
    await connect(device);
    final ticket = await Ticket.create(PaperSize.mm58);
    ticket.text(
      'CLICKCIRCUIT',
      align: PrintAlign.center,
      style: const PrintTextStyle(bold: true),
      linesAfter: 1,
    );
    ticket.separator();
    ticket.text('Printer test successful', align: PrintAlign.center);
    ticket.text(DateTime.now().toLocal().toString());
    ticket.feed(2);
    ticket.cut();
    await _manager.printTicket(ticket);
    await _manager.waitWriteComplete();
    await disconnect();
  }

  static Future<void> printSaleReceipt({
    required String branchName,
    required String receiptNumber,
    required String paymentMethod,
    required String total,
    required List<Map<String, dynamic>> items,
    String? customerName,
    String? amountPaid,
    String? changeGiven,
    String? updatedOwingBalance,
    String? tellerName,
    String? token,
    String? branchId,
  }) async {
    final device = await savedDevice();
    if (device == null) throw StateError('No receipt printer is configured.');
    final config = await _receiptSettings(token, branchId);
    await _manager.connect(device);
    try {
      final ticket = await Ticket.create(PaperSize.mm58);
      _header(ticket, config, branchName);
      final isCredit = paymentMethod.toLowerCase() == 'credit';
      ticket.text(
        isCredit ? 'CREDIT SALE' : 'CASH SALE',
        align: PrintAlign.center,
        style: const PrintTextStyle(bold: true),
      );
      ticket.text('Receipt: $receiptNumber');
      if (tellerName != null && tellerName.isNotEmpty) {
        ticket.text('Teller: $tellerName');
      }
      ticket.separator();
      for (final item in items) {
        final name = item['product_name']?.toString() ?? 'Product';
        final quantity = item['quantity']?.toString() ?? '1';
        ticket.text('$name  x $quantity', maxCharsPerLine: 32);
        ticket.text(
          'Total: ${_money(item['line_total'])}',
          maxCharsPerLine: 32,
        );
      }
      ticket.separator();
      ticket.text(
        'TOTAL COST: ${_money(total)}',
        style: const PrintTextStyle(bold: true),
      );
      if (isCredit) {
        ticket.text('Creditor: ${customerName ?? 'Unknown'}');
        ticket.text(
          updatedOwingBalance == null
              ? 'Updated balance: Pending sync'
              : 'Updated balance: ${_signedBalance(updatedOwingBalance)}',
        );
      } else {
        ticket.text('Amount paid: ${_money(amountPaid)}');
        ticket.text('Change: ${_money(changeGiven)}');
      }
      _footer(ticket, config);
      await _manager.printTicket(ticket);
      await _manager.waitWriteComplete();
    } finally {
      await disconnect();
    }
  }

  static Future<void> printCreditorPaymentReceipt({
    required String creditorName,
    required String receiptReference,
    required String amount,
    required String paymentMethod,
    required String branchName,
    required String? balance,
    bool balanceEstimated = false,
    String? tellerName,
    String? token,
    String? branchId,
  }) async {
    final device = await savedDevice();
    if (device == null) throw StateError('No receipt printer is configured.');
    final config = await _receiptSettings(token, branchId);
    await _manager.connect(device);
    try {
      final ticket = await Ticket.create(PaperSize.mm58);
      _header(ticket, config, branchName);
      ticket.text(
        'CREDITOR REPAYMENT',
        align: PrintAlign.center,
        style: const PrintTextStyle(bold: true),
      );
      ticket.text('Receipt: $receiptReference');
      if (tellerName != null && tellerName.isNotEmpty) {
        ticket.text('Teller: $tellerName');
      }
      ticket.text('Creditor: $creditorName');
      ticket.text('Method: ${paymentMethod.toUpperCase()}');
      ticket.separator();
      ticket.text(
        'Amount received: ${_money(amount)}',
        style: const PrintTextStyle(bold: true),
      );
      ticket.text(paymentBalanceLabel(balance, estimated: balanceEstimated));
      _footer(ticket, config);
      await _manager.printTicket(ticket);
      await _manager.waitWriteComplete();
    } finally {
      await disconnect();
    }
  }

  static Future<void> _saveDevice(PrinterDevice device) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('printer_name', device.name);
    if (device is BluetoothPrinterDevice) {
      await preferences.setString('printer_type', 'bluetooth');
      await preferences.setString('printer_address', device.address);
      await preferences.remove('printer_device_id');
    } else if (device is BlePrinterDevice) {
      await preferences.setString('printer_type', 'ble');
      await preferences.setString('printer_device_id', device.deviceId);
      await preferences.remove('printer_address');
    }
  }
}
