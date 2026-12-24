import 'dart:math' as math;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../services/festive.dart';
import '../theme.dart';
import 'festive.dart';

/// Soft pastel backdrop with slowly drifting color blobs.
class AuroraBackground extends StatefulWidget {
  const AuroraBackground({super.key, required this.child, this.dark = false});
  final Widget child;
  final bool dark;

  @override
  State<AuroraBackground> createState() => _AuroraBackgroundState();
}

class _AuroraBackgroundState extends State<AuroraBackground>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 14),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark;
    return ValueListenableBuilder<FestiveTheme?>(
      valueListenable: Festive.current,
      builder: (context, festive, _) => _paint(dark, festive),
    );
  }

  Widget _paint(bool dark, FestiveTheme? festive) {
    // A festive theme tints the light page; dark screens (calls) stay as is.
    final bg = !dark && festive != null && festive.background.isNotEmpty
        ? festive.background
        : null;
    final blobs = !dark && festive != null && festive.blobs.isNotEmpty
        ? festive.blobs
        : null;
    // Clipped: an unclipped BackdropFilter blurs everything painted before
    // it, such as the minimized-call bar above the page.
    return ClipRect(
      child: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: dark
                    ? AppColors.nightSky
                    : LinearGradient(
                        colors:
                            bg ??
                            const [
                              Color(0xFFFFF1F5),
                              Color(0xFFF6F0FF),
                              Color(0xFFFFF8F1),
                            ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
              ),
            ),
          ),
          AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final t = _c.value * 2 * math.pi;
              final size = MediaQuery.sizeOf(context);
              Widget blob(Color color, double r, double dx, double dy) =>
                  Positioned(
                    left: size.width * dx - r,
                    top: size.height * dy - r,
                    child: Container(
                      width: r * 2,
                      height: r * 2,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: color.withValues(alpha: dark ? 0.35 : 0.28),
                      ),
                    ),
                  );
              return Stack(
                children: [
                  blob(
                    blobs?[0] ?? AppColors.rose,
                    160,
                    0.15 + 0.08 * math.sin(t),
                    0.12 + 0.05 * math.cos(t),
                  ),
                  blob(
                    blobs?[1] ?? AppColors.violet,
                    190,
                    0.9 + 0.06 * math.cos(t),
                    0.35 + 0.07 * math.sin(t),
                  ),
                  blob(
                    blobs?[2] ?? (dark ? AppColors.indigo : AppColors.coral),
                    150,
                    0.3 + 0.07 * math.cos(t + 1),
                    0.9 + 0.04 * math.sin(t + 2),
                  ),
                ],
              );
            },
          ),
          Positioned.fill(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 70, sigmaY: 70),
              child: const SizedBox(),
            ),
          ),
          if (!dark && festive != null && festive.snow)
            const Positioned.fill(child: WinterScene()),
          widget.child,
        ],
      ),
    );
  }
}

/// Frosted glass panel.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.dark = false,
  });
  final Widget child;
  final EdgeInsets padding;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: dark
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.white.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(26),
            border: Border.all(
              color: Colors.white.withValues(alpha: dark ? 0.12 : 0.9),
            ),
            boxShadow: dark
                ? null
                : [
                    BoxShadow(
                      color: AppColors.violet.withValues(alpha: 0.08),
                      blurRadius: 30,
                      offset: const Offset(0, 12),
                    ),
                  ],
          ),
          // Tiles and InkWells inside paint their splashes here, above the
          // card's own background instead of hidden under it.
          child: Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
  }
}

/// Big pill button filled with the brand gradient; shrinks a little when pressed.
class GradientButton extends StatefulWidget {
  const GradientButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.height = 58,
    this.gradient = AppColors.brand,
    this.compact = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool loading;
  final double height;
  final Gradient gradient;

  /// Small text and icon, for a button among others on a card (it then
  /// matches the Material buttons beside it).
  final bool compact;

  @override
  State<GradientButton> createState() => _GradientButtonState();
}

class _GradientButtonState extends State<GradientButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null && !widget.loading;
    return GestureDetector(
      onTapDown: enabled ? (_) => setState(() => _down = true) : null,
      onTapCancel: () => setState(() => _down = false),
      onTapUp: enabled
          ? (_) {
              setState(() => _down = false);
              widget.onPressed!();
            }
          : null,
      child: AnimatedScale(
        scale: _down ? 0.97 : 1,
        duration: const Duration(milliseconds: 120),
        child: AnimatedOpacity(
          opacity: enabled || widget.loading ? 1 : 0.45,
          duration: const Duration(milliseconds: 200),
          child: Container(
            height: widget.height,
            // Room between the label and the rounded ends.
            padding: EdgeInsets.symmetric(horizontal: widget.compact ? 14 : 20),
            decoration: BoxDecoration(
              gradient: widget.gradient,
              borderRadius: BorderRadius.circular(widget.height / 2),
              boxShadow: [
                BoxShadow(
                  color: AppColors.rose.withValues(alpha: 0.35),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: widget.loading
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.6,
                      color: Colors.white,
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.icon != null) ...[
                        Icon(
                          widget.icon,
                          color: Colors.white,
                          size: widget.compact ? 18 : null,
                        ),
                        SizedBox(width: widget.compact ? 6 : 10),
                      ],
                      Flexible(
                        child: Text(
                          widget.label,
                          maxLines: widget.compact ? 1 : null,
                          overflow: TextOverflow.ellipsis,
                          style: widget.compact
                              ? const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                )
                              : Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                    ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// Circle with initial on a per-person gradient, optional glowing ring.
class GradientAvatar extends StatelessWidget {
  const GradientAvatar({
    super.key,
    required this.name,
    this.size = 96,
    this.ring = true,
    this.imageUrl,
  });
  final String name;
  final double size;
  final bool ring;
  final String? imageUrl; // profile photo; falls back to the initial

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.forName(name);
    final initial = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    final hasPhoto = imageUrl != null && imageUrl!.isNotEmpty;
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(ring ? size * 0.04 : 0),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: ring
            ? const SweepGradient(
                colors: [AppColors.rose, AppColors.violet, AppColors.rose],
              )
            : null,
        boxShadow: [
          BoxShadow(
            color: colors.first.withValues(alpha: 0.45),
            blurRadius: size * 0.35,
          ),
        ],
      ),
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            colors: colors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          // The photo is painted as the circle's fill, so it is always cut to
          // the circle and covers it fully whatever its aspect ratio.
          image: hasPhoto
              ? DecorationImage(
                  image: CachedNetworkImageProvider(imageUrl!),
                  fit: BoxFit.cover,
                  onError: (_, _) {}, // keep the gradient if it can't load
                )
              : null,
          border: ring
              ? Border.all(color: Colors.white, width: size * 0.03)
              : null,
        ),
        alignment: Alignment.center,
        child: hasPhoto
            ? null
            : Text(
                initial,
                style: TextStyle(
                  fontSize: size * 0.42,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
      ),
    );
  }
}

/// Expanding rings radiating from the child: used while searching.
class PulseRings extends StatefulWidget {
  const PulseRings({
    super.key,
    required this.child,
    this.size = 260,
    this.color = AppColors.rose,
  });
  final Widget child;
  final double size;
  final Color color;

  @override
  State<PulseRings> createState() => _PulseRingsState();
}

class _PulseRingsState extends State<PulseRings>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) => Stack(
          alignment: Alignment.center,
          children: [
            for (var i = 0; i < 3; i++)
              Builder(
                builder: (_) {
                  final v = (_c.value + i / 3) % 1;
                  return Container(
                    width: widget.size * (0.35 + 0.65 * v),
                    height: widget.size * (0.35 + 0.65 * v),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: widget.color.withValues(alpha: (1 - v) * 0.7),
                        width: 2,
                      ),
                      color: widget.color.withValues(alpha: (1 - v) * 0.10),
                    ),
                  );
                },
              ),
            child!,
          ],
        ),
        child: widget.child,
      ),
    );
  }
}

/// Gentle "breathing" scale, e.g. for the avatar during a call.
class Breathing extends StatefulWidget {
  const Breathing({super.key, required this.child, this.active = true});
  final Widget child;
  final bool active;

  @override
  State<Breathing> createState() => _BreathingState();
}

class _BreathingState extends State<Breathing>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScaleTransition(
    scale: Tween(
      begin: 1.0,
      end: widget.active ? 1.06 : 1.0,
    ).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
    child: widget.child,
  );
}

/// Animated equalizer bars suggesting a live voice line.
class VoiceWave extends StatefulWidget {
  const VoiceWave({
    super.key,
    this.active = true,
    this.color = Colors.white,
    this.bars = 24,
    this.height = 36,
  });
  final bool active;
  final Color color;
  final int bars;
  final double height;

  @override
  State<VoiceWave> createState() => _VoiceWaveState();
}

class _VoiceWaveState extends State<VoiceWave>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) => Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.bars; i++)
              Container(
                width: 4,
                margin: const EdgeInsets.symmetric(horizontal: 2),
                height: widget.active
                    ? widget.height *
                          (0.2 +
                              0.8 *
                                  (0.5 +
                                          0.5 *
                                              math.sin(
                                                _c.value * 2 * math.pi * 2 +
                                                    i * 0.7,
                                              ) *
                                              math.cos(
                                                _c.value * 2 * math.pi +
                                                    i * 0.3,
                                              ))
                                      .abs())
                    : widget.height * 0.12,
                decoration: BoxDecoration(
                  color: widget.color.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Selectable tile with icon, used for "talk to" and gender choices.
class ChoiceTile extends StatelessWidget {
  const ChoiceTile({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.gradient = AppColors.brand,
  });
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final Gradient gradient;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
        decoration: BoxDecoration(
          gradient: selected ? gradient : null,
          color: selected ? null : Colors.white.withValues(alpha: 0.9),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? Colors.transparent
                : AppColors.violet.withValues(alpha: 0.12),
          ),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: AppColors.rose.withValues(alpha: 0.3),
                    blurRadius: 18,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 28,
              color: selected ? Colors.white : AppColors.violet,
            ),
            const SizedBox(height: 6),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : AppColors.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Small uppercase section label.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.big = false});
  final String text;

  /// A section heading in its own right (e.g. "Recent calls"), not a small
  /// label over a form field.
  final bool big;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, left: 4),
      child: Text(
        text,
        style: big
            ? t.titleMedium?.copyWith(
                color: AppColors.ink,
                fontWeight: FontWeight.w700,
              )
            : t.labelLarge?.copyWith(
                color: AppColors.muted,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
              ),
      ),
    );
  }
}

/// Brand mark: gradient bubble with a voice icon.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 88});
  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/brand/logo.png',
    width: size,
    height: size,
    filterQuality: FilterQuality.medium,
  );
}

/// The app's name as its logo ("preetoo"), shown where the name appears.
class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.height = 40});
  final double height;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/brand/wordmark.png',
    height: height,
    filterQuality: FilterQuality.medium,
    semanticLabel: 'preetoo',
  );
}

/// The mark above the name: the splash and the login screen.
class BrandLockup extends StatelessWidget {
  const BrandLockup({super.key, this.size = 96});
  final double size;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Breathing(child: BrandMark(size: size)),
      SizedBox(height: size * 0.22),
      Wordmark(height: size * 0.42),
    ],
  );
}

/// The app's coin: a gold coin with a heart (brand/coin.svg).
class CoinIcon extends StatelessWidget {
  const CoinIcon({super.key, this.size = 16});
  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/brand/coin.png',
    width: size,
    height: size,
    filterQuality: FilterQuality.medium,
  );
}

/// A stack of the app's coins (brand/coin-stack.svg): shown in the wallet
/// next to amounts, in place of the word "coins".
class CoinStack extends StatelessWidget {
  const CoinStack({super.key, this.size = 20});
  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/brand/coin_stack.png',
    width: size,
    height: size,
    filterQuality: FilterQuality.medium,
  );
}
