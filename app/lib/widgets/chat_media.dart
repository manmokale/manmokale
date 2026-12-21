import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:audioplayers/audioplayers.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../services/friends.dart';
import '../services/i18n.dart';
import '../theme.dart';
import 'photo_viewer.dart';

/// What a message shows in one line (the friends list): its text, or
/// "📷 Photo" and the like for media.
String messagePreview(I18n i18n, ChatMsg m) {
  final req = m.giftRequest;
  if (req != null) {
    return i18n.t('gift_request_preview', {'emoji': req['emoji'] ?? ''});
  }
  final label = switch (m.mediaKind) {
    'image' => i18n.t('media_photo'),
    'video' => i18n.t('media_video'),
    'voice' => i18n.t('media_voice'),
    _ => m.body,
  };
  return m.price > 0 ? '🔒 $label' : label;
}

/// 0:07, 1:23, 12:05.
String formatDuration(Duration d) {
  final s = d.inSeconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

// ---------------------------------------------------------------- links

/// http(s) links and www. addresses. Trailing punctuation is not part of it.
final _linkPattern = RegExp(
  r'(?:https?://|www\.)[^\s<>"]+',
  caseSensitive: false,
);
const _trailing = '.,;:!?)]}\'"';

/// Text whose links open in the browser when tapped.
class LinkText extends StatefulWidget {
  const LinkText(this.text, {super.key, required this.style, this.linkColor});
  final String text;
  final TextStyle style;
  final Color? linkColor;

  @override
  State<LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<LinkText> {
  final _taps = <TapGestureRecognizer>[];

  void _clear() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  Future<void> _open(String link) async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = context.read<I18n>().t('link_failed');
    final uri = Uri.tryParse(link.contains('://') ? link : 'https://$link');
    var ok = false;
    if (uri != null) {
      try {
        ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {}
    }
    if (!ok) messenger.showSnackBar(SnackBar(content: Text(failed)));
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _linkPattern.allMatches(widget.text)) {
      var link = m.group(0)!;
      while (link.isNotEmpty && _trailing.contains(link[link.length - 1])) {
        link = link.substring(0, link.length - 1);
      }
      if (m.start > at) {
        spans.add(TextSpan(text: widget.text.substring(at, m.start)));
      }
      final tap = TapGestureRecognizer()..onTap = () => _open(link);
      _taps.add(tap);
      spans.add(
        TextSpan(
          text: link,
          recognizer: tap,
          mouseCursor: SystemMouseCursors.click,
          style: TextStyle(
            color: widget.linkColor,
            decoration: TextDecoration.underline,
            decorationColor: widget.linkColor ?? widget.style.color,
          ),
        ),
      );
      at = m.start + link.length;
    }
    if (at < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(at)));
    }
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}

// ---------------------------------------------------------------- photo

/// A photo in the chat; tap for full screen. Before upload, the local copy.
class ChatImage extends StatelessWidget {
  const ChatImage({super.key, required this.m});
  final ChatMsg m;

  @override
  Widget build(BuildContext context) {
    final w = (m.media?['width'] as num?)?.toDouble() ?? 0;
    final h = (m.media?['height'] as num?)?.toDouble() ?? 0;
    // Keep the bubble's shape before the picture loads; not too tall or thin.
    final ratio = w > 0 && h > 0 ? (w / h).clamp(0.6, 1.8) : 1.0;
    final url = m.mediaUrl;
    final Widget image = m.localBytes != null
        ? Image.memory(m.localBytes!, fit: BoxFit.cover)
        : url != null
        ? Image(
            image: CachedNetworkImageProvider(url),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) =>
                const _MediaError(Icons.broken_image_rounded),
          )
        : const _MediaError(Icons.broken_image_rounded);
    return GestureDetector(
      onTap: url == null ? null : () => showPhoto(context, url),
      child: SizedBox(
        width: 220,
        child: AspectRatio(
          aspectRatio: ratio,
          child: ColoredBox(
            color: AppColors.muted.withValues(alpha: 0.12),
            child: image,
          ),
        ),
      ),
    );
  }
}

class _MediaError extends StatelessWidget {
  const _MediaError(this.icon);
  final IconData icon;

  @override
  Widget build(BuildContext context) =>
      Center(child: Icon(icon, color: AppColors.muted, size: 36));
}

// ---------------------------------------------------------------- video

/// A video in the chat: a dark tile with a play button; tap to watch.
class ChatVideo extends StatelessWidget {
  const ChatVideo({super.key, required this.m});
  final ChatMsg m;

  @override
  Widget build(BuildContext context) {
    final url = m.mediaUrl;
    final d = m.durationMs;
    return GestureDetector(
      onTap: url == null
          ? null
          : () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => VideoScreen(url: url))),
      child: Container(
        width: 220,
        height: 150,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF2B2140), Color(0xFF4A2F6B)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Stack(
          children: [
            Center(
              child: Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 36,
                ),
              ),
            ),
            Positioned(
              left: 10,
              bottom: 8,
              child: Row(
                children: [
                  const Icon(
                    Icons.videocam_rounded,
                    color: Colors.white70,
                    size: 16,
                  ),
                  if (d > 0) ...[
                    const SizedBox(width: 4),
                    Text(
                      formatDuration(Duration(milliseconds: d)),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Full-screen video: tap to pause or play, drag the bar to seek.
class VideoScreen extends StatefulWidget {
  const VideoScreen({super.key, required this.url});
  final String url;

  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
  late final VideoPlayerController _c = VideoPlayerController.networkUrl(
    Uri.parse(widget.url),
  );
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
    _c.initialize().then((_) => _c.play()).catchError((_) {
      if (mounted) setState(() => _failed = true);
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _c.value;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        child: _failed || v.hasError
            ? Center(
                child: Text(
                  context.read<I18n>().t('video_failed'),
                  style: const TextStyle(color: Colors.white70),
                ),
              )
            : !v.isInitialized
            ? const Center(
                child: CircularProgressIndicator(color: Colors.white),
              )
            : Column(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => v.isPlaying ? _c.pause() : _c.play(),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          AspectRatio(
                            aspectRatio: v.aspectRatio,
                            child: VideoPlayer(_c),
                          ),
                          if (!v.isPlaying)
                            const Icon(
                              Icons.play_circle_fill_rounded,
                              color: Colors.white70,
                              size: 72,
                            ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Row(
                      children: [
                        Text(
                          formatDuration(v.position),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: VideoProgressIndicator(
                            _c,
                            allowScrubbing: true,
                            colors: const VideoProgressColors(
                              playedColor: Colors.white,
                              bufferedColor: Colors.white38,
                              backgroundColor: Colors.white12,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          formatDuration(v.duration),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------- voice

/// A voice note: play or pause, and how far it has got. One plays at a time.
class ChatVoice extends StatefulWidget {
  const ChatVoice({super.key, required this.m, required this.mine});
  final ChatMsg m;
  final bool mine;

  @override
  State<ChatVoice> createState() => _ChatVoiceState();
}

class _ChatVoiceState extends State<ChatVoice> {
  /// The voice note playing now, so starting another stops it.
  static _ChatVoiceState? _playing;

  AudioPlayer? _player;
  final _subs = <StreamSubscription>[];
  Duration _pos = Duration.zero;
  Duration? _total;
  bool _isPlaying = false;
  bool _loading = false;

  Duration get _length => _total ?? Duration(milliseconds: widget.m.durationMs);

  Future<void> _toggle() async {
    final url = widget.m.mediaUrl;
    if (url == null) return;
    if (_isPlaying) {
      await _player?.pause();
      return;
    }
    if (_playing != this) await _playing?._stop();
    _playing = this;
    final p = _player ??= _create();
    try {
      if (p.source == null) {
        setState(() => _loading = true);
        await p.play(UrlSource(url));
      } else {
        await p.resume();
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.read<I18n>().t('voice_failed'))),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  AudioPlayer _create() {
    final p = AudioPlayer();
    _subs
      ..add(
        p.onPositionChanged.listen((d) {
          if (mounted) setState(() => _pos = d);
        }),
      )
      ..add(
        p.onDurationChanged.listen((d) {
          if (mounted && d > Duration.zero) setState(() => _total = d);
        }),
      )
      ..add(
        p.onPlayerStateChanged.listen((s) {
          if (mounted) setState(() => _isPlaying = s == PlayerState.playing);
        }),
      )
      ..add(
        p.onPlayerComplete.listen((_) {
          if (mounted) setState(() => _pos = Duration.zero);
        }),
      );
    return p;
  }

  Future<void> _stop() async {
    await _player?.stop();
    if (mounted) setState(() => _pos = Duration.zero);
  }

  Future<void> _seek(double f) async {
    final p = _player;
    if (p == null || p.source == null) return;
    await p.seek(_length * f);
  }

  @override
  void dispose() {
    if (_playing == this) _playing = null;
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.mine ? Colors.white : AppColors.violet;
    final len = _length;
    final f = len.inMilliseconds > 0
        ? (_pos.inMilliseconds / len.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final ready = widget.m.mediaUrl != null;
    return SizedBox(
      width: 220,
      child: Row(
        children: [
          SizedBox(
            width: 40,
            height: 40,
            child: _loading || !ready
                ? Padding(
                    padding: const EdgeInsets.all(10),
                    child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                  )
                : IconButton(
                    padding: EdgeInsets.zero,
                    onPressed: _toggle,
                    icon: Icon(
                      _isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      color: fg,
                      size: 32,
                    ),
                  ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                activeTrackColor: fg,
                inactiveTrackColor: fg.withValues(alpha: 0.3),
                thumbColor: fg,
              ),
              child: Slider(value: f, onChanged: ready ? _seek : null),
            ),
          ),
          Text(
            formatDuration(_isPlaying || _pos > Duration.zero ? _pos : len),
            style: TextStyle(
              color: widget.mine ? Colors.white70 : AppColors.muted,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- paid

/// Paid media I haven't paid for: a blurred hint of a photo (or a tile for
/// a video or voice note) and what opening it costs. Tap to pay.
class LockedMedia extends StatelessWidget {
  const LockedMedia({
    super.key,
    required this.m,
    required this.label,
    required this.onUnlock,
    this.busy = false,
  });
  final ChatMsg m;

  /// "Unlock for ₹20".
  final String label;
  final VoidCallback onUnlock;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final kind = m.mediaKind;
    final w = (m.media?['width'] as num?)?.toDouble() ?? 0;
    final h = (m.media?['height'] as num?)?.toDouble() ?? 0;
    final ratio = kind == 'image' && w > 0 && h > 0
        ? (w / h).clamp(0.6, 1.8)
        : 220 / 150;
    final preview = _previewBytes(m.preview);
    final d = m.durationMs;
    return GestureDetector(
      onTap: busy ? null : onUnlock,
      child: SizedBox(
        width: 220,
        child: AspectRatio(
          aspectRatio: ratio,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (preview != null)
                // Heavily blurred: a hint of colours, not the photo.
                ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: Image.memory(
                    preview,
                    fit: BoxFit.cover,
                    filterQuality: FilterQuality.low,
                  ),
                )
              else
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0xFF2B2140), Color(0xFF4A2F6B)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                ),
              ColoredBox(color: Colors.black.withValues(alpha: 0.25)),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        switch (kind) {
                          'video' => Icons.videocam_rounded,
                          'voice' => Icons.mic_rounded,
                          _ => Icons.photo_rounded,
                        },
                        color: Colors.white,
                        size: 18,
                      ),
                      if (d > 0) ...[
                        const SizedBox(width: 4),
                        Text(
                          formatDuration(Duration(milliseconds: d)),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      gradient: AppColors.brand,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (busy)
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        else
                          const Icon(
                            Icons.lock_rounded,
                            color: Colors.white,
                            size: 16,
                          ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The bytes of a "data:image/jpeg;base64,..." preview, or null.
Uint8List? _previewBytes(String? dataUri) {
  if (dataUri == null) return null;
  final i = dataUri.indexOf(',');
  if (i < 0) return null;
  try {
    return base64Decode(dataUri.substring(i + 1));
  } catch (_) {
    return null;
  }
}
