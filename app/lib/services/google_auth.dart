import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../config.dart';
import 'google/button_stub.dart'
    if (dart.library.js_interop) 'google/button_web.dart'
    as platform;

export 'google/button_stub.dart'
    if (dart.library.js_interop) 'google/button_web.dart'
    show GoogleButton;

/// "Continue with Google": gets a Google ID token for the server to verify.
/// Web uses Google's own button; iOS the native sheet. (Android needs its
/// own OAuth client first, so it is off there.)
class GoogleAuth {
  static bool get supported =>
      kIsWeb || defaultTargetPlatform == TargetPlatform.iOS;

  static Future<void>? _ready;

  /// Sets up the SDK once; safe to call again.
  static Future<void> init() => _ready ??= GoogleSignIn.instance.initialize(
    clientId: kIsWeb
        ? AppConfig.googleWebClientId
        : AppConfig.googleIosClientId,
  );

  /// ID tokens from completed sign-ins (the web button reports here too).
  static Stream<String> get idTokens => GoogleSignIn
      .instance
      .authenticationEvents
      .where((e) => e is GoogleSignInAuthenticationEventSignIn)
      .map(
        (e) => (e as GoogleSignInAuthenticationEventSignIn)
            .user
            .authentication
            .idToken,
      )
      .where((t) => t != null && t.isNotEmpty)
      .cast<String>();

  /// Native platforms: opens Google's sign-in sheet. Returns quietly if the
  /// person closes it.
  static Future<void> signIn() async {
    await init();
    try {
      await GoogleSignIn.instance.authenticate();
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return;
      rethrow;
    }
  }

  /// Forgets the Google account on this device (on logout), so the next
  /// sign-in can pick another one.
  static Future<void> signOut() async {
    if (!supported || _ready == null) return;
    try {
      await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }

  static bool get usesWebButton => platform.usesWebButton;
}
