import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// A sideways-scrolling row whose ends fade out where there is more to
/// scroll to, instead of cutting the items off. Its box reaches [_bleed]
/// past the items (above and to the sides), so their glow fades out
/// instead of being cut flat; the items stay where they would be.
class FadingRow extends StatefulWidget {
  const FadingRow({super.key, required this.children, this.spacing = 14});
  final List<Widget> children;
  final double spacing;

  @override
  State<FadingRow> createState() => _FadingRowState();
}

class _FadingRowState extends State<FadingRow> {
  static const _fade = 14.0;
  // Room for the avatars' glow (a blur of about a third of their size).
  static const _bleed = 16.0;
  final _scroll = ScrollController();
  bool _left = false, _right = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  @override
  void didUpdateWidget(FadingRow old) {
    super.didUpdateWidget(old);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _update() {
    if (!mounted || !_scroll.hasClients) return;
    final m = _scroll.position;
    final left = m.pixels > 1;
    final right = m.pixels < m.maxScrollExtent - 1;
    if (left != _left || right != _right) {
      setState(() {
        _left = left;
        _right = right;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = NotificationListener<ScrollMetricsNotification>(
      // The window or the list changed size.
      onNotification: (_) {
        _update();
        return false;
      },
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(_bleed, _bleed, _bleed, 0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: widget.spacing,
          children: widget.children,
        ),
      ),
    );
    final masked = !_left && !_right
        ? row
        : ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) {
              final edge = ((_bleed + _fade) / r.width).clamp(0.0, 0.5);
              return LinearGradient(
                colors: [
                  _left ? Colors.transparent : Colors.black,
                  Colors.black,
                  Colors.black,
                  _right ? Colors.transparent : Colors.black,
                ],
                stops: [0, edge, 1 - edge, 1],
              ).createShader(r);
            },
            child: row,
          );
    return _Bleed(bleed: _bleed, child: masked);
  }
}

/// Lays its child out [bleed] wider on each side and [bleed] taller on top,
/// but takes only the space the child's content needs: the extra margin
/// draws over the neighbours (where a glow fades out) without moving them.
class _Bleed extends SingleChildRenderObjectWidget {
  const _Bleed({required this.bleed, super.child});
  final double bleed;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBleed(bleed);

  @override
  void updateRenderObject(BuildContext context, _RenderBleed r) =>
      r.bleed = bleed;
}

class _RenderBleed extends RenderProxyBox {
  _RenderBleed(this._bleed);
  double _bleed;
  set bleed(double v) {
    if (v == _bleed) return;
    _bleed = v;
    markNeedsLayout();
  }

  Offset get _shift => Offset(-_bleed, -_bleed);

  @override
  void performLayout() {
    final c = child!;
    final width = constraints.maxWidth + 2 * _bleed;
    c.layout(BoxConstraints.tightFor(width: width), parentUsesSize: true);
    size = constraints.constrain(
      Size(constraints.maxWidth, math.max(0, c.size.height - _bleed)),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      context.paintChild(child!, offset + _shift);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: _shift,
        position: position,
        hitTest: (r, p) => child!.hitTest(r, position: p),
      );

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.translateByDouble(_shift.dx, _shift.dy, 0, 1);

  @override
  Rect get paintBounds => (Offset.zero + _shift) & child!.size;
}
