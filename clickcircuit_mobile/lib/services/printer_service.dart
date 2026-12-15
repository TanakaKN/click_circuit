import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:unified_esc_pos_printer/unified_esc_pos_printer.dart';

import 'app_error_handler.dart';
import 'platform_admin_api.dart';
import 'printer_management.dart';

class ReceiptDispatcher {
  const ReceiptDispatcher._();

  static Future<T> submitAndDispatch<T>({
    required Future<T> Function() submitTransaction,
    required bool Function() printerConnected,
    required Future<void> Function(T result) printReceipt,
    required void Function(String message) notify,
    required String Function(T result) transactionStatus,
  }) async {
    final result = await submitTransaction();
    try {
      final connected = printerConnected();
      final status = transactionStatus(result);
      if (connected) notify(status);
      dispatch(
        connected: connected,
        printReceipt: () => printReceipt(result),
        notify: notify,
        transactionStatus: status,
      );
    } catch (error, stackTrace) {
      ClickCircuitErrorHandler.log(
        'receipt dispatch could not start after transaction',
        error,
        stackTrace: stackTrace,
      );
    }
    return result;
  }

  static void dispatch({
    required bool connected,
    required Future<void> Function() printReceipt,
    required void Function(String message) notify,
    required String transactionStatus,
  }) {
    if (!connected) {
      notify('$transactionStatus. No printer connected.');
      return;
    }
    unawaited(() async {
      try {
        await printReceipt();
        notify('$transactionStatus. Receipt printed.');
      } catch (error) {
        ClickCircuitErrorHandler.log(
          'receipt printing failed after transaction',
          error,
        );
        notify('$transactionStatus, but receipt printing failed.');
      }
    }());
  }
}

const String receiptBrandName = 'DewLitePOS';
const String receiptPoweredBy = 'Powered by $receiptBrandName';

/// The header already prints "DewLitePOS" when no business name is
/// configured, so the footer credit is only added for custom business names.
bool receiptShowsPoweredBy(Map<String, String> config) =>
    config['business_name']?.isNotEmpty == true &&
    config['business_name'] != receiptBrandName;

class PrinterService {
  PrinterService._();

  static final PrinterManager _manager = PrinterManager();
  static final PrinterController controller = PrinterController(
    SharedPreferencesPrinterPersistence(),
    _UnifiedPrinterDriver(_manager),
  );
  static StreamSubscription<PrinterConnectionState>? _connectionSubscription;
  static VoidCallback? _noPrinterNotification;

  static Future<void> initialize() async {
    _connectionSubscription ??= _manager.stateStream.listen((_) {
      controller.refreshConnectionState();
      if (!_manager.isConnected) unawaited(reconnectOnResume());
    });
    await controller.load();
  }

  static Future<List<PrinterDevice>> scan() {
    return _manager.scanPrinters(
      timeout: const Duration(seconds: 8),
      types: const {PrinterConnectionType.bluetooth, PrinterConnectionType.ble},
    );
  }

  static Future<void> connect(PrinterDevice device) =>
      controller.connectAndSave(device);

  static Future<void> disconnect() => controller.disconnect();

  static bool get isConnected => _manager.isConnected;

  static PrinterDevice? get connectedDevice => _manager.connectedDevice;

  static void printAfterTransaction({
    required Future<void> Function() printReceipt,
    required void Function(String message) notify,
    required String transactionStatus,
  }) {
    ReceiptDispatcher.dispatch(
      connected: isConnected,
      printReceipt: printReceipt,
      notify: notify,
      transactionStatus: transactionStatus,
    );
  }

  static Future<PrinterDevice?> savedDevice() async {
    await controller.load();
    final id = controller.lastConnectedPrinterId;
    final printer = controller.printers.where((item) => item.id == id);
    return printer.isNotEmpty
        ? printer.first.toDevice()
        : controller.printers.isEmpty
        ? null
        : controller.printers.first.toDevice();
  }

  static Future<void> clearSavedDevice() => controller.clearAll();

  static Future<void> deleteSavedPrinter(String id) => controller.delete(id);

  static Future<void> connectSavedPrinter(String id) =>
      controller.connectSaved(id);

  static void startAfterLogin({required VoidCallback onNoPrinter}) {
    _noPrinterNotification = onNoPrinter;
    unawaited(
      controller.startAfterLogin(onAllFailed: onNoPrinter).catchError((
        Object error,
        StackTrace stackTrace,
      ) {
        ClickCircuitErrorHandler.log(
          'automatic printer reconnection failed',
          error,
          stackTrace: stackTrace,
        );
      }),
    );
  }

  static Future<void> signOut() async {
    try {
      await controller.signOut();
    } catch (error, stackTrace) {
      ClickCircuitErrorHandler.log(
        'printer reconnection cancellation during logout failed',
        error,
        stackTrace: stackTrace,
      );
    }
  }

  static Future<void> reconnectOnResume() async {
    final notify = _noPrinterNotification;
    if (notify == null) return;
    try {
      await controller.reconnectOnResume(onAllFailed: notify);
    } catch (error, stackTrace) {
      ClickCircuitErrorHandler.log(
        'printer reconnection after app resume failed',
        error,
        stackTrace: stackTrace,
      );
    }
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
          : receiptBrandName,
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
    if (receiptShowsPoweredBy(config)) {
      ticket.text(receiptPoweredBy, align: PrintAlign.center);
    }
    ticket.feed(2);
    ticket.cut();
  }

  static Future<void> printTestReceipt(PrinterDevice device) async {
    await connect(device);
    final ticket = await Ticket.create(PaperSize.mm58);
    ticket.text(
      receiptBrandName,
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
    if (!isConnected) throw StateError('No receipt printer is connected.');
    final config = await _receiptSettings(token, branchId);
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
      ticket.text('Total: ${_money(item['line_total'])}', maxCharsPerLine: 32);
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
    if (!isConnected) throw StateError('No receipt printer is connected.');
    final config = await _receiptSettings(token, branchId);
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
  }
}

class _UnifiedPrinterDriver implements PrinterConnectionDriver {
  const _UnifiedPrinterDriver(this.manager);

  final PrinterManager manager;

  @override
  bool get isConnected => manager.isConnected;

  @override
  PrinterDevice? get connectedDevice => manager.connectedDevice;

  @override
  Future<List<PrinterDevice>> scan() => manager.scanPrinters(
    timeout: const Duration(seconds: 8),
    types: const {PrinterConnectionType.bluetooth, PrinterConnectionType.ble},
  );

  @override
  Future<void> connect(PrinterDevice device, {required Duration timeout}) =>
      manager.connect(device, timeout: timeout);

  @override
  Future<void> cancelConnect() => manager.cancelConnectionAttempt();

  @override
  Future<void> disconnect() => manager.disconnect();
}
