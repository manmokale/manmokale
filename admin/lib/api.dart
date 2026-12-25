import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where the API is: API_BASE_URL at build time, else this page's own site
/// (in production the admin app is served from preetoo.com/admin).
String apiBase() {
  const fromBuild = String.fromEnvironment('API_BASE_URL');
  if (fromBuild.isNotEmpty) return fromBuild.replaceFirst(RegExp(r'/+$'), '');
  return Uri.base.origin;
}

class ApiException implements Exception {
  ApiException(this.status, this.code, this.message);
  final int status;
  final String code;
  final String message;
  @override
  String toString() => message.isEmpty ? code : message;
}

/// The admin API. The token is the Preetoo app's own sign-in: on the same
/// site both apps share it, so signing in to Preetoo signs in here too.
class Api extends ChangeNotifier {
  String? token;

  /// The Preetoo app keeps its sign-in under this key.
  static const _key = 'token';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    token = prefs.getString(_key);
  }

  /// Uses a pasted token (for local development, where the two apps run on
  /// different ports and so don't share storage).
  Future<void> useToken(String t) async {
    token = t.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, token!);
    notifyListeners();
  }

  Future<dynamic> get(String path) => _send('GET', path);
  Future<dynamic> post(String path, [Object? body]) =>
      _send('POST', path, body ?? const {});

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final req = http.Request(method, Uri.parse('${apiBase()}$path'))
      ..headers['Content-Type'] = 'application/json';
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    if (body != null) req.body = jsonEncode(body);
    final res = await http.Response.fromStream(
      await req.send().timeout(const Duration(seconds: 20)),
    );
    final text = utf8.decode(res.bodyBytes);
    final data = text.isEmpty ? null : jsonDecode(text);
    if (res.statusCode >= 400) {
      final m = data is Map ? data : const {};
      throw ApiException(
        res.statusCode,
        '${m['error'] ?? 'error'}',
        '${m['message'] ?? ''}',
      );
    }
    return data;
  }
}
