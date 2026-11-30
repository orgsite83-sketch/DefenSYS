import 'package:meta/meta.dart';

import '../auth/auth_storage_keys.dart';

/// Non-web fallback (tests / desktop) — uses in-memory map.
class SessionStorageImpl implements SessionStorageBase {
  SessionStorageImpl._();

  static final Map<String, String> _memory = {};

  static Future<SessionStorageBase> create({required bool rememberMe}) async {
    return SessionStorageImpl._();
  }

  static Future<SessionStorageBase?> tryRestoreFromLocalStorage() async => null;

  @override
  Future<String?> readRefresh() async => _memory[AuthStorageKeys.refresh];

  @override
  Future<void> writeRefresh(String? value) async {
    if (value == null) {
      _memory.remove(AuthStorageKeys.refresh);
    } else {
      _memory[AuthStorageKeys.refresh] = value;
    }
  }

  @override
  Future<String?> readUserJson() async => _memory[AuthStorageKeys.user];

  @override
  Future<void> writeUserJson(String? value) async {
    if (value == null) {
      _memory.remove(AuthStorageKeys.user);
    } else {
      _memory[AuthStorageKeys.user] = value;
    }
  }

  @override
  Future<String?> readAccess() async => _memory[AuthStorageKeys.access];

  @override
  Future<void> writeAccess(String? value) async {
    if (value == null) {
      _memory.remove(AuthStorageKeys.access);
    } else {
      _memory[AuthStorageKeys.access] = value;
    }
  }

  @override
  Future<void> clearAuth() async {
    _memory.remove(AuthStorageKeys.refresh);
    _memory.remove(AuthStorageKeys.access);
    _memory.remove(AuthStorageKeys.user);
  }

  @override
  Future<void> clearOtherWebStores(bool rememberMe) async {}

  @override
  Future<String?> readNewerRefresh(String sent) async =>
      SessionStorageBase.newerRefreshForTesting?.call(sent);
}

// No-ops on non-web platforms.
void installWebStorageListener(void Function(Map<String, dynamic> data) onMessage) {}

void broadcastAuthToTabs(Map<String, dynamic> payload) {}

abstract class SessionStorageBase {
  Future<String?> readRefresh();
  Future<void> writeRefresh(String? value);
  Future<String?> readAccess();
  Future<void> writeAccess(String? value);
  Future<String?> readUserJson();
  Future<void> writeUserJson(String? value);
  Future<void> clearAuth();
  Future<void> clearOtherWebStores(bool rememberMe);

  /// A refresh token newer than [sent] that another tab of this browser stored for the same user
  /// (refresh tokens rotate, so a duplicate tab can hold an already-used one). Null when none.
  Future<String?> readNewerRefresh(String sent) async =>
      newerRefreshForTesting?.call(sent);

  /// Lets tests simulate another browser tab having already rotated the refresh token.
  @visibleForTesting
  static Future<String?> Function(String sent)? newerRefreshForTesting;
}
