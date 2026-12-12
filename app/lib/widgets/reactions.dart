import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/call_service.dart';

/// A row of emojis to send during a call.
class ReactionBar extends StatelessWidget {
  const ReactionBar({super.key, required this.onReact});
  final ValueChanged<String> onReact;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(32),
      border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
    ),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in reactionEmojis)
            _EmojiButton(emoji: e, onTap: () => onReact(e)),
        ],
      ),
    ),
  );
}

class _EmojiButton extends StatefulWidget {
  const _EmojiButton({required this.emoji, required this.onTap});
  final String emoji;
  final VoidCallback onTap;

  @override
  State<_EmojiButton> createState() => _EmojiButtonState();
}

class _EmojiButtonState extends State<_EmojiButton>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () {
      HapticFeedback.selectionClick();
      _c.forward(from: 0);
      widget.onTap();
    },
    child: AnimatedBuilder(
      animation: _c,
      builder: (_, child) => Transform.scale(
        // Quick pop: up to 1.45x and back.
        scale: 1 + 0.45 * sin(pi * _c.value),
        child: child,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Text(widget.emoji, style: const TextStyle(fontSize: 28)),
      ),
    ),
  );
}

/// Full-screen overlay where sent and received emojis float up.
/// Mine rise on the right, the other person's on the left (bigger, with a pop
/// in the middle of the screen so they're noticed).
class ReactionLayer extends StatefulWidget {
  const ReactionLayer({super.key, required this.reactions});
  final Stream<Reaction> reactions;

  @override
  State<ReactionLayer> createState() => _ReactionLayerState();
}

class _ReactionLayerState extends State<ReactionLayer> {
  final _rng = Random();
  final _items = <_Particle>[];
  StreamSubscription<Reaction>? _sub;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _sub = widget.reactions.listen(_spawn);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _spawn(Reaction r) {
    if (r.gift != null) return _spawnGift(r);
    if (!r.mine) HapticFeedback.lightImpact();
    final count = r.mine ? 4 : 6;
    setState(() {
      if (!r.mine) {
        _items.add(_Particle(id: _seq++, emoji: r.emoji, pop: true));
      }
      for (var i = 0; i < count; i++) {
        _items.add(
          _Particle(
            id: _seq++,
            emoji: r.emoji,
            x: r.mine
                ? 0.62 + _rng.nextDouble() * 0.3
                : 0.08 + _rng.nextDouble() * 0.3,
            size: (r.mine ? 26 : 34) + _rng.nextDouble() * 18,
            delay: Duration(milliseconds: i * 90 + _rng.nextInt(80)),
            duration: Duration(milliseconds: 2300 + _rng.nextInt(900)),
            sway: (12 + _rng.nextDouble() * 22) * (_rng.nextBool() ? 1 : -1),
            spin: (_rng.nextDouble() - 0.5) * 0.6,
          ),
        );
      }
      // Keep it light if someone taps a lot.
      if (_items.length > 80) _items.removeRange(0, _items.length - 80);
    });
  }

  /// Paid gifts get a bigger show on both screens: a large pop in the
  /// middle, a burst of the gift rising across the screen, and sparkles.
  void _spawnGift(Reaction r) {
    if (!r.mine) HapticFeedback.mediumImpact();
    setState(() {
      _items.add(
        _Particle(
          id: _seq++,
          emoji: r.emoji,
          pop: true,
          size: 130,
          duration: const Duration(milliseconds: 2400),
        ),
      );
      for (var i = 0; i < 14; i++) {
        final sparkle = i % 2 == 1;
        _items.add(
          _Particle(
            id: _seq++,
            emoji: sparkle ? '✨' : r.emoji,
            x: 0.12 + _rng.nextDouble() * 0.76,
            size: (sparkle ? 18 : 30) + _rng.nextDouble() * 18,
            delay: Duration(milliseconds: 250 + i * 70 + _rng.nextInt(80)),
            duration: Duration(milliseconds: 2400 + _rng.nextInt(900)),
            sway: (10 + _rng.nextDouble() * 26) * (_rng.nextBool() ? 1 : -1),
            spin: (_rng.nextDouble() - 0.5) * 0.8,
          ),
        );
      }
      if (_items.length > 80) _items.removeRange(0, _items.length - 80);
    });
  }

  void _remove(int id) {
    if (!mounted) return;
    setState(() => _items.removeWhere((p) => p.id == id));
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: LayoutBuilder(
      builder: (context, box) => Stack(
        clipBehavior: Clip.none,
        children: [
          for (final p in _items)
            _ParticleView(
              key: ValueKey(p.id),
              p: p,
              area: box.biggest,
              onDone: () => _remove(p.id),
            ),
        ],
      ),
    ),
  );
}

class _Particle {
  _Particle({
    required this.id,
    required this.emoji,
    this.pop = false,
    this.x = 0.5,
    this.size = 90,
    this.delay = Duration.zero,
    this.duration = const Duration(milliseconds: 1300),
    this.sway = 0,
    this.spin = 0,
  });
  final int id;
  final String emoji;
  final bool pop;
  final double x, size, sway, spin;
  final Duration delay, duration;
}

class _ParticleView extends StatefulWidget {
  const _ParticleView({
    super.key,
    required this.p,
    required this.area,
    required this.onDone,
  });
  final _Particle p;
  final Size area;
  final VoidCallback onDone;

  @override
  State<_ParticleView> createState() => _ParticleViewState();
}

class _ParticleViewState extends State<_ParticleView>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: widget.p.duration);
  Timer? _start;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) widget.onDone();
    });
    _start = Timer(widget.p.delay, () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _start?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p, area = widget.area;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        if (t == 0) return const SizedBox.shrink();
        final double left, top, scale, opacity, angle;
        if (p.pop) {
          // Grows in the middle with a bounce, then fades.
          scale = Curves.elasticOut.transform((t / 0.55).clamp(0, 1)) * 1.4;
          opacity = t < 0.7 ? 1 : 1 - (t - 0.7) / 0.3;
          left = area.width / 2 - p.size / 2;
          top = area.height * 0.38 - p.size / 2 - t * 30;
          angle = 0;
        } else {
          // Rises from near the bottom, swaying, then fades out at the top.
          final rise = Curves.easeOutCubic.transform(t);
          left = area.width * p.x - p.size / 2 + sin(t * pi * 2.2) * p.sway;
          top = area.height * (0.86 - 0.7 * rise) - p.size / 2;
          scale = Curves.easeOutBack.transform((t / 0.18).clamp(0, 1));
          opacity = t < 0.65 ? 1 : 1 - (t - 0.65) / 0.35;
          angle = p.spin * sin(t * pi * 3);
        }
        return Positioned(
          left: left,
          top: top,
          child: Opacity(
            opacity: opacity.clamp(0, 1),
            child: Transform.rotate(
              angle: angle,
              child: Transform.scale(
                scale: scale,
                child: Text(p.emoji, style: TextStyle(fontSize: p.size)),
              ),
            ),
          ),
        );
      },
    );
  }
}
