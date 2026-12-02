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
  static StreamSubscription<List<ConnectivityResult>>?
  _connectivitySubscription;
  static String _interval = 'manual';
  static bool _syncing = false;
  static String? lastError;
  static DateTime? lastSuccessfulSync;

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

  static Future<void> configure({
    required String token,
    required String interval,
  }) async {
    _timer?.cancel();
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
      }
    }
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

  static Future<int> pendingCount() => OfflineStore.pendingEventCount();

  static Future<void> syncPending() async {
    if (_syncing) return;
    _syncing = true;
    lastError = null;
    try {
      final connectivity = await Connectivity().checkConnectivity();
      if (connectivity.every((result) => result == ConnectivityResult.none)) {
        throw const ClickCircuitException(ClickCircuitErrorKind.noInternet);
      }

      for (final event in await OfflineStore.pendingEvents()) {
        try {
          final token = await LocalAuthService.tokenFor(event.actorUsername);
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
          final request = event.eventType == 'sync_settings'
              ? http.patch(
                  Uri.parse('${PlatformAdminApi.baseUrl}$path'),
                  headers: {
                    'Authorization': 'Token $token',
                    'Accept': 'application/json',
                    'Content-Type': 'application/json',
                  },
                  body: jsonEncode(payload),
                )
              : http.post(
                  Uri.parse('${PlatformAdminApi.baseUrl}$path'),
                  headers: {
                    'Authorization': 'Token $token',
                    'Accept': 'application/json',
                    'Content-Type': 'application/json',
                  },
                  body: jsonEncode(payload),
                );
          final response = await request.timeout(const Duration(seconds: 25));
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw ClickCircuitErrorHandler.responseException(response);
          }
          await OfflineStore.markEventSynced(event);
          lastSuccessfulSync = DateTime.now();
        } catch (error) {
          await OfflineStore.markEventFailed(event, error);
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
    }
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
