import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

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

  /// Plays [asset] on repeat until [stopLoop] (or another loop) replaces it.
  static Future<void> loop(String asset) async {
    if (_looping == asset) return;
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
    try {
      await _fx.stop();
      await _fx.play(AssetSource(message));
    } catch (e) {
      debugPrint('sound chime: $e');
    }
  }
}
