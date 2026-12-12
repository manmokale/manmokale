import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config.dart';

/// One WebSocket to the backend for matching, signaling and call events.
/// Reconnects with backoff while a token is set.
class Realtime {
  final _messages = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get messages => _messages.stream;

  WebSocketChannel? _ch;
  String? _token;
  int _attempt = 0;
  Timer? _retry;
  final _pending = <String>[];

  bool get connected => _ch != null;

  void connect(String token) {
    if (_token == token && _ch != null) return;
    _token = token;
    _open();
  }

  void disconnect() {
    _token = null;
    _retry?.cancel();
    _ch?.sink.close();
    _ch = null;
  }

  void send(Map<String, dynamic> msg) {
    final text = jsonEncode(msg);
    if (_ch == null) {
      _pending.add(text);
      return;
    }
    _ch!.sink.add(text);
  }

  void _open() {
    final token = _token;
    if (token == null) return;
    // Works on Android and web. The server pings every 25s to keep it alive.
    final ch = WebSocketChannel.connect(AppConfig.ws('/v1/ws', token));
    _ch = ch;
    ch.ready
        .then((_) {
          _attempt = 0;
          for (final p in _pending) {
            ch.sink.add(p);
          }
          _pending.clear();
        })
        .catchError((_) {});
    ch.stream.listen(
      (data) {
        try {
          _messages.add(Map<String, dynamic>.from(jsonDecode(data as String)));
        } catch (e) {
          debugPrint('bad ws message: $e');
        }
      },
      onDone: () => _onClosed(ch),
      onError: (_) => _onClosed(ch),
      cancelOnError: true,
    );
  }

  void _onClosed(WebSocketChannel ch) {
    if (_ch != ch) return;
    _ch = null;
    if (_token == null) return;
    _messages.add({'type': 'ws.disconnected'});
    final delay = Duration(seconds: [1, 2, 4, 8, 15][_attempt.clamp(0, 4)]);
    _attempt++;
    _retry?.cancel();
    _retry = Timer(delay, _open);
  }
}
