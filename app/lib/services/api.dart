import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

class ApiException implements Exception {
  ApiException(this.status, this.code, this.message);
  final int status;
  final String code;
  final String message;
  @override
  String toString() => 'ApiException($status, $code, $message)';
}

/// Thin REST client. The token is set after login.
class Api {
  String? token;

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<dynamic> get(String path) => _send('GET', path);
  Future<dynamic> post(String path, [Object? body]) =>
      _send('POST', path, body);
  Future<dynamic> put(String path, [Object? body]) => _send('PUT', path, body);
  Future<dynamic> delete(String path) => _send('DELETE', path);

  /// Uploads a file as multipart field "file", with any [fields] beside it.
  /// Videos take a while on mobile data: pass a longer [timeout].
  Future<dynamic> upload(
    String path,
    List<int> bytes,
    String filename, {
    Map<String, String> fields = const {},
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final req = http.MultipartRequest('POST', AppConfig.http(path))
      ..fields.addAll(fields)
      ..files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: filename),
      );
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    return _decode(
      await http.Response.fromStream(await req.send().timeout(timeout)),
    );
  }

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final req = http.Request(method, AppConfig.http(path))
      ..headers.addAll(_headers);
    if (body != null) req.body = jsonEncode(body);
    return _decode(
      await http.Response.fromStream(
        await req.send().timeout(const Duration(seconds: 15)),
      ),
    );
  }

  dynamic _decode(http.Response res) {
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
