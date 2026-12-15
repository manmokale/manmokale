import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

/// Shows a profile photo full screen: pinch or double-tap to zoom, drag to
/// look around, tap (when not zoomed) or ✕ to close.
Future<void> showPhoto(BuildContext context, String url) {
  return Navigator.of(context).push(
    PageRouteBuilder(
      pageBuilder: (ctx, _, _) => _PhotoView(url: url),
      transitionsBuilder: (_, anim, _, child) =>
          FadeTransition(opacity: anim, child: child),
    ),
  );
}

class _PhotoView extends StatefulWidget {
  const _PhotoView({required this.url});
  final String url;

  @override
  State<_PhotoView> createState() => _PhotoViewState();
}

class _PhotoViewState extends State<_PhotoView>
    with SingleTickerProviderStateMixin {
  static const _zoomed = 2.5;
  final _view = TransformationController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
  )..addListener(() => _view.value = _tween!.evaluate(_curve));
  late final _curve = CurvedAnimation(parent: _anim, curve: Curves.easeOut);
  Matrix4Tween? _tween;
  Offset _doubleTapAt = Offset.zero;

  @override
  void dispose() {
    _anim.dispose();
    _view.dispose();
    super.dispose();
  }

  bool get _isZoomed => _view.value.getMaxScaleOnAxis() > 1.01;

  // Double-tap: zoom in around the finger, or back out; animated.
  void _toggleZoom() {
    final p = _doubleTapAt;
    final end = _isZoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(
              -p.dx * (_zoomed - 1),
              -p.dy * (_zoomed - 1),
              0,
              1,
            )
            ..scaleByDouble(_zoomed, _zoomed, 1, 1));
    _tween = Matrix4Tween(begin: _view.value, end: end);
    _anim.forward(from: 0);
  }

  void _close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        children: [
          // Only taps here: drags and pinches all belong to the viewer, so
          // zooming and panning stay smooth.
          Positioned.fill(
            child: GestureDetector(
              onTap: () {
                if (!_isZoomed) _close();
              },
              onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
              onDoubleTap: _toggleZoom,
              child: InteractiveViewer(
                transformationController: _view,
                maxScale: 5,
                onInteractionStart: (_) => _anim.stop(),
                child: Center(
                  child: Image(
                    image: CachedNetworkImageProvider(widget.url),
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    loadingBuilder: (_, child, progress) => progress == null
                        ? child
                        : const CircularProgressIndicator(color: Colors.white),
                    errorBuilder: (_, _, _) => const Icon(
                      Icons.broken_image_outlined,
                      color: Colors.white54,
                      size: 48,
                    ),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: IconButton(
                onPressed: _close,
                icon: const Icon(Icons.close_rounded, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
