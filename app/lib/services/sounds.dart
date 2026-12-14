import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ringtone, ringback and the message chime.
///
/// Browsers only play sound once the person has clicked or tapped the page
/// since it loaded; before that a play is refused, which is ignored here.
class Sounds {
  static const ring = 'sounds/ring.wav'; // a friend is calling me
  static const ringback = 'sounds/ringback.wav'; // I'm calling, it rings
  static const message = 'sounds/message.wav'; // chat message, friend request

  static final _loop = AudioPlayer(playerId: 'loop');
  static final _fx = AudioPlayer(playerId: 'fx');
  static String? _looping;

  /// Ringing sounds for calls (incoming ring and ringback); kept on this device.
  static final callSounds = ValueNotifier<bool>(true);

  /// The chime for chat messages and friend requests.
  static final messageSounds = ValueNotifier<bool>(true);

  static const _callKey = 'sounds_calls', _msgKey = 'sounds_messages';

  static Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      callSounds.value = prefs.getBool(_callKey) ?? true;
      messageSounds.value = prefs.getBool(_msgKey) ?? true;
    } catch (_) {}
  }

  static Future<void> setCallSounds(bool on) async {
    callSounds.value = on;
    if (!on) await stopLoop();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_callKey, on);
  }

  static Future<void> setMessageSounds(bool on) async {
    messageSounds.value = on;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_msgKey, on);
  }

  /// Plays [asset] on repeat until [stopLoop] (or another loop) replaces it.
  static Future<void> loop(String asset) async {
    if (_looping == asset || !callSounds.value) return;
    _looping = asset;
    try {
      await _loop.stop();
      await _loop.setReleaseMode(ReleaseMode.loop);
      await _loop.play(AssetSource(asset));
    } catch (e) {
      debugPrint('sound $asset: $e');
    }
  }

  static Future<void> stopLoop() async {
    if (_looping == null) return;
    _looping = null;
    try {
      await _loop.stop();
    } catch (_) {}
  }

  /// One short chime.
  static Future<void> chime() async {
    if (!messageSounds.value) return;
    try {
      await _fx.stop();
      await _fx.play(AssetSource(message));
    } catch (e) {
      debugPrint('sound chime: $e');
    }
  }
}
