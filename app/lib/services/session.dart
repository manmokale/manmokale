import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'google_auth.dart';
import 'places.dart';

class Me {
  Me(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'];
  String get displayName => json['display_name'] ?? '';
  String get gender => json['gender'] ?? '';
  int get birthYear => json['birth_year'] ?? 0;
  List<String> get languages =>
      List<String>.from(json['languages'] ?? const []);
  bool get profileComplete => json['profile_complete'] == true;

  /// My city, with state and country (null: not picked yet).
  Place? get city => Place.fromJson(json['city']);

  /// Topics I like to talk about (ids from the topic list).
  List<String> get topics => List<String>.from(json['topics'] ?? const []);

  /// The terms version I accepted (0: none), and whether it's the current
  /// one (an older server doesn't say: then there's nothing to accept).
  int get termsVersion => (json['terms_version'] as num?)?.toInt() ?? 0;
  bool get termsAccepted => json['terms_accepted'] != false;
  String? get avatarUrl => json['avatar_url'];

  /// Listed on People for anyone to call.
  bool get publicProfile => json['public_profile'] == true;

  /// What callers pay me per minute, in paise (0 = free).
  int get ratePerMinute => (json['rate_per_minute'] as num?)?.toInt() ?? 0;
  String get bio => json['bio'] ?? '';

  /// I take video calls, and what a video minute costs (paise).
  bool get videoCalls => json['video_calls'] == true;
  int get videoRatePerMinute =>
      (json['video_rate_per_minute'] as num?)?.toInt() ?? 0;
}

/// Login state + the current user's profile.
class Session extends ChangeNotifier {
  Session(this.api);
  final Api api;

  Me? me;
  bool loading = true;

  bool get loggedIn => api.token != null && me != null;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    api.token = prefs.getString('token');
    if (api.token != null) {
      try {
        me = Me(await api.get('/v1/me'));
      } on ApiException catch (e) {
        if (e.status == 401 || e.status == 403 || e.status == 404) {
          await logout();
        }
      } catch (_) {
        // offline: stay logged out of the UI until we can reach the server
      }
    }
    loading = false;
    notifyListeners();
  }

  /// Re-reads the profile from the server (pull to refresh).
  Future<void> refresh() async {
    me = Me(await api.get('/v1/me'));
    notifyListeners();
  }

  /// Sets a new profile photo (already resized by the picker).
  Future<void> uploadAvatar(List<int> bytes, String filename) async {
    me = Me(await api.upload('/v1/me/avatar', bytes, filename));
    notifyListeners();
  }

  Future<void> removeAvatar() async {
    me = Me(await api.delete('/v1/me/avatar'));
    notifyListeners();
  }

  /// Returns the dev OTP when the server runs in dev mode.
  Future<String?> requestOtp(String phone) async {
    final res = await api.post('/v1/auth/otp/request', {'phone': phone});
    return res['dev_code'];
  }

  /// [terms]: the terms version accepted on the login screen.
  Future<void> verifyOtp(String phone, String code, {int? terms}) async {
    final res = await api.post('/v1/auth/otp/verify', {
      'phone': phone,
      'code': code,
      'terms_version': ?terms,
    });
    await _loggedIn(res);
  }

  /// Accepts the current terms (after login, when they changed).
  Future<void> acceptTerms(int version) async {
    me = Me(await api.post('/v1/me/terms', {'version': version}));
    notifyListeners();
  }

  /// Signs in with a Google ID token (the server verifies it).
  Future<void> googleLogin(String idToken, {int? terms}) async {
    final res = await api.post('/v1/auth/google', {
      'id_token': idToken,
      'terms_version': ?terms,
    });
    await _loggedIn(res);
  }

  Future<void> _loggedIn(dynamic res) async {
    api.token = res['token'];
    me = Me(res['user']);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('token', api.token!);
    notifyListeners();
  }

  Future<void> saveProfile({
    required String name,
    required String gender,
    required int birthYear,
    required List<String> languages,
    required String uiLanguage,
    int? cityId,
  }) async {
    me = Me(
      await api.put('/v1/me', {
        'display_name': name,
        'gender': gender,
        'birth_year': birthYear,
        'languages': languages,
        'ui_language': uiLanguage,
        'city_id': ?cityId,
      }),
    );
    notifyListeners();
  }

  /// The topics I like to talk about (an empty list clears them).
  Future<void> saveTopics(List<String> topics) async {
    me = Me(await api.put('/v1/me/topics', {'topics': topics}));
    notifyListeners();
  }

  /// How I take paid calls: listed on People, my rate, and a short intro.
  /// Video settings are left as they are when not given.
  Future<void> saveTalk({
    required bool public,
    required int rate,
    required String bio,
    bool? videoCalls,
    int? videoRate,
  }) async {
    me = Me(
      await api.put('/v1/me/talk', {
        'public_profile': public,
        'rate_per_minute': rate,
        'bio': bio,
        'video_calls': ?videoCalls,
        'video_rate_per_minute': ?videoRate,
      }),
    );
    notifyListeners();
  }

  /// Best effort: share a coarse location for "nearby" matching.
  Future<void> shareLocation() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.low,
        ),
      ).timeout(const Duration(seconds: 10));
      await api.put('/v1/me/location', {
        'lat': pos.latitude,
        'lng': pos.longitude,
      });
    } catch (e) {
      debugPrint('location skipped: $e');
    }
  }

  Future<Map<String, dynamic>> stats() async =>
      Map<String, dynamic>.from(await api.get('/v1/me/stats'));

  Future<void> block(String userId) => api.post('/v1/users/$userId/block');

  Future<void> report(String userId, String reason, String? callId) => api.post(
    '/v1/users/$userId/report',
    {'reason': reason, 'call_id': callId},
  );

  Future<void> logout() async {
    unawaited(GoogleAuth.signOut());
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('token');
    api.token = null;
    me = null;
    notifyListeners();
  }
}
