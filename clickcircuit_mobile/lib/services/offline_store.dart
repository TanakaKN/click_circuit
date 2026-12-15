import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:isar_community/isar.dart';
import 'package:path_provider/path_provider.dart';

import 'app_error_handler.dart';

part 'offline_store.g.dart';

@collection
class OfflineSnapshot {
  Id id = Isar.autoIncrement;

  @Index(unique: true, replace: true)
  late String key;

  late String payloadJson;
  DateTime updatedAt = DateTime.now();
}

@collection
class OfflineUser {
  Id id = Isar.autoIncrement;

  @Index(unique: true, replace: true)
  late String username;

  late String role;
  String branchId = '';
  String branchName = '';
  String shopId = '';
  late String passwordVerifier;
  DateTime lastServerValidation = DateTime.now();
  bool active = true;
}

@collection
class OfflineEvent {
  Id id = Isar.autoIncrement;

  @Index(unique: true, replace: true)
  late String eventId;

  late String eventType;
  late String actorUsername;
  late String payloadJson;
  String status = 'pending';
  int attempts = 0;
  String lastError = '';
  DateTime createdAt = DateTime.now();
}

class OfflineStore {
  OfflineStore._();

  static Isar? _instance;
  static Future<Isar>? _opening;

  /// Widget tests set this to keep snapshots in memory (Isar needs native code).
  @visibleForTesting
  static Map<String, String>? testMemorySnapshots;

  static Future<Isar> get database async {
    if (_instance != null) return _instance!;
    final opening = _opening ??= _open();
    try {
      return await opening;
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  static Future<void> initialize() async {
    await database;
  }

  static Future<Isar> _open() async {
    final directory = await getApplicationDocumentsDirectory();
    final database = await Isar.open(
      [OfflineSnapshotSchema, OfflineUserSchema, OfflineEventSchema],
      directory: directory.path,
      name: 'clickcircuit_offline',
    );
    _instance = database;
    return database;
  }

  static Future<void> saveSnapshot(
    String key,
    Map<String, dynamic> payload,
  ) async {
    final memory = testMemorySnapshots;
    if (memory != null) {
      memory[key] = jsonEncode(payload);
      return;
    }
    final isar = await database;
    final snapshot = OfflineSnapshot()
      ..key = key
      ..payloadJson = jsonEncode(payload)
      ..updatedAt = DateTime.now();
    await isar.writeTxn(() => isar.offlineSnapshots.put(snapshot));
  }

  static Future<Map<String, dynamic>?> readSnapshot(String key) async {
    final memory = testMemorySnapshots;
    if (memory != null) {
      final stored = memory[key];
      if (stored == null) return null;
      final decoded = jsonDecode(stored);
      return decoded is Map
          ? decoded.map((key, value) => MapEntry(key.toString(), value))
          : null;
    }
    final isar = await database;
    final snapshot = await isar.offlineSnapshots
        .where()
        .keyEqualTo(key)
        .findFirst();
    if (snapshot == null) return null;
    final decoded = jsonDecode(snapshot.payloadJson);
    if (decoded is! Map) return null;
    return decoded.map((key, value) => MapEntry(key.toString(), value));
  }

  static Future<void> removeSnapshot(String key) async {
    final isar = await database;
    await isar.writeTxn(() async {
      final snapshot = await isar.offlineSnapshots
          .where()
          .keyEqualTo(key)
          .findFirst();
      if (snapshot != null) {
        await isar.offlineSnapshots.delete(snapshot.id);
      }
    });
  }

  static Future<void> decrementCachedStock({
    required String branchId,
    required Map<String, int> quantities,
  }) async {
    final snapshot = await readSnapshot('catalogue:$branchId');
    if (snapshot == null) return;
    final stockResponse = snapshot['stock'];
    if (stockResponse is! Map) return;
    final stock = Map<String, dynamic>.from(stockResponse);
    final rawRows = stock['results'] ?? stock['stock'] ?? stock['data'];
    if (rawRows is! List) return;

    String id(dynamic value) {
      if (value is Map) return (value['id'] ?? '').toString();
      return value?.toString() ?? '';
    }

    for (final rawRow in rawRows) {
      if (rawRow is! Map) continue;
      final row = Map<String, dynamic>.from(rawRow);
      final rowBranchId = id(row['branch_id'] ?? row['branch']);
      final productId = id(row['product_id'] ?? row['product']);
      final sold = quantities[productId];
      if (rowBranchId != branchId || sold == null) continue;
      final current = double.tryParse(row['quantity']?.toString() ?? '') ?? 0;
      row['quantity'] = (current - sold).toStringAsFixed(3);
      rawRows[rawRows.indexOf(rawRow)] = row;
    }
    if (stock.containsKey('stock')) {
      stock['stock'] = rawRows;
    } else if (stock.containsKey('results')) {
      stock['results'] = rawRows;
    } else {
      stock['data'] = rawRows;
    }
    snapshot['stock'] = stock;
    final sales = snapshot['sales'] is Map
        ? Map<String, dynamic>.from(snapshot['sales'] as Map)
        : <String, dynamic>{};
    final rows = (sales['products'] is List)
        ? List<dynamic>.from(sales['products'] as List)
        : <dynamic>[];
    for (final entry in quantities.entries) {
      final index = rows.indexWhere(
        (row) => row is Map && row['product_id']?.toString() == entry.key,
      );
      final row = index < 0
          ? <String, dynamic>{'product_id': entry.key}
          : Map<String, dynamic>.from(rows[index] as Map);
      final current =
          double.tryParse(row['quantity_sold']?.toString() ?? '') ?? 0;
      row['quantity_sold'] = (current + entry.value).toString();
      if (index < 0) {
        rows.add(row);
      } else {
        rows[index] = row;
      }
    }
    sales['products'] = rows;
    snapshot['sales'] = sales;
    await saveSnapshot('catalogue:$branchId', snapshot);
  }

  static Future<void> saveUser(OfflineUser user) async {
    final isar = await database;
    await isar.writeTxn(() => isar.offlineUsers.put(user));
  }

  static Future<OfflineUser?> readUser(String username) async {
    final isar = await database;
    return isar.offlineUsers.where().usernameEqualTo(username).findFirst();
  }

  static Future<List<String>> deactivateCachedBranchManagers() async {
    final isar = await database;
    final managers = await isar.offlineUsers
        .filter()
        .roleEqualTo('branchmanager')
        .findAll();
    if (managers.isEmpty) return const [];
    await isar.writeTxn(() async {
      for (final manager in managers) {
        manager.active = false;
        await isar.offlineUsers.put(manager);
      }
    });
    return managers.map((manager) => manager.username).toList();
  }

  static Future<void> saveEvent(OfflineEvent event) async {
    final isar = await database;
    await isar.writeTxn(() async {
      final existing = await isar.offlineEvents
          .where()
          .eventIdEqualTo(event.eventId)
          .findFirst();
      if (existing != null) {
        if (!hasSameOperationDetails(existing, event)) {
          throw StateError(
            'This offline event ID is already queued for different transaction details.',
          );
        }
        return;
      }
      await isar.offlineEvents.put(event);
    });
  }

  static bool hasSameOperationDetails(
    OfflineEvent existing,
    OfflineEvent incoming,
  ) {
    return existing.eventType == incoming.eventType &&
        existing.actorUsername == incoming.actorUsername &&
        _operationPayload(existing.payloadJson) ==
            _operationPayload(incoming.payloadJson);
  }

  static String _operationPayload(String payloadJson) {
    final decoded = jsonDecode(payloadJson);
    if (decoded is! Map) {
      throw const FormatException('Invalid queued event payload.');
    }
    final payload = Map<String, dynamic>.from(decoded)
      ..remove('client_created_at');
    return jsonEncode(_canonicalize(payload));
  }

  static Object? _canonicalize(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return {for (final key in keys) key: _canonicalize(value[key])};
    }
    if (value is List) {
      return value.map(_canonicalize).toList();
    }
    return value;
  }

  static Future<List<OfflineEvent>> pendingEvents() async {
    final isar = await database;
    return isar.offlineEvents
        .filter()
        .statusEqualTo('pending')
        .sortByCreatedAt()
        .findAll();
  }

  static Future<int> pendingEventCount() async {
    final isar = await database;
    return isar.offlineEvents.filter().statusEqualTo('pending').count();
  }

  static Future<void> markEventSynced(OfflineEvent event) async {
    final isar = await database;
    await isar.writeTxn(() => isar.offlineEvents.delete(event.id));
  }

  static Future<void> markEventFailed(OfflineEvent event, Object error) async {
    final isar = await database;
    event.attempts++;
    event.lastError = ClickCircuitErrorHandler.message(error);
    await isar.writeTxn(() => isar.offlineEvents.put(event));
  }

  static Future<void> markEventDeferred(
    OfflineEvent event,
    String message,
  ) async {
    final isar = await database;
    event.lastError = message;
    await isar.writeTxn(() => isar.offlineEvents.put(event));
  }
}
