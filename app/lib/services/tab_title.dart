import 'dart:async';

import 'title/title_stub.dart'
    if (dart.library.js_interop) 'title/title_web.dart';

/// Flashes the browser tab's title (web only; elsewhere it does nothing),
/// so someone in another tab sees that a friend is calling.
class TabTitle {
  static Timer? _timer;
  static String? _original;
  static int _token = 0;

  /// Starts flashing; returns a token for [stop].
  static int flash(String message) {
    _stop();
    _original = getTitle();
    var on = false;
    void tick() {
      on = !on;
      setTitle(on ? message : _original!);
    }

    tick();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => tick());
    return ++_token;
  }

  /// Stops the flash started with [token] (a newer flash keeps going).
  static void stop(int token) {
    if (token == _token) _stop();
  }

  static void _stop() {
    _timer?.cancel();
    _timer = null;
    if (_original != null) setTitle(_original!);
    _original = null;
  }
}
