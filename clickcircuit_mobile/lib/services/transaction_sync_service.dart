import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:workmanager/workmanager.dart';

import 'offline_store.dart';
import 'local_auth_service.dart';
import 'platform_admin_api.dart';
import 'app_error_handler.dart';

class TransactionSyncService {
  TransactionSyncService._();

  static Timer? _timer;
  static Timer? _closedShopRetryTimer;
  static StreamSubscription<List<ConnectivityResult>>?
  _connectivitySubscription;
  static String _interval = 'manual';
  static bool _syncing = false;
  static String? lastError;
  static DateTime? lastSuccessfulSync;
  @visibleForTesting
  static Future<bool> Function()? connectivityCheckOverride;
  @visibleForTesting
  static Future<String?> Function(String)? tokenLookupOverride;
  @visibleForTesting
  static Future<http.Response> Function(
    String path,
    String token,
    Map<String, dynamic> payload,
    bool patch,
  )?
  requestOverride;
  @visibleForTesting
  static Future<List<OfflineEvent>> Function()? pendingEventsOverride;
  @visibleForTesting
  static Future<int> Function()? pendingEventCountOverride;
  @visibleForTesting
  static Future<void> Function(OfflineEvent)? markEventSyncedOverride;
  @visibleForTesting
  static Future<void> Function(OfflineEvent, String)?
  markEventDeferredOverride;
  @visibleForTesting
  static Future<void> Function(OfflineEvent, Object)? markEventFailedOverride;

  static const intervalLabels = <String, String>{
    'instant': 'Instantly',
    '30_seconds': 'Every 30 seconds',
    '2_minutes': 'Every 2 minutes',
    '5_minutes': 'Every 5 minutes',
    '15_minutes': 'Every 15 minutes',
    '30_minutes': 'Every 30 minutes',
    '1_hour': 'Every hour',
    '1_day': 'Every day',
    '7_days': 'Every 7 days',
    '30_days': 'Every 30 days',
    'manual': 'Manual only',
  };

  static bool get _supportsBackgroundTasks =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Duration? _durationFor(String interval) => switch (interval) {
    '30_seconds' => const Duration(seconds: 30),
    '2_minutes' => const Duration(minutes: 2),
    '5_minutes' => const Duration(minutes: 5),
    '15_minutes' => const Duration(minutes: 15),
    '30_minutes' => const Duration(minutes: 30),
    '1_hour' => const Duration(hours: 1),
    '1_day' => const Duration(days: 1),
    '7_days' => const Duration(days: 7),
    '30_days' => const Duration(days: 30),
    _ => null,
  };

  @visibleForTesting
  static Duration? retryDelayFor(String interval) => _durationFor(interval);

  @visibleForTesting
  static Future<void> resetForTesting() async {
    _timer?.cancel();
    _timer = null;
    _closedShopRetryTimer?.cancel();
    _closedShopRetryTimer = null;
    await _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    connectivityCheckOverride = null;
    tokenLookupOverride = null;
    requestOverride = null;
    pendingEventsOverride = null;
    pendingEventCountOverride = null;
    markEventSyncedOverride = null;
    markEventDeferredOverride = null;
    markEventFailedOverride = null;
    _interval = 'manual';
    _syncing = false;
    lastError = null;
    lastSuccessfulSync = null;
  }

  static Future<void> configure({
    required String token,
    required String interval,
  }) async {
    _timer?.cancel();
    _closedShopRetryTimer?.cancel();
    _closedShopRetryTimer = null;
    _connectivitySubscription ??= Connectivity().onConnectivityChanged.listen((
      results,
    ) {
      if (_interval == 'instant' &&
          results.any((result) => result != ConnectivityResult.none)) {
        unawaited(syncPending());
      }
    });
    if (_supportsBackgroundTasks) {
      await Workmanager().cancelByUniqueName('clickcircuit-periodic-sync');
      await Workmanager().cancelByUniqueName('clickcircuit-retry-sync');
    }
    _interval = intervalLabels.containsKey(interval) ? interval : 'manual';
    await OfflineStore.saveSnapshot('sync_interval', {'value': _interval});

    if (_interval == 'instant') {
      await syncPending();
      return;
    }
    final duration = _durationFor(_interval);
    if (duration != null) {
      _timer = Timer.periodic(duration, (_) => syncPending());
      if (_supportsBackgroundTasks && duration >= const Duration(minutes: 15)) {
        await Workmanager().registerPeriodicTask(
          'clickcircuit-periodic-sync',
          'clickcircuit-sync',
          frequency: duration,
          existingWorkPolicy: ExistingPeriodicWorkPolicy.replace,
        );
      } else if (_supportsBackgroundTasks &&
          await _pendingEventCount() > 0) {
        await _scheduleBackgroundRetry(duration);
      }
    }
  }

  static Future<void> runBackgroundSync() async {
    final savedInterval = await readPolicy();
    _interval = intervalLabels.containsKey(savedInterval)
        ? savedInterval!
        : 'manual';
    await syncPending();
  }

  static Future<String> enqueue({
    required String eventType,
    required String actorUsername,
    required Map<String, dynamic> payload,
    String? eventId,
  }) async {
    final stableEventId = eventId ?? _uuidV4();
    final eventPayload = <String, dynamic>{
      ...payload,
      'client_event_id': stableEventId,
    };
    eventPayload.putIfAbsent(
      'client_created_at',
      () => DateTime.now().toUtc().toIso8601String(),
    );
    await OfflineStore.saveEvent(
      OfflineEvent()
        ..eventId = stableEventId
        ..eventType = eventType
        ..actorUsername = actorUsername
        ..payloadJson = jsonEncode(eventPayload)
        ..createdAt = DateTime.now(),
    );
    if (_interval == 'instant') {
      unawaited(syncPending());
    }
    return stableEventId;
  }

  static String newEventId() => _uuidV4();

  static Future<int> pendingCount() => _pendingEventCount();

  static Future<List<OfflineEvent>> _pendingEvents() =>
      pendingEventsOverride?.call() ?? OfflineStore.pendingEvents();

  static Future<int> _pendingEventCount() =>
      pendingEventCountOverride?.call() ?? OfflineStore.pendingEventCount();

  static Future<void> _markEventSynced(OfflineEvent event) =>
      markEventSyncedOverride?.call(event) ??
      OfflineStore.markEventSynced(event);

  static Future<void> _markEventDeferred(
    OfflineEvent event,
    String message,
  ) =>
      markEventDeferredOverride?.call(event, message) ??
      OfflineStore.markEventDeferred(event, message);

  static Future<void> _markEventFailed(
    OfflineEvent event,
    Object error,
  ) =>
      markEventFailedOverride?.call(event, error) ??
      OfflineStore.markEventFailed(event, error);

  static Future<void> syncPending() async {
    if (_syncing) return;
    _syncing = true;
    lastError = null;
    try {
      final hasConnectivity = connectivityCheckOverride != null
          ? await connectivityCheckOverride!()
          : (await Connectivity().checkConnectivity()).any(
              (result) => result != ConnectivityResult.none,
            );
      if (!hasConnectivity) {
        throw const ClickCircuitException(ClickCircuitErrorKind.noInternet);
      }

      for (final event in await _pendingEvents()) {
        try {
          final token = tokenLookupOverride != null
              ? await tokenLookupOverride!(event.actorUsername)
              : await LocalAuthService.tokenFor(event.actorUsername);
          if (token == null || token.isEmpty) {
            throw StateError(
              'The originating user must sign in online before this event can sync.',
            );
          }
          final payload = jsonDecode(event.payloadJson);
          if (payload is! Map) {
            throw const FormatException('Invalid queued event.');
          }
          final path = switch (event.eventType) {
            'sale' => '/api/sales/checkout/',
            'credit_payment' => '/api/creditors/payments/',
            'cash_out' => '/api/sales/cash-outs/',
            'cash_book' => '/api/sales/cash-book/',
            'stock_receive' => '/api/inventory/stock/receive/',
            'stock_adjust' => '/api/inventory/stock/adjust/',
            'sync_settings' => '/api/shops/owners/sync-settings/',
            _ => throw StateError('Unsupported queued event type.'),
          };
          final eventPayload = Map<String, dynamic>.from(payload);
          final sender = requestOverride;
          final Future<http.Response> request;
          if (sender != null) {
            request = sender(
                  path,
                  token,
                  eventPayload,
                  event.eventType == 'sync_settings',
                );
          } else {
            request = _sendRequest(
              path,
              token,
              eventPayload,
              event.eventType == 'sync_settings',
            );
          }
          final response = await request.timeout(const Duration(seconds: 25));
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw ClickCircuitErrorHandler.responseException(response);
          }
          await _markEventSynced(event);
          _closedShopRetryTimer?.cancel();
          _closedShopRetryTimer = null;
          lastSuccessfulSync = DateTime.now();
        } catch (error) {
          if (error is ClickCircuitException &&
              error.kind == ClickCircuitErrorKind.syncDeferred) {
            final message = ClickCircuitErrorHandler.message(error);
            await _markEventDeferred(event, message);
            lastError = message;
            if (_interval == 'instant') {
              _closedShopRetryTimer ??= Timer.periodic(
                const Duration(minutes: 5),
                (_) => unawaited(syncPending()),
              );
            }
            break;
          }
          await _markEventFailed(event, error);
          lastError = ClickCircuitErrorHandler.message(error);
          if (error is ClickCircuitException &&
              (error.statusCode == 401 || error.statusCode == 403)) {
            break;
          }
        }
      }
    } catch (error) {
      lastError = ClickCircuitErrorHandler.message(error);
    } finally {
      _syncing = false;
      if (_supportsBackgroundTasks && _interval != 'manual') {
        try {
          if (await _pendingEventCount() > 0) {
            final interval = _durationFor(_interval);
            if (_interval == 'instant' ||
                (interval != null && interval < const Duration(minutes: 15))) {
              await _scheduleBackgroundRetry(
                _interval == 'instant' ? const Duration(minutes: 5) : interval!,
              );
            }
          }
        } catch (error) {
          lastError = ClickCircuitErrorHandler.message(error);
        }
      }
    }
  }

  static Future<void> _scheduleBackgroundRetry(Duration delay) async {
    if (!_supportsBackgroundTasks) return;
    await Workmanager().registerOneOffTask(
      'clickcircuit-retry-sync',
      'clickcircuit-sync',
      initialDelay: delay,
      existingWorkPolicy: ExistingWorkPolicy.replace,
    );
  }

  static Future<http.Response> _sendRequest(
    String path,
    String token,
    Map<String, dynamic> payload,
    bool patch,
  ) {
    final uri = Uri.parse('${PlatformAdminApi.baseUrl}$path');
    final headers = {
      'Authorization': 'Token $token',
      'Accept': 'application/json',
      'Content-Type': 'application/json',
    };
    final body = jsonEncode(payload);
    return patch
        ? http.patch(uri, headers: headers, body: body)
        : http.post(uri, headers: headers, body: body);
  }

  static Future<String?> readPolicy() async {
    final snapshot = await OfflineStore.readSnapshot('sync_interval');
    return snapshot?['value']?.toString();
  }

  static String _uuidV4() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}
