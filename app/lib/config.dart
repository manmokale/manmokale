import 'package:flutter/foundation.dart';

/// Build-time configuration. Point the app at any server without code changes:
///
///   flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8080
///   flutter build apk --release --dart-define=API_BASE_URL=https://api.example.com
class AppConfig {
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    // 10.0.2.2 is the host machine as seen from the Android emulator.
    defaultValue: 'http://10.0.2.2:8080',
  );

  /// Sign in with Google: OAuth client IDs (public, not secrets). The server
  /// accepts ID tokens for these (backend config auth.google.client_ids).
  static const googleWebClientId =
      '529336548546-r8cl18302hb8cjv11uu64lhbfflvkrhf.apps.googleusercontent.com';
  static const googleIosClientId =
      '529336548546-sj12e15i7ht61ctqmpkfd4678fojevm4.apps.googleusercontent.com';

  /// Phone (OTP) login: on for dev builds (a plain http server), off for
  /// production ones (https) where Google sign-in is the way in. Turn it on
  /// anyway with --dart-define=PHONE_LOGIN=true.
  static final bool phoneLogin =
      const bool.fromEnvironment('PHONE_LOGIN') ||
      !apiBaseUrl.startsWith('https://');

  /// The admin app, which signs in through this one (see services/handoff).
  static const adminUrl = String.fromEnvironment(
    'ADMIN_URL',
    defaultValue: 'https://admin.preetoo.com',
  );

  static Uri http(String path) => Uri.parse('$apiBaseUrl$path');

  /// A link to a page of the web app, to share: the site this page came
  /// from on the web, the server the app talks to elsewhere (the web app is
  /// served from the same address).
  static String webLink(String path) {
    final base = kIsWeb ? Uri.base.origin : apiBaseUrl;
    return '${base.replaceFirst(RegExp(r'/+$'), '')}$path';
  }

  static Uri ws(String path, String token) {
    final base = apiBaseUrl.replaceFirst(RegExp(r'^http'), 'ws');
    return Uri.parse('$base$path?token=${Uri.encodeQueryComponent(token)}');
  }
}
