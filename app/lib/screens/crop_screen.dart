import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img_codec;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../widgets/fancy.dart';

/// Lets the user move and zoom a photo inside a frame, then returns the
/// framed area as an image (Navigator.pop with the bytes, or null).
///
/// The default is the avatar: a round frame and a square 512 px PNG. A story
/// uses [CropScreen.story]: a 9:16 frame and a JPEG up to 1080 px wide.
class CropScreen extends StatefulWidget {
  const CropScreen({
    super.key,
    required this.bytes,
    this.aspect = 1,
    this.round = true,
    this.outputWidth = 512,
  });

  const CropScreen.story({super.key, required this.bytes})
    : aspect = 9 / 16,
      round = false,
      outputWidth = 1080;

  /// Every cropped photo is uploaded as a JPEG no bigger than this.
  static const maxUploadBytes = 100 * 1024;

  final Uint8List bytes;

  /// Frame width / height.
  final double aspect;
  final bool round;

  /// Largest output width in pixels (smaller if the crop has fewer pixels).
  final int outputWidth;

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  final _tc = TransformationController();
  ui.Image? _image;
  Size _frame = Size.zero; // viewport in logical px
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
  void _layout(Size frame) {
    final img = _image!;
    if (frame == _frame) return;
    _frame = frame;
    _fit = math.max(frame.width / img.width, frame.height / img.height);
    final w = img.width * _fit, h = img.height * _fit;
    _tc.value = Matrix4.translationValues(
      -(w - frame.width) / 2,
      -(h - frame.height) / 2,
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
    final src = Rect.fromLTWH(
      (-t.x / scale) / _fit,
      (-t.y / scale) / _fit,
      _frame.width / scale / _fit,
      _frame.height / scale / _fit,
    );
    final max = widget.outputWidth;
    final outW = math.min(max, src.width.round()).clamp(64, max);
    final outH = (outW / widget.aspect).round();
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      img,
      src,
      Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      Paint()..filterQuality = FilterQuality.high,
    );
    final cropped = await recorder.endRecording().toImage(outW, outH);
    final raw = await cropped.toByteData(format: ui.ImageByteFormat.rawRgba);
    cropped.dispose();
    final bytes = raw == null
        ? null
        : await compute(_jpegUnder, (
            raw.buffer.asUint8List(),
            outW,
            outH,
            CropScreen.maxUploadBytes,
          ));
    if (!mounted) return;
    Navigator.pop(context, bytes);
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
                        // The largest frame of the right shape that fits.
                        final room = Size(c.maxWidth - 32, c.maxHeight - 32);
                        final w = math.min(
                          room.width,
                          room.height * widget.aspect,
                        );
                        final frame = Size(w, w / widget.aspect);
                        _layout(frame);
                        return Center(
                          child: SizedBox.fromSize(
                            size: frame,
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
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: CustomPaint(
                                      painter: widget.round
                                          ? const _RoundMask()
                                          : const _EdgeMask(),
                                    ),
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

/// Outlines a rectangular frame (the area outside it is not drawn at all).
class _EdgeMask extends CustomPainter {
  const _EdgeMask();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(1),
        const Radius.circular(8),
      ),
      Paint()
        ..color = Colors.white70
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Encodes RGBA pixels (bytes, width, height, max) as a JPEG of at most max
/// bytes: quality 80 first, then smaller sizes guessed from how far over the
/// last try was. Runs in a background isolate on phones.
Uint8List _jpegUnder((Uint8List, int, int, int) a) {
  final (rgba, width, height, max) = a;
  var im = img_codec.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    numChannels: 4,
  );
  var quality = 80;
  var out = img_codec.encodeJpg(im, quality: quality);
  for (var i = 0; i < 8 && out.length > max; i++) {
    if (quality > 60) {
      quality -= 10; // a little softer first, then fewer pixels
    } else {
      // File size grows with the pixel count: shrink both sides by the root.
      final f = math.sqrt(max / out.length) * 0.92;
      im = img_codec.copyResize(
        im,
        width: math.max(64, (im.width * f).round()),
        interpolation: img_codec.Interpolation.average,
      );
    }
    out = img_codec.encodeJpg(im, quality: quality);
  }
  return out;
}
