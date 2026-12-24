import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/festive.dart';
import '../services/i18n.dart';
import '../theme.dart';

/// Draws the festive effect (snow) over [child] while a theme is on and the
/// person hasn't hidden it. Taps go through to the page.
class FestiveLayer extends StatelessWidget {
  const FestiveLayer({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<FestiveTheme?>(
      valueListenable: Festive.current,
      builder: (context, theme, _) => ValueListenableBuilder<bool>(
        valueListenable: Festive.hidden,
        builder: (context, hidden, _) {
          final on =
              theme != null &&
              theme.snow &&
              !hidden &&
              !MediaQuery.of(context).disableAnimations;
          return Stack(
            children: [
              child,
              if (on)
                const Positioned.fill(
                  child: IgnorePointer(child: RepaintBoundary(child: Snow())),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Gently falling snowflakes that drift side to side.
class Snow extends StatefulWidget {
  const Snow({super.key, this.count = 70});
  final int count;

  @override
  State<Snow> createState() => _SnowState();
}

class _SnowState extends State<Snow> with SingleTickerProviderStateMixin {
  late final _flakes = List.generate(widget.count, (_) => _Flake(_rng));
  final _rng = math.Random();
  final _clock = Stopwatch()..start();
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _SnowPainter(_flakes, _c, _clock),
      size: Size.infinite,
    );
  }
}

class _Flake {
  _Flake(math.Random r)
    : x = r.nextDouble(),
      y0 = r.nextDouble(),
      radius = 1.5 + r.nextDouble() * 3,
      speed = 0.035 + r.nextDouble() * 0.06,
      sway = 8 + r.nextDouble() * 18,
      phase = r.nextDouble() * 2 * math.pi,
      opacity = 0.5 + r.nextDouble() * 0.45;

  final double x; // 0..1 across
  final double y0; // where it starts, 0..1 down
  final double radius;
  final double speed; // screen heights per second
  final double sway; // px left/right
  final double phase;
  final double opacity;
}

class _SnowPainter extends CustomPainter {
  _SnowPainter(this.flakes, this.anim, this.clock) : super(repaint: anim);
  final List<_Flake> flakes;
  final Animation<double> anim;
  final Stopwatch clock;
  final _paint = Paint();
  final _edge = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.8;

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.elapsedMilliseconds / 1000;
    for (final f in flakes) {
      // Bigger flakes are nearer: they fall faster.
      final y = ((f.y0 + t * f.speed * (f.radius / 3)) % 1.1) - 0.05;
      final dx = math.sin(t * 0.8 + f.phase) * f.sway;
      final c = Offset(f.x * size.width + dx, y * size.height);
      _paint.color = Colors.white.withValues(alpha: f.opacity);
      canvas.drawCircle(c, f.radius, _paint);
      // A faint outline so flakes show on the pale background too.
      _edge.color = const Color(0xFF90A4AE).withValues(alpha: f.opacity * 0.5);
      canvas.drawCircle(c, f.radius, _edge);
    }
  }

  @override
  bool shouldRepaint(_SnowPainter old) => false;
}

/// The festive greeting on Home, with a button to hide the theme's effect.
class FestiveBanner extends StatelessWidget {
  const FestiveBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<FestiveTheme?>(
      valueListenable: Festive.current,
      builder: (context, theme, _) => ValueListenableBuilder<bool>(
        valueListenable: Festive.hidden,
        builder: (context, hidden, _) {
          if (theme == null || hidden || theme.greeting.isEmpty) {
            return const SizedBox.shrink();
          }
          final i18n = context.watch<I18n>();
          final colors = theme.blobs.isEmpty
              ? const [AppColors.rose, AppColors.violet]
              : [theme.blobs[0], theme.blobs[1]];
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 6, 10),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: colors),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Row(
                children: [
                  if (theme.emoji.isNotEmpty) ...[
                    Text(theme.emoji, style: const TextStyle(fontSize: 22)),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Text(
                      i18n.t(theme.greeting),
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: i18n.t('theme_hide'),
                    onPressed: Festive.hide,
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// A soft winter landscape along the bottom of the page: snowy hills, pine
/// trees and a snowman. Painted behind the content, never over it.
class WinterScene extends StatelessWidget {
  const WinterScene({super.key});

  @override
  Widget build(BuildContext context) => const IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(painter: _ScenePainter(), size: Size.infinite),
    ),
  );
}

class _ScenePainter extends CustomPainter {
  const _ScenePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // The scene's height: about a quarter of the screen, capped on desktop.
    final sh = math.min(h * 0.26, 240.0);
    final base = h - sh;

    // Far hills: pale blue.
    final far = Path()
      ..moveTo(0, base + sh * 0.35)
      ..quadraticBezierTo(w * 0.18, base + sh * 0.05, w * 0.4, base + sh * 0.3)
      ..quadraticBezierTo(w * 0.62, base + sh * 0.52, w * 0.8, base + sh * 0.18)
      ..quadraticBezierTo(w * 0.92, base, w, base + sh * 0.2)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(far, Paint()..color = const Color(0xFFDCE8F6));

    // Pine trees on the far hills, smaller with distance.
    final step = math.max(70.0, w / 9);
    var i = 0;
    for (var x = step * 0.4; x < w; x += step, i++) {
      final s = (0.55 + (i * 37 % 10) / 22) * sh / 240;
      final y = base + sh * (0.42 + (i * 53 % 7) / 40);
      _tree(canvas, Offset(x, y), 46 * s);
    }

    // Near hill: snow white with a cool shadow line on its crest.
    final near = Path()
      ..moveTo(0, base + sh * 0.62)
      ..quadraticBezierTo(w * 0.3, base + sh * 0.42, w * 0.55, base + sh * 0.6)
      ..quadraticBezierTo(w * 0.8, base + sh * 0.78, w, base + sh * 0.55)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      near.shift(const Offset(0, -2)),
      Paint()..color = const Color(0xFFB9CDE4),
    );
    canvas.drawPath(near, Paint()..color = const Color(0xFFF9FCFF));

    // A snowman standing on the near hill.
    _snowman(canvas, Offset(w * 0.84, base + sh * 0.7), sh / 240);
  }

  void _tree(Canvas canvas, Offset foot, double height) {
    final green = Paint()..color = const Color(0xFF7FA79B);
    final snow = Paint()..color = Colors.white;
    final trunk = Paint()..color = const Color(0xFF9C8577);
    canvas.drawRect(
      Rect.fromCenter(
        center: foot.translate(0, -height * 0.06),
        width: height * 0.1,
        height: height * 0.14,
      ),
      trunk,
    );
    // Three tiers, each with a cap of snow.
    for (var t = 0; t < 3; t++) {
      final bottom = foot.dy - height * (0.1 + t * 0.26);
      final top = bottom - height * 0.42;
      final half = height * (0.34 - t * 0.08);
      final tier = Path()
        ..moveTo(foot.dx - half, bottom)
        ..lineTo(foot.dx, top)
        ..lineTo(foot.dx + half, bottom)
        ..close();
      canvas.drawPath(tier, green);
      final cap = Path()
        ..moveTo(foot.dx - half * 0.4, top + (bottom - top) * 0.4)
        ..lineTo(foot.dx, top)
        ..lineTo(foot.dx + half * 0.4, top + (bottom - top) * 0.4)
        ..quadraticBezierTo(
          foot.dx,
          top + (bottom - top) * 0.3,
          foot.dx - half * 0.4,
          top + (bottom - top) * 0.4,
        )
        ..close();
      canvas.drawPath(cap, snow);
    }
  }

  void _snowman(Canvas canvas, Offset foot, double s) {
    final body = Paint()..color = Colors.white;
    final edge = Paint()
      ..color = const Color(0xFFB9CDE4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * s;
    final dark = Paint()..color = const Color(0xFF4A4E69);
    final r1 = 20 * s, r2 = 14 * s, r3 = 10 * s;
    final c1 = foot.translate(0, -r1);
    final c2 = c1.translate(0, -r1 - r2 * 0.75);
    final c3 = c2.translate(0, -r2 - r3 * 0.75);
    for (final (c, r) in [(c1, r1), (c2, r2), (c3, r3)]) {
      canvas.drawCircle(c, r, body);
      canvas.drawCircle(c, r, edge);
    }
    // Eyes, buttons, carrot nose and a red scarf.
    canvas.drawCircle(c3.translate(-3.5 * s, -2 * s), 1.4 * s, dark);
    canvas.drawCircle(c3.translate(3.5 * s, -2 * s), 1.4 * s, dark);
    canvas.drawCircle(c2.translate(0, -3 * s), 1.6 * s, dark);
    canvas.drawCircle(c2.translate(0, 4 * s), 1.6 * s, dark);
    canvas.drawPath(
      Path()
        ..moveTo(c3.dx, c3.dy + 0.5 * s)
        ..lineTo(c3.dx + 9 * s, c3.dy + 2 * s)
        ..lineTo(c3.dx, c3.dy + 3 * s)
        ..close(),
      Paint()..color = const Color(0xFFFF8A3D),
    );
    final scarf = Paint()..color = const Color(0xFFE53935);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: c3.translate(0, r3 * 0.9),
          width: r3 * 2.1,
          height: 4 * s,
        ),
        Radius.circular(2 * s),
      ),
      scarf,
    );
    canvas.drawRect(
      Rect.fromLTWH(c3.dx + r3 * 0.3, c3.dy + r3 * 0.9, 4 * s, 10 * s),
      scarf,
    );
  }

  @override
  bool shouldRepaint(_ScenePainter old) => false;
}
