import 'package:material_ui/material_ui.dart';

/// Shows a profile photo full screen; pinch to zoom, tap or swipe down to close.
Future<void> showPhoto(BuildContext context, String url) {
  return Navigator.of(context).push(
    PageRouteBuilder(
      pageBuilder: (ctx, _, _) => _PhotoView(url: url),
      transitionsBuilder: (_, anim, _, child) =>
          FadeTransition(opacity: anim, child: child),
    ),
  );
}

class _PhotoView extends StatelessWidget {
  const _PhotoView({required this.url});
  final String url;

  @override
  Widget build(BuildContext context) {
    void close() => Navigator.of(context).pop();
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        children: [
          GestureDetector(
            onTap: close,
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) > 300) close();
            },
            child: InteractiveViewer(
              maxScale: 4,
              child: Center(
                child: Image.network(
                  url,
                  fit: BoxFit.contain,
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
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: IconButton(
                onPressed: close,
                icon: const Icon(Icons.close_rounded, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
