import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

class AppLanguage {
  AppLanguage(this.code, this.name, this.native, this.ui, this.talk);
  final String code, name, native;
  final bool ui, talk;

  factory AppLanguage.fromJson(Map<String, dynamic> j) => AppLanguage(
    j['code'],
    j['name'],
    j['native'],
    j['ui'] == true,
    j['talk'] == true,
  );
}

/// UI strings come from the backend (config/strings.yaml) and are cached on
/// the device, so translations change without an app release.
class I18n extends ChangeNotifier {
  I18n(this._api);
  final Api _api;

  static const _fallback = {
    'app_name': 'Manmokale',
    'choose_language': 'Choose app language',
    'continue': 'Continue',
    'error_generic': 'Something went wrong. Please try again.',
    'free_call': 'Free',
    'per_min': '{amount}/min',
    'earnings_stats': 'Earnings & stats',
    'logout_confirm': 'Log out of Manmokale on this device?',
    'otp_already_sent': 'An OTP was already sent. Please enter it, or wait 30 seconds to get a new one.',
    'try_again': 'Try again',
  };

  String? lang; // null until the user picks one
  Map<String, String> _strings = Map.of(_fallback);
  List<AppLanguage> languages = [];

  List<AppLanguage> get uiLanguages => languages.where((l) => l.ui).toList();
  List<AppLanguage> get talkLanguages =>
      languages.where((l) => l.talk).toList();

  String languageName(String code) {
    for (final l in languages) {
      if (l.code == code) return l.native;
    }
    return code;
  }

  /// t('in_call', {'name': 'Asha'}) -> "Talking with Asha"
  String t(String key, [Map<String, Object> params = const {}]) {
    var s = _strings[key] ?? key;
    params.forEach((k, v) => s = s.replaceAll('{$k}', '$v'));
    return s;
  }

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    lang = prefs.getString('ui_lang');
    final cachedLangs = prefs.getString('languages');
    if (cachedLangs != null) _setLanguages(jsonDecode(cachedLangs));
    final cached = prefs.getString('strings_${lang ?? 'en'}');
    if (cached != null) {
      _strings = {
        ..._fallback,
        ...Map<String, String>.from(jsonDecode(cached)),
      };
    }
    notifyListeners();
    // Refresh in the background; cached copy keeps the app usable offline.
    refresh();
  }

  Future<void> refresh() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final langs = await _api.get('/v1/i18n/languages');
      prefs.setString('languages', jsonEncode(langs));
      _setLanguages(langs);
      await _loadStrings(lang ?? 'en');
    } catch (e) {
      debugPrint('i18n refresh failed: $e');
    }
  }

  Future<void> setLanguage(String code) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ui_lang', code);
    lang = code;
    await _loadStrings(code);
  }

  void _setLanguages(dynamic data) {
    languages = (data['languages'] as List)
        .map((j) => AppLanguage.fromJson(j))
        .toList();
    notifyListeners();
  }

  Future<void> _loadStrings(String code) async {
    final res = await _api.get('/v1/i18n/strings/$code');
    final strings = Map<String, String>.from(res['strings']);
    final prefs = await SharedPreferences.getInstance();
    prefs.setString('strings_$code', jsonEncode(strings));
    _strings = {..._fallback, ...strings};
    notifyListeners();
  }

  /// Maps a backend error code to a localized message.
  String error(Object e) {
    if (e is ApiException && _strings.containsKey(e.code)) return t(e.code);
    if (e is String && _strings.containsKey(e)) return t(e);
    return t('error_generic');
  }
}
