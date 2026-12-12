import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'reload/reload_stub.dart'
    if (dart.library.js_interop) 'reload/reload_web.dart';

/// Keeps a long-open browser tab on the deployed build. CI compiles the app
/// with `--dart-define=BUILD_ID=<sha>` and writes the same id to /build.txt;
/// when they differ, the tab is running an old build and reloads itself.
class Updater {
  static const buildId = String.fromEnvironment('BUILD_ID');

  static bool get _enabled => kIsWeb && buildId.isNotEmpty;

  /// True if a newer build is deployed. Never throws; offline = not stale.
  static Future<bool> isStale() async {
    if (!_enabled) return false;
    try {
      final uri = Uri.base.resolve(
        '/build.txt?t=${DateTime.now().millisecondsSinceEpoch}',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 3));
      final live = res.body.trim();
      return res.statusCode == 200 && live.isNotEmpty && live != buildId;
    } catch (_) {
      return false;
    }
  }

  /// Reloads the page if a newer build is deployed. Returns true if reloading.
  static Future<bool> reloadIfStale() async {
    if (await isStale()) {
      reloadPage();
      return true;
    }
    return false;
  }

  /// Checks every [every] and reloads when [canReload] says the user is idle.
  static Timer? watch(
    bool Function() canReload, {
    Duration every = const Duration(minutes: 2),
  }) {
    if (!_enabled) return null;
    return Timer.periodic(every, (_) async {
      if (canReload()) await reloadIfStale();
    });
  }
}
