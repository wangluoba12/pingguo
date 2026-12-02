import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_service.dart';

class AccountStore extends ChangeNotifier {
  AccountStore._(this._prefs);

  static const _tokenKey = 'account.token';
  static const _userKey = 'account.user';

  static Future<AccountStore> open(SharedPreferences prefs) async {
    final store = AccountStore._(prefs);
    await store._load();
    return store;
  }

  final SharedPreferences _prefs;

  String _token = '';
  AccountUser? _user;

  String get token => _token;
  AccountUser? get user => _user;
  bool get loggedIn => _token.isNotEmpty && _user != null;

  Future<void> _load() async {
    _token = _prefs.getString(_tokenKey) ?? '';
    final raw = _prefs.getString(_userKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final map = jsonDecode(raw);
        if (map is Map) {
          _user = AccountUser.fromJson(Map<String, dynamic>.from(map));
        }
      } catch (_) {
        _user = null;
      }
    }
    if (_token.isEmpty || _user == null) {
      await _clear();
    }
  }

  Future<void> _clear() async {
    _token = '';
    _user = null;
    await _prefs.remove(_tokenKey);
    await _prefs.remove(_userKey);
  }

  Future<void> saveLogin(AccountLoginResult result) async {
    _token = result.token;
    _user = result.user;
    await _prefs.setString(_tokenKey, _token);
    await _prefs.setString(
      _userKey,
      jsonEncode({
        'user_id': _user!.userId,
        'user_name': _user!.userName,
        'nick_name': _user!.nickName,
        'group_id': _user!.groupId,
        'group_name': _user!.groupName,
        'points': _user!.points,
        'user_portrait': _user!.portrait,
        'vip_expire_time': _user!.vipExpireTime,
      }),
    );
    notifyListeners();
  }

  Future<void> logout() async {
    await _clear();
    notifyListeners();
  }
}
