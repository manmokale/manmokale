import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../widgets/fancy.dart';

/// Lets the user move and zoom a photo inside a round frame, then returns a
/// square PNG of the framed area (Navigator.pop with the bytes, or null).
class CropScreen extends StatefulWidget {
  const CropScreen({super.key, required this.bytes});
  final Uint8List bytes;

  /// Output size in pixels (the avatar is shown at most ~150 dp).
  static const outputSize = 512;

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  final _tc = TransformationController();
  ui.Image? _image;
  double _frame = 0; // viewport side in logical px
  double _fit = 1; // image px -> logical px so the image just covers the frame
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.bytes);
      final frame = await codec.getNextFrame();
      if (mounted) setState(() => _image = frame.image);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    _tc.dispose();
    _image?.dispose();
    super.dispose();
  }

  /// Fit the image to cover the frame and center it (on first layout or resize).
  void _layout(double frame) {
    final img = _image!;
    if (frame == _frame) return;
    _frame = frame;
    _fit = frame / math.min(img.width, img.height);
    final w = img.width * _fit, h = img.height * _fit;
    _tc.value = Matrix4.translationValues(
      -(w - frame) / 2,
      -(h - frame) / 2,
      0,
    );
  }

  Future<void> _done() async {
    final img = _image;
    if (img == null) return;
    setState(() => _busy = true);
    // The frame shows child-space rect (-t / s, size frame / s); child space is
    // image pixels times _fit.
    final m = _tc.value;
    final scale = m.getMaxScaleOnAxis();
    final t = m.getTranslation();
    final side = _frame / scale / _fit;
    final src = Rect.fromLTWH(
      (-t.x / scale) / _fit,
      (-t.y / scale) / _fit,
      side,
      side,
    );
    final out = math
        .min(CropScreen.outputSize, side.round())
        .clamp(64, CropScreen.outputSize);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      img,
      src,
      Rect.fromLTWH(0, 0, out.toDouble(), out.toDouble()),
      Paint()..filterQuality = FilterQuality.high,
    );
    final cropped = await recorder.endRecording().toImage(out, out);
    final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
    cropped.dispose();
    if (!mounted) return;
    Navigator.pop(context, data?.buffer.asUint8List());
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final img = _image;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(i18n.t('crop_photo')),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _error != null
                  ? Center(
                      child: Text(
                        i18n.t('bad_image'),
                        style: const TextStyle(color: Colors.white70),
                      ),
                    )
                  : img == null
                  ? const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    )
                  : LayoutBuilder(
                      builder: (context, c) {
                        final frame = math.min(c.maxWidth, c.maxHeight) - 32;
                        _layout(frame);
                        return Center(
                          child: SizedBox.square(
                            dimension: frame,
                            child: Stack(
                              children: [
                                InteractiveViewer(
                                  transformationController: _tc,
                                  constrained: false,
                                  minScale: 1,
                                  maxScale: 6,
                                  boundaryMargin: EdgeInsets.zero,
                                  clipBehavior: Clip.hardEdge,
                                  child: SizedBox(
                                    width: img.width * _fit,
                                    height: img.height * _fit,
                                    child: RawImage(
                                      image: img,
                                      fit: BoxFit.fill,
                                      filterQuality: FilterQuality.medium,
                                    ),
                                  ),
                                ),
                                const Positioned.fill(
                                  child: IgnorePointer(
                                    child: CustomPaint(painter: _RoundMask()),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                i18n.t('crop_hint'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white60),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white38),
                        minimumSize: const Size.fromHeight(52),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(26),
                        ),
                      ),
                      onPressed: _busy ? null : () => Navigator.pop(context),
                      child: Text(i18n.t('cancel')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: GradientButton(
                      label: i18n.t('use_photo'),
                      icon: Icons.check_rounded,
                      loading: _busy,
                      onPressed: img == null ? null : _done,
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

/// Dims everything outside the round frame and outlines it.
class _RoundMask extends CustomPainter {
  const _RoundMask();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final oval = rect.deflate(1);
    // Even-odd fill: the rectangle minus the circle.
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect)
        ..addOval(oval),
      Paint()..color = Colors.black.withValues(alpha: 0.6),
    );
    canvas.drawOval(
      oval,
      Paint()
        ..color = Colors.white70
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
