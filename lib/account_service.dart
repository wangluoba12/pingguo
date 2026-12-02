import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_language.dart';

const accountApiBase = String.fromEnvironment(
  'ACCOUNT_API_BASE',
  defaultValue: 'http://103.240.198.122',
);

class AccountException implements Exception {
  const AccountException(this.message, {this.code});

  final String message;
  final int? code;

  @override
  String toString() => message;
}

class AccountUser {
  const AccountUser({
    required this.userId,
    required this.userName,
    this.nickName = '',
    this.groupId = 0,
    this.groupName = '',
    this.points = 0,
    this.portrait = '',
    this.vipExpireTime = 0,
  });

  factory AccountUser.fromJson(Map<String, dynamic> json) => AccountUser(
    userId: (json['user_id'] as num?)?.toInt() ?? 0,
    userName: json['user_name'] as String? ?? '',
    nickName: json['nick_name'] as String? ?? '',
    groupId: (json['group_id'] as num?)?.toInt() ?? 0,
    groupName: json['group_name'] as String? ?? '',
    points: (json['points'] as num?)?.toInt() ?? 0,
    portrait: json['user_portrait'] as String? ?? '',
    vipExpireTime: (json['vip_expire_time'] as num?)?.toInt() ?? 0,
  );

  final int userId;
  final String userName;
  final String nickName;
  final int groupId;
  final String groupName;
  final int points;
  final String portrait;
  final int vipExpireTime;

  String get displayName => nickName.isNotEmpty ? nickName : userName;
}

class AccountLoginResult {
  const AccountLoginResult({required this.token, required this.user});

  final String token;
  final AccountUser user;
}

class AccountService {
  AccountService({this.baseUrl = accountApiBase, Duration? timeout})
    : _timeout = timeout ?? const Duration(seconds: 20);

  final String baseUrl;
  final Duration _timeout;

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, String> fields, {
    Map<String, String>? headers,
  }) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.postUrl(_uri(path));
      request.headers.contentType =
          ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      if (headers != null) {
        headers.forEach((name, value) => request.headers.set(name, value));
      }
      request.write(_formEncode(fields));
      final response = await request.close().timeout(_timeout);
      final body = await response.transform(utf8.decoder).join();
      final Map<String, dynamic> json;
      try {
        json = jsonDecode(body) as Map<String, dynamic>;
      } catch (_) {
        throw AccountException(tr('服务器响应异常'));
      }
      if (response.statusCode >= 400) {
        throw AccountException(
          (json['msg'] as String?) ?? tr('请求失败'),
          code: response.statusCode,
        );
      }
      return json;
    } on SocketException {
      throw AccountException(tr('无法连接服务器，请检查网络'));
    } on TimeoutException {
      throw AccountException(tr('请求超时'));
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _get(
    String path, {
    Map<String, String>? headers,
  }) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.getUrl(_uri(path));
      if (headers != null) {
        headers.forEach((name, value) => request.headers.set(name, value));
      }
      final response = await request.close().timeout(_timeout);
      final body = await response.transform(utf8.decoder).join();
      final Map<String, dynamic> json;
      try {
        json = jsonDecode(body) as Map<String, dynamic>;
      } catch (_) {
        throw AccountException(tr('服务器响应异常'));
      }
      if (response.statusCode >= 400) {
        throw AccountException(
          (json['msg'] as String?) ?? tr('请求失败'),
          code: response.statusCode,
        );
      }
      return json;
    } on SocketException {
      throw AccountException(tr('无法连接服务器，请检查网络'));
    } on TimeoutException {
      throw AccountException(tr('请求超时'));
    } finally {
      client.close(force: true);
    }
  }

  static String _formEncode(Map<String, String> fields) {
    final parts = <String>[];
    fields.forEach((key, value) {
      parts.add(
        '${Uri.encodeComponent(key)}=${Uri.encodeComponent(value)}',
      );
    });
    return parts.join('&');
  }

  Future<void> register(String userName, String password) async {
    final json = await _post('/api.php/user/register', {
      'user_name': userName,
      'user_pwd': password,
      'user_pwd2': password,
    });
    final code = json['code'];
    if (code != 1) {
      throw AccountException(
        (json['msg'] as String?) ?? tr('注册失败'),
        code: code is num ? code.toInt() : null,
      );
    }
  }

  Future<AccountLoginResult> login(String userName, String password) async {
    final json = await _post('/api.php/auth/jwt', {
      'user_name': userName,
      'user_pwd': password,
    });
    final code = json['code'];
    if (code != 1) {
      throw AccountException(
        (json['msg'] as String?) ?? tr('登录失败'),
        code: code is num ? code.toInt() : null,
      );
    }
    final info = json['info'];
    if (info is! Map) {
      throw AccountException(tr('登录响应异常'));
    }
    final token = info['access_token'] as String? ?? '';
    if (token.isEmpty) {
      throw AccountException(tr('未获取到登录凭证'));
    }
    final user = await me(token);
    return AccountLoginResult(token: token, user: user);
  }

  Future<AccountUser> me(String token) async {
    final json = await _get('/api.php/auth/me', headers: {
      'Authorization': 'Bearer $token',
    });
    final info = json['info'];
    if (info is! Map) {
      throw AccountException(tr('获取用户信息失败'));
    }
    final isLogin = info['is_login'];
    if (isLogin != 1) {
      throw AccountException(tr('登录状态失效，请重新登录'));
    }
    return AccountUser.fromJson(Map<String, dynamic>.from(info));
  }
}
