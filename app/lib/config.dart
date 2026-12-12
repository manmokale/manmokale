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

  static Uri http(String path) => Uri.parse('$apiBaseUrl$path');

  static Uri ws(String path, String token) {
    final base = apiBaseUrl.replaceFirst(RegExp(r'^http'), 'ws');
    return Uri.parse('$base$path?token=${Uri.encodeQueryComponent(token)}');
  }
}
