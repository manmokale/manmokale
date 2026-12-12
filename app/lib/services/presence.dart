import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'realtime.dart';

/// Live counts of people online / talking / searching.
/// Updated by server pushes over the WebSocket; [refresh] fetches it over REST
/// for screens without a socket (login).
class Presence extends ChangeNotifier {
  Presence(this._api, Realtime rt) {
    _sub = rt.messages.listen((m) {
      if (m['type'] == 'presence') _set(m);
    });
  }

  final Api _api;
  late final StreamSubscription _sub;

  int? online; // null until we know
  int talking = 0;
  int searching = 0;

  Future<void> refresh() async {
    try {
      _set(Map<String, dynamic>.from(await _api.get('/v1/presence')));
    } catch (e) {
      debugPrint('presence refresh failed: $e');
    }
  }

  void _set(Map<String, dynamic> m) {
    online = (m['online'] as num?)?.toInt() ?? 0;
    talking = (m['talking'] as num?)?.toInt() ?? 0;
    searching = (m['searching'] as num?)?.toInt() ?? 0;
    notifyListeners();
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

/// 950 -> "950", 1234 -> "1.2K", 2500000 -> "2.5M"
String compactCount(int n) {
  if (n < 1000) return '$n';
  if (n < 1000000) return '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}K';
  return '${(n / 1000000).toStringAsFixed(1)}M';
}
