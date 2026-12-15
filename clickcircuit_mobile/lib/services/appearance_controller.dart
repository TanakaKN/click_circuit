import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owns the active appearance. Only an authenticated Shop Owner can have a
/// Dark appearance; every other session (Teller, admin, signed out) is Light.
///
/// The Shop Owner's choice is stored per account (`appearance.owner.id.<id>`),
/// never as one global flag, so it cannot leak to another account on a shared
/// device.
class AppearanceController extends ChangeNotifier {
  AppearanceController();

  static final AppearanceController instance = AppearanceController();

  static const _keyPrefix = 'appearance.owner.';
  static const _aliasPrefix = 'appearance.alias.';
  static const _dark = 'dark';
  static const _light = 'light';

  ThemeMode _mode = ThemeMode.light;
  String? _ownerKey;
  int _session = 0;

  ThemeMode get mode => _mode;

  /// True only while a Shop Owner is signed in.
  bool get canChange => _ownerKey != null;

  static String _clean(String value) => value.trim().toLowerCase();

  static String? _legacyKey(String username) {
    final name = _clean(username);
    return name.isEmpty ? null : '$_keyPrefix$name';
  }

  static String _idKey(String userId) =>
      '$_keyPrefix'
      'id.${userId.trim()}';

  static String _aliasKey(String username) =>
      '$_aliasPrefix${_clean(username)}';

  /// Called after a successful login for the account's role.
  ///
  /// The preference is keyed by the stable server user id. Offline logins have
  /// no id, so they use the username -> id alias recorded at the last online
  /// login, and finally the legacy username key.
  Future<void> startSession({
    required bool isShopOwner,
    required String username,
    String userId = '',
  }) async {
    final session = ++_session;
    final id = userId.trim();
    final legacyKey = isShopOwner ? _legacyKey(username) : null;
    _ownerKey = legacyKey;
    var next = ThemeMode.light;
    if (legacyKey != null) {
      var key = legacyKey;
      try {
        final prefs = await SharedPreferences.getInstance();
        final aliasKey = _aliasKey(username);
        final knownId = id.isNotEmpty ? id : (prefs.getString(aliasKey) ?? '');
        if (knownId.isNotEmpty) {
          key = _idKey(knownId);
          if (id.isNotEmpty) await prefs.setString(aliasKey, id);
        }
        var saved = prefs.getString(key);
        if (saved == null && key != legacyKey) {
          // Migrate a preference saved before ids were used.
          final legacy = prefs.getString(legacyKey);
          if (legacy != null) {
            saved = legacy;
            await prefs.setString(key, legacy);
            await prefs.remove(legacyKey);
          }
        }
        if (saved == _dark) next = ThemeMode.dark;
      } catch (_) {
        // An unreadable preference must never block login; stay Light.
      }
      // A different account may have signed in while this read was pending.
      if (_session != session) return;
      _ownerKey = key;
    }
    _setMode(next, force: true);
  }

  /// Called on logout / when the login screen is shown.
  void endSession() {
    _session++;
    final hadOwner = _ownerKey != null;
    _ownerKey = null;
    _setMode(ThemeMode.light, force: hadOwner);
  }

  /// Persists and applies the Shop Owner's choice. Ignored without an active
  /// Shop Owner session, so Tellers can never enable Dark mode.
  Future<void> setOwnerMode(ThemeMode mode) async {
    final key = _ownerKey;
    if (key == null) return;
    final next = mode == ThemeMode.dark ? ThemeMode.dark : ThemeMode.light;
    _setMode(next);
    try {
      await (await SharedPreferences.getInstance()).setString(
        key,
        next == ThemeMode.dark ? _dark : _light,
      );
    } catch (_) {
      // The appearance still applies for this session if storage fails.
    }
  }

  // [force] also notifies when only [canChange] changed (selector visibility).
  void _setMode(ThemeMode next, {bool force = false}) {
    if (_mode == next && !force) return;
    _mode = next;
    notifyListeners();
  }
}
