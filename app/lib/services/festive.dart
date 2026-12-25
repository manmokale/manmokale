import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// A festive look from the server (GET /v1/theme), live between its dates.
class FestiveTheme {
  FestiveTheme({
    required this.name,
    required this.to,
    required this.greeting,
    required this.emoji,
    required this.effect,
    required this.background,
    required this.blobs,
  });

  final String name;
  final DateTime to;
  final String greeting; // a strings key
  final String emoji;
  final String effect; // "snow" or ""
  final List<Color> background; // 3 or empty
  final List<Color> blobs; // 3 or empty

  bool get snow => effect == 'snow';

  static FestiveTheme? fromJson(Object? j) {
    if (j is! Map) return null;
    return FestiveTheme(
      name: j['name'] as String? ?? '',
      to: DateTime.tryParse(j['to'] as String? ?? '') ?? DateTime(2000),
      greeting: j['greeting'] as String? ?? '',
      emoji: j['emoji'] as String? ?? '',
      effect: j['effect'] as String? ?? '',
      background: _colors(j['background']),
      blobs: _colors(j['blobs']),
    );
  }

  static List<Color> _colors(Object? v) {
    if (v is! List || v.length != 3) return const [];
    final out = <Color>[];
    for (final s in v) {
      final n = int.tryParse('$s'.replaceFirst('#', ''), radix: 16);
      if (n == null) return const [];
      out.add(Color(0xFF000000 | n));
    }
    return out;
  }
}

/// The festive look in use, if any. A plain notifier so widgets anywhere
/// (the page background included) can follow it without a provider.
class Festive {
  Festive._();

  /// The look in use: the server's festive theme, unless switched off.
  static final current = ValueNotifier<FestiveTheme?>(null);

  /// The festive theme the server has on now, used or not.
  static final offered = ValueNotifier<FestiveTheme?>(null);

  /// The person wants festive looks (Profile settings); off = the usual look.
  static final enabled = ValueNotifier<bool>(true);
  static const _enabledKey = 'festive_enabled';

  static void _apply() => current.value = enabled.value ? offered.value : null;

  static Future<void> setEnabled(bool on) async {
    enabled.value = on;
    _apply();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, on);
  }

  /// The person closed this theme's banner (the snow stays).
  static final hidden = ValueNotifier<bool>(false);

  static String _key(String name) => 'festive_hidden_$name';

  /// Asks the server; failures leave the app in its normal look.
  static Future<void> load(Api api) async {
    try {
      final res = await api.get('/v1/theme');
      final t = FestiveTheme.fromJson(res is Map ? res['theme'] : null);
      final prefs = await SharedPreferences.getInstance();
      enabled.value = prefs.getBool(_enabledKey) ?? true;
      if (t != null && t.to.isAfter(DateTime.now())) {
        hidden.value = prefs.getBool(_key(t.name)) ?? false;
        offered.value = t;
      } else {
        offered.value = null;
      }
      _apply();
    } catch (e) {
      debugPrint('festive theme: $e');
    }
  }

  static Future<void> hide() async {
    final t = current.value;
    if (t == null) return;
    hidden.value = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key(t.name), true);
  }
}
