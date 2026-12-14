import 'dart:async';

import 'package:clickcircuit_mobile/services/printer_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an unavailable printer never starts printing', () {
    var prints = 0;
    final messages = <String>[];
    ReceiptDispatcher.dispatch(
      connected: false,
      transactionStatus: 'Payment completed',
      notify: messages.add,
      printReceipt: () async {
        prints++;
      },
    );

    expect(prints, 0);
    expect(messages, ['Payment completed. No printer connected.']);
  });

  test('printing does not wait or retry after a transaction', () async {
    final completion = Completer<void>();
    var prints = 0;
    final messages = <String>[];
    ReceiptDispatcher.dispatch(
      connected: true,
      transactionStatus: 'Sale completed',
      notify: messages.add,
      printReceipt: () {
        prints++;
        return completion.future;
      },
    );

    expect(prints, 1);
    expect(messages, isEmpty);
    completion.completeError(StateError('printer disconnected'));
    await Future<void>.delayed(Duration.zero);
    expect(prints, 1);
    expect(messages, ['Sale completed, but receipt printing failed.']);
  });

  test(
    'POS sale submission succeeds without Bluetooth and is not resubmitted',
    () async {
      var submissions = 0;
      var prints = 0;
      final messages = <String>[];
      final result = await ReceiptDispatcher.submitAndDispatch<String>(
        submitTransaction: () async {
          submissions++;
          return 'sale-123';
        },
        printerConnected: () => false,
        printReceipt: (_) async => prints++,
        notify: messages.add,
        transactionStatus: (_) => 'Sale completed',
      );

      expect(result, 'sale-123');
      expect(submissions, 1);
      expect(prints, 0);
      expect(messages, ['Sale completed. No printer connected.']);
    },
  );

  test(
    'creditor payment commits once before asynchronous receipt failure',
    () async {
      final printCompletion = Completer<void>();
      var paymentsSubmitted = 0;
      var printAttempts = 0;
      final messages = <String>[];
      final payment = await ReceiptDispatcher.submitAndDispatch<String>(
        submitTransaction: () async {
          paymentsSubmitted++;
          return 'payment-456';
        },
        printerConnected: () => true,
        printReceipt: (_) {
          printAttempts++;
          return printCompletion.future;
        },
        notify: messages.add,
        transactionStatus: (_) => 'Payment completed',
      );

      expect(payment, 'payment-456');
      expect(paymentsSubmitted, 1);
      expect(printAttempts, 1);
      expect(messages, ['Payment completed']);

      printCompletion.completeError(StateError('printer disconnected'));
      await Future<void>.delayed(Duration.zero);

      expect(paymentsSubmitted, 1);
      expect(printAttempts, 1);
      expect(messages, [
        'Payment completed',
        'Payment completed, but receipt printing failed.',
      ]);
    },
  );

  test(
    'printer status failure cannot turn a committed transaction into failure',
    () async {
      var submissions = 0;
      var prints = 0;
      final result = await ReceiptDispatcher.submitAndDispatch<String>(
        submitTransaction: () async {
          submissions++;
          return 'payment-789';
        },
        printerConnected: () => throw StateError('Bluetooth unavailable'),
        printReceipt: (_) async => prints++,
        notify: (_) {},
        transactionStatus: (_) => 'Payment completed',
      );

      expect(result, 'payment-789');
      expect(submissions, 1);
      expect(prints, 0);
    },
  );
}
