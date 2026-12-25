import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where the API is: API_BASE_URL at build time, else this page's own site
/// (admin.preetoo.com passes /v1 to the backend).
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

/// The Preetoo web app, where admins sign in (it hands the sign-in back).
const mainSite = String.fromEnvironment(
  'MAIN_URL',
  defaultValue: 'https://preetoo.com',
);

/// The admin API, with a Preetoo account's sign-in token.
class Api extends ChangeNotifier {
  String? token;

  static const _key = 'admin_token';

  /// [handedOff]: a token preetoo.com just sent back in the URL, if any.
  Future<void> load({String? handedOff}) async {
    final prefs = await SharedPreferences.getInstance();
    if (handedOff != null && handedOff.isNotEmpty) {
      await prefs.setString(_key, handedOff);
    }
    token = prefs.getString(_key);
  }

  /// Uses a pasted token (local development).
  Future<void> useToken(String t) async {
    token = t.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, token!);
    notifyListeners();
  }

  Future<void> signOut() async {
    token = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
    notifyListeners();
  }

  Future<dynamic> get(String path) => _send('GET', path);
  Future<dynamic> post(String path, [Object? body]) =>
      _send('POST', path, body ?? const {});
  Future<dynamic> put(String path, Object body) => _send('PUT', path, body);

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
