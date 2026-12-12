import 'dart:convert';

import 'package:clickcircuit_mobile/services/offline_store.dart';
import 'package:clickcircuit_mobile/services/transaction_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  late List<OfflineEvent> queuedEvents;

  OfflineEvent event({
    String eventId = 'event-1',
    String amount = '10.00',
    String clientCreatedAt = '2026-01-01T10:00:00Z',
  }) {
    return OfflineEvent()
      ..eventId = eventId
      ..eventType = 'sale'
      ..actorUsername = 'owner'
      ..payloadJson = jsonEncode({
        'client_event_id': eventId,
        'client_created_at': clientCreatedAt,
        'amount': amount,
      })
      ..createdAt = DateTime.utc(2026, 1, 1);
  }

  void installQueueOverrides() {
    TransactionSyncService.pendingEventsOverride = () async => queuedEvents
        .where((queued) => queued.status == 'pending')
        .toList();
    TransactionSyncService.pendingEventCountOverride = () async =>
        queuedEvents.where((queued) => queued.status == 'pending').length;
    TransactionSyncService.markEventSyncedOverride = (queued) async {
      queuedEvents.removeWhere((item) => item.eventId == queued.eventId);
    };
    TransactionSyncService.markEventDeferredOverride = (queued, message) async {
      queued.lastError = message;
    };
    TransactionSyncService.markEventFailedOverride = (queued, error) async {
      queued.attempts++;
      queued.lastError = error.toString();
    };
  }

  setUp(() async {
    await TransactionSyncService.resetForTesting();
    queuedEvents = [];
    installQueueOverrides();
  });

  tearDown(() async {
    await TransactionSyncService.resetForTesting();
  });

  test('event ID reuse permits timestamp drift but rejects changed details',
      () {
    final original = event();
    final replayWithChangedDeviceTime = event(
      clientCreatedAt: '2026-01-02T10:00:00Z',
    );
    final changedAmount = event(amount: '12.00');

    expect(
      OfflineStore.hasSameOperationDetails(
        original,
        replayWithChangedDeviceTime,
      ),
      isTrue,
    );
    expect(
      OfflineStore.hasSameOperationDetails(original, changedAmount),
      isFalse,
    );
  });

  test('closed-shop deferral retains event until confirmed server success',
      () async {
    queuedEvents.add(event());
    var submissions = 0;
    TransactionSyncService.connectivityCheckOverride = () async => true;
    TransactionSyncService.tokenLookupOverride = (_) async => 'test-token';
    TransactionSyncService.requestOverride = (path, token, payload, patch) async {
      submissions++;
      expect(path, '/api/sales/checkout/');
      expect(payload['client_event_id'], 'event-1');
      return submissions == 1
          ? http.Response(
              jsonEncode({
                'code': 'sync_deferred_shop_closed',
                'detail': 'Open at 09:00.',
              }),
              423,
            )
          : http.Response('{"detail":"recorded"}', 201);
    };

    await TransactionSyncService.syncPending();
    expect(queuedEvents, hasLength(1));
    expect(queuedEvents.single.lastError, contains('shop is closed'));

    await TransactionSyncService.resetForTesting();
    installQueueOverrides();
    expect(queuedEvents, hasLength(1));

    TransactionSyncService.connectivityCheckOverride = () async => true;
    TransactionSyncService.tokenLookupOverride = (_) async => 'test-token';
    TransactionSyncService.requestOverride = (path, token, payload, patch) async {
      submissions++;
      expect(payload['client_event_id'], 'event-1');
      return http.Response('{"detail":"recorded"}', 201);
    };
    await TransactionSyncService.syncPending();

    expect(submissions, 2);
    expect(queuedEvents, isEmpty);
    expect(TransactionSyncService.lastError, isNull);
  });

  test('server failures retain queued events for another attempt', () async {
    queuedEvents.add(event());
    TransactionSyncService.connectivityCheckOverride = () async => true;
    TransactionSyncService.tokenLookupOverride = (_) async => 'test-token';
    TransactionSyncService.requestOverride = (_, _, _, _) async =>
        http.Response('{"detail":"temporary failure"}', 503);

    await TransactionSyncService.syncPending();

    expect(queuedEvents, hasLength(1));
    expect(queuedEvents.single.status, 'pending');
    expect(queuedEvents.single.attempts, 1);
  });

  test('every configured timed interval has retry timing; manual does not',
      () {
    const timedIntervals = {
      '30_seconds',
      '2_minutes',
      '5_minutes',
      '15_minutes',
      '30_minutes',
      '1_hour',
      '1_day',
      '7_days',
      '30_days',
    };
    for (final interval in timedIntervals) {
      expect(
        TransactionSyncService.retryDelayFor(interval),
        isNotNull,
        reason: '$interval must be retryable',
      );
    }
    expect(TransactionSyncService.retryDelayFor('manual'), isNull);
    expect(TransactionSyncService.retryDelayFor('instant'), isNull);
  });
}
