import 'package:material_ui/material_ui.dart';

/// A light sweeping over placeholder shapes while their data loads. Wrap
/// [Bone]s (or any opaque shapes) in one Shimmer: they take its colours.
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child});
  final Widget child;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  static const _base = Color(0xFFEAE3EE);
  static const _light = Color(0xFFF8F4FA);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    child: widget.child,
    builder: (_, child) => ShaderMask(
      blendMode: BlendMode.srcATop,
      shaderCallback: (rect) => LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: const [_base, _light, _base],
        stops: const [0.35, 0.5, 0.65],
        transform: _Slide(_c.value),
      ).createShader(rect),
      child: child,
    ),
  );
}

class _Slide extends GradientTransform {
  const _Slide(this.t);
  final double t;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * (t * 2 - 1), 0, 0);
}

/// One placeholder shape: a rounded bar, or a circle.
class Bone extends StatelessWidget {
  const Bone({
    super.key,
    this.width,
    this.height = 14,
    this.radius = 8,
    this.circle = false,
  });
  const Bone.circle(double size, {super.key})
    : width = size,
      height = size,
      radius = 0,
      circle = true;

  final double? width;
  final double height;
  final double radius;
  final bool circle;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: Colors.black, // painted over by the Shimmer
      shape: circle ? BoxShape.circle : BoxShape.rectangle,
      borderRadius: circle ? null : BorderRadius.circular(radius),
    ),
  );
}

/// A list row: avatar, then two lines of text.
class BoneRow extends StatelessWidget {
  const BoneRow({super.key, this.avatar = 44, this.trailing = false});
  final double avatar;
  final bool trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
    child: Row(
      children: [
        Bone.circle(avatar),
        const SizedBox(width: 14),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FractionallySizedBox(widthFactor: 0.5, child: Bone(height: 14)),
              SizedBox(height: 8),
              FractionallySizedBox(widthFactor: 0.8, child: Bone(height: 11)),
            ],
          ),
        ),
        if (trailing) ...[
          const SizedBox(width: 14),
          const Bone(width: 56, height: 14),
        ],
      ],
    ),
  );
}

/// [count] list rows under one shimmer.
class BoneList extends StatelessWidget {
  const BoneList({super.key, this.count = 5, this.trailing = false});
  final int count;
  final bool trailing;

  @override
  Widget build(BuildContext context) => Shimmer(
    child: Column(
      children: [for (var i = 0; i < count; i++) BoneRow(trailing: trailing)],
    ),
  );
}

/// Stats while they load: a heading, one big tile, then pairs of tiles.
class BoneStats extends StatelessWidget {
  const BoneStats({super.key, this.big = true});
  final bool big;

  @override
  Widget build(BuildContext context) {
    Widget pair() => const Row(
      children: [
        Expanded(child: Bone(height: 96, radius: 20)),
        SizedBox(width: 14),
        Expanded(child: Bone(height: 96, radius: 20)),
      ],
    );
    return Shimmer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 24, 4, 12),
            child: Bone(width: 120, height: 18),
          ),
          if (big) ...[
            const Bone(height: 110, radius: 22),
            const SizedBox(height: 14),
          ],
          pair(),
          const SizedBox(height: 14),
          pair(),
        ],
      ),
    );
  }
}

/// A profile page while it loads: photo, name, buttons, then stories.
class BoneProfile extends StatelessWidget {
  const BoneProfile({super.key});

  @override
  Widget build(BuildContext context) => const Shimmer(
    child: Padding(
      padding: EdgeInsets.fromLTRB(20, 24, 20, 20),
      child: Column(
        children: [
          Bone.circle(120),
          SizedBox(height: 16),
          Bone(width: 160, height: 22),
          SizedBox(height: 10),
          Bone(width: 110, height: 14),
          SizedBox(height: 18),
          FractionallySizedBox(widthFactor: 0.85, child: Bone(height: 12)),
          SizedBox(height: 8),
          FractionallySizedBox(widthFactor: 0.6, child: Bone(height: 12)),
          SizedBox(height: 24),
          Row(
            children: [
              Expanded(child: Bone(height: 48, radius: 24)),
              SizedBox(width: 12),
              Expanded(child: Bone(height: 48, radius: 24)),
            ],
          ),
          SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: AspectRatio(
                  aspectRatio: 9 / 16,
                  child: Bone(radius: 14),
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: AspectRatio(
                  aspectRatio: 9 / 16,
                  child: Bone(radius: 14),
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: AspectRatio(
                  aspectRatio: 9 / 16,
                  child: Bone(radius: 14),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// Chat bubbles while a conversation loads, theirs left and mine right.
class BoneChat extends StatelessWidget {
  const BoneChat({super.key});

  @override
  Widget build(BuildContext context) {
    const sizes = [
      (false, 0.55),
      (true, 0.4),
      (false, 0.7),
      (true, 0.6),
      (false, 0.35),
      (true, 0.5),
    ];
    return Shimmer(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            for (final (mine, w) in sizes)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Align(
                  alignment: mine
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: w,
                    child: const Bone(height: 40, radius: 18),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
