import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'app_error_handler.dart';
import 'offline_store.dart';

class LocalAuthService {
  LocalAuthService._();

  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();
  static const Duration _offlineGrace = Duration(days: 30);

  static Future<void> cacheOnlineAccount({
    required String username,
    required String password,
    required String token,
    required Map<String, dynamic> user,
  }) async {
    if (_isLegacyManager(user['role'])) {
      throw const ClickCircuitException(ClickCircuitErrorKind.permissionDenied);
    }
    final normalizedUsername = username.trim().toLowerCase();
    final secret = await _deviceSecret();
    if (secret == null) {
      throw StateError('Secure device storage is unavailable.');
    }
    final verifier = Hmac(
      sha256,
      utf8.encode(secret),
    ).convert(utf8.encode(password)).toString();
    final branch = user['branch'] is Map
        ? Map<String, dynamic>.from(user['branch'] as Map)
        : <String, dynamic>{};
    final shop = user['shop'] is Map
        ? Map<String, dynamic>.from(user['shop'] as Map)
        : <String, dynamic>{};
    final localUser = OfflineUser()
      ..username = normalizedUsername
      ..role = user['role']?.toString() ?? ''
      ..branchId = (user['branch_id'] ?? branch['id'] ?? '').toString()
      ..branchName = (user['branch_name'] ?? branch['name'] ?? '').toString()
      ..shopId = (user['shop_id'] ?? shop['id'] ?? '').toString()
      ..passwordVerifier = verifier
      ..lastServerValidation = DateTime.now()
      ..active = user['is_active'] != false;
    await OfflineStore.saveUser(localUser);
    await _secureStorage.write(
      key: _tokenKey(normalizedUsername),
      value: token,
    );
    await _secureStorage.write(
      key: 'clickcircuit_active_username',
      value: normalizedUsername,
    );
  }

  static Future<OfflineUser?> authenticateOffline({
    required String username,
    required String password,
  }) async {
    final normalizedUsername = username.trim().toLowerCase();
    final user = await OfflineStore.readUser(normalizedUsername);
    if (user == null || !user.active) return null;
    if (_isLegacyManager(user.role)) return null;
    if (DateTime.now().difference(user.lastServerValidation) > _offlineGrace) {
      return null;
    }
    final secret = await _deviceSecret(create: false);
    if (secret == null) return null;
    final expected = Hmac(
      sha256,
      utf8.encode(secret),
    ).convert(utf8.encode(password)).toString();
    if (!_constantTimeEquals(expected, user.passwordVerifier)) return null;
    await _secureStorage.write(
      key: 'clickcircuit_active_username',
      value: normalizedUsername,
    );
    return user;
  }

  static Future<String?> activeUsername() =>
      _secureStorage.read(key: 'clickcircuit_active_username');

  static Future<String?> tokenFor(String username) =>
      _secureStorage.read(key: _tokenKey(username.trim().toLowerCase()));

  static Future<void> updateLocalPassword({
    required String username,
    required String newPassword,
  }) async {
    final normalizedUsername = username.trim().toLowerCase();
    final user = await OfflineStore.readUser(normalizedUsername);
    final secret = await _deviceSecret(create: false);
    if (user == null || secret == null) return;
    user
      ..passwordVerifier = Hmac(
        sha256,
        utf8.encode(secret),
      ).convert(utf8.encode(newPassword)).toString()
      ..lastServerValidation = DateTime.now();
    await OfflineStore.saveUser(user);
  }

  static Future<void> renameLocalUser({
    required String oldUsername,
    required String newUsername,
  }) async {
    final oldKey = oldUsername.trim().toLowerCase();
    final newKey = newUsername.trim().toLowerCase();
    final user = await OfflineStore.readUser(oldKey);
    if (user == null) return;
    user.username = newKey;
    await OfflineStore.saveUser(user);
    final token = await tokenFor(oldKey);
    if (token != null) {
      await _secureStorage.write(key: _tokenKey(newKey), value: token);
      await _secureStorage.delete(key: _tokenKey(oldKey));
    }
    if (await activeUsername() == oldKey) {
      await _secureStorage.write(
        key: 'clickcircuit_active_username',
        value: newKey,
      );
    }
  }

  static Future<void> clearSavedToken(String username) =>
      _secureStorage.delete(key: _tokenKey(username.trim().toLowerCase()));

  static Future<void> retireCachedBranchManagers() async {
    final usernames = await OfflineStore.deactivateCachedBranchManagers();
    final active = await activeUsername();
    for (final username in usernames) {
      await clearSavedToken(username);
      if (active == username) {
        await _secureStorage.delete(key: 'clickcircuit_active_username');
      }
    }
  }

  static Future<String?> _deviceSecret({bool create = true}) async {
    final stored = await _secureStorage.read(key: 'clickcircuit_device_secret');
    if (stored != null) return stored;
    if (!create) return null;
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final value = base64UrlEncode(bytes);
    await _secureStorage.write(key: 'clickcircuit_device_secret', value: value);
    return value;
  }

  static String _tokenKey(String username) =>
      'clickcircuit_token_${base64Url.encode(utf8.encode(username))}';

  static bool _isLegacyManager(Object? role) =>
      role?.toString().toLowerCase().replaceAll(RegExp(r'[\s_-]'), '') ==
      'branchmanager';

  static bool _constantTimeEquals(String first, String second) {
    if (first.length != second.length) return false;
    var difference = 0;
    for (var index = 0; index < first.length; index++) {
      difference |= first.codeUnitAt(index) ^ second.codeUnitAt(index);
    }
    return difference == 0;
  }
}
