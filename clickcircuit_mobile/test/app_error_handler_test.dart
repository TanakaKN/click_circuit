import 'dart:async';

import 'package:clickcircuit_mobile/services/app_error_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  test('classifies connection, timeout, and local storage failures', () {
    expect(
      ClickCircuitErrorHandler.message(
        Exception('SocketException: Failed host lookup'),
      ),
      ClickCircuitErrorHandler.noInternetMessage,
    );
    expect(
      ClickCircuitErrorHandler.message(
        Exception('SocketException: Connection refused'),
      ),
      ClickCircuitErrorHandler.serverUnavailableMessage,
    );
    expect(
      ClickCircuitErrorHandler.message(TimeoutException('secret detail')),
      ClickCircuitErrorHandler.timeoutMessage,
    );
    expect(
      ClickCircuitErrorHandler.message(Exception('MDBX error: secret detail')),
      ClickCircuitErrorHandler.localStorageMessage,
    );
  });

  test('maps authentication, permission, and server responses safely', () {
    expect(
      ClickCircuitErrorHandler.message(
        ClickCircuitErrorHandler.responseException(
          http.Response('{"detail":"expired"}', 401),
        ),
      ),
      ClickCircuitErrorHandler.sessionExpiredMessage,
    );
    expect(
      ClickCircuitErrorHandler.message(
        ClickCircuitErrorHandler.responseException(
          http.Response('{"detail":"forbidden"}', 403),
        ),
      ),
      ClickCircuitErrorHandler.permissionDeniedMessage,
    );
    expect(
      ClickCircuitErrorHandler.message(
        ClickCircuitErrorHandler.responseException(
          http.Response('<html>traceback secret</html>', 500),
        ),
      ),
      ClickCircuitErrorHandler.serverUnavailableMessage,
    );
  });

  test(
    'classifies a closed-shop response as deferred without losing the event',
    () {
      final deferred = ClickCircuitErrorHandler.responseException(
        http.Response(
          '{"code":"sync_deferred_shop_closed","detail":"Open at 09:00."}',
          423,
        ),
      );

      expect(deferred.kind, ClickCircuitErrorKind.syncDeferred);
      expect(
        ClickCircuitErrorHandler.message(deferred),
        'Synchronization is deferred because the shop is closed. Open at 09:00.',
      );
      expect(
        ClickCircuitErrorHandler.isTransactionOutcomeUnknown(deferred),
        isFalse,
      );
    },
  );

  test('preserves safe validation and hides technical response data', () {
    expect(
      ClickCircuitErrorHandler.message(
        ClickCircuitErrorHandler.responseException(
          http.Response('{"quantity":["Insufficient stock."]}', 400),
        ),
      ),
      'Insufficient stock.',
    );
    expect(
      ClickCircuitErrorHandler.message(
        Exception('FormatException: <html>database secret</html>'),
      ),
      ClickCircuitErrorHandler.unexpectedMessage,
    );
    expect(
      ClickCircuitErrorHandler.message(
        Exception('https://internal.example/api/stacktrace'),
      ),
      ClickCircuitErrorHandler.unexpectedMessage,
    );
    expect(
      ClickCircuitErrorHandler.message(
        Exception('Django error in /app/views.py:42 at 10.1.2.3:8000'),
      ),
      ClickCircuitErrorHandler.unexpectedMessage,
    );
    expect(
      ClickCircuitErrorHandler.message(Exception('password=private-value')),
      ClickCircuitErrorHandler.unexpectedMessage,
    );
  });

  test('treats unexpected successful responses as generic failures', () {
    expect(
      () => ClickCircuitErrorHandler.decodeResponse(
        http.Response('<html>internal traceback</html>', 200),
      ),
      throwsA(
        isA<ClickCircuitException>().having(
          (error) => error.kind,
          'kind',
          ClickCircuitErrorKind.unexpected,
        ),
      ),
    );
  });

  test('queues only unresolved idempotent transaction outcomes', () {
    expect(
      ClickCircuitErrorHandler.isTransactionOutcomeUnknown(
        const ClickCircuitException(ClickCircuitErrorKind.timeout),
      ),
      isTrue,
    );
    expect(
      ClickCircuitErrorHandler.isTransactionOutcomeUnknown(
        const ClickCircuitException(ClickCircuitErrorKind.unexpected),
      ),
      isTrue,
    );
    expect(
      ClickCircuitErrorHandler.isTransactionOutcomeUnknown(
        const ClickCircuitException(
          ClickCircuitErrorKind.validation,
          businessMessage: 'Insufficient stock.',
        ),
      ),
      isFalse,
    );
  });

  test(
    'treats retryable server contention as queueable, not authorization',
    () {
      final busy = ClickCircuitErrorHandler.responseException(
        http.Response('{"detail":"retry same request"}', 503),
      );
      final unauthorized = ClickCircuitErrorHandler.responseException(
        http.Response('{"detail":"expired"}', 401),
      );
      final forbidden = ClickCircuitErrorHandler.responseException(
        http.Response('{"detail":"forbidden"}', 403),
      );

      expect(ClickCircuitErrorHandler.isSafeToQueue(busy), isTrue);
      expect(
        ClickCircuitErrorHandler.isTransactionOutcomeUnknown(busy),
        isTrue,
      );
      expect(
        ClickCircuitErrorHandler.isTransactionOutcomeUnknown(unauthorized),
        isFalse,
      );
      expect(
        ClickCircuitErrorHandler.isTransactionOutcomeUnknown(forbidden),
        isFalse,
      );
    },
  );
}
