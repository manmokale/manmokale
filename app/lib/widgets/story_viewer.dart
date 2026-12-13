import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/i18n.dart';
import '../services/stories.dart';
import 'fancy.dart';

/// Opens [stories] full screen at [start]. Tap right for the next one, left
/// for the previous; each shows for a few seconds. [onSeen] runs as each one
/// opens; [onDelete] (my own stories) adds a delete button and view counts.
Future<void> showStories(
  BuildContext context, {
  required List<StoryItem> stories,
  int start = 0,
  required String name,
  String? avatarUrl,
  void Function(StoryItem)? onSeen,
  Future<void> Function(StoryItem)? onDelete,
}) {
  return Navigator.of(context).push(
    PageRouteBuilder(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 250),
      pageBuilder: (_, _, _) => StoryViewer(
        stories: stories,
        start: start,
        name: name,
        avatarUrl: avatarUrl,
        onSeen: onSeen,
        onDelete: onDelete,
      ),
      transitionsBuilder: (_, a, _, child) =>
          FadeTransition(opacity: a, child: child),
    ),
  );
}

class StoryViewer extends StatefulWidget {
  const StoryViewer({
    super.key,
    required this.stories,
    required this.start,
    required this.name,
    this.avatarUrl,
    this.onSeen,
    this.onDelete,
  });
  final List<StoryItem> stories;
  final int start;
  final String name;
  final String? avatarUrl;
  final void Function(StoryItem)? onSeen;
  final Future<void> Function(StoryItem)? onDelete;

  @override
  State<StoryViewer> createState() => _StoryViewerState();
}

class _StoryViewerState extends State<StoryViewer>
    with SingleTickerProviderStateMixin {
  static const _show = Duration(seconds: 5);
  late final List<StoryItem> _stories = List.of(widget.stories);
  late int _i = widget.start.clamp(0, _stories.length - 1);
  late final AnimationController _clock =
      AnimationController(vsync: this, duration: _show)..addStatusListener((s) {
        if (s == AnimationStatus.completed) _next();
      });
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  StoryItem get _story => _stories[_i];

  /// Shows story _i; its clock starts once the photo has loaded.
  void _open() {
    _clock.reset();
    _loaded = false;
    widget.onSeen?.call(_story);
    // Fetch the next one meanwhile, so tapping on is instant.
    if (_i + 1 < _stories.length) {
      precacheImage(NetworkImage(_stories[_i + 1].url), context);
    }
  }

  void _next() {
    if (_i + 1 >= _stories.length) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() => _i++);
    _open();
  }

  void _prev() {
    if (_i == 0) {
      _clock.forward(from: 0);
      return;
    }
    setState(() => _i--);
    _open();
  }

  Future<void> _delete() async {
    _clock.stop();
    final i18n = context.read<I18n>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(i18n.t('story_delete_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(i18n.t('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(i18n.t('delete')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) {
      if (mounted && _loaded) _clock.forward();
      return;
    }
    await widget.onDelete!(_story);
    if (!mounted) return;
    _stories.removeAt(_i);
    if (_stories.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _i = _i.clamp(0, _stories.length - 1));
    _open();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final story = _story;
    final ago = DateTime.now().difference(story.createdAt);
    final when = ago.inMinutes < 1
        ? i18n.t('just_now')
        : ago.inHours < 1
        ? i18n.t('minutes_ago', {'n': '${ago.inMinutes}'})
        : i18n.t('hours_ago', {'n': '${ago.inHours}'});
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Hold to pause, like the stories people know.
        onLongPressStart: (_) => _clock.stop(),
        onLongPressEnd: (_) {
          if (_loaded) _clock.forward();
        },
        onTapUp: (d) {
          final w = MediaQuery.sizeOf(context).width;
          d.globalPosition.dx < w / 3 ? _prev() : _next();
        },
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 300) Navigator.of(context).maybePop();
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: Image.network(
                story.url,
                key: ValueKey(story.id),
                fit: BoxFit.contain,
                frameBuilder: (_, child, frame, _) {
                  if (frame != null && !_loaded) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!mounted || _loaded) return;
                      _loaded = true;
                      _clock.forward(from: 0);
                    });
                  }
                  return child;
                },
                loadingBuilder: (_, child, progress) => progress == null
                    ? child
                    : const Center(
                        child: CircularProgressIndicator(color: Colors.white),
                      ),
                errorBuilder: (_, _, _) => const Center(
                  child: Icon(
                    Icons.broken_image_rounded,
                    color: Colors.white54,
                    size: 48,
                  ),
                ),
              ),
            ),
            // Top shade, so the bars and name read on light photos.
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 140,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.black54, Colors.transparent],
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                child: Column(
                  children: [
                    Row(
                      children: [
                        for (var k = 0; k < _stories.length; k++) ...[
                          if (k > 0) const SizedBox(width: 4),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: AnimatedBuilder(
                                animation: _clock,
                                builder: (_, _) => LinearProgressIndicator(
                                  minHeight: 3,
                                  value: k < _i
                                      ? 1
                                      : k > _i
                                      ? 0
                                      : _clock.value,
                                  backgroundColor: Colors.white30,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        GradientAvatar(
                          name: widget.name,
                          size: 36,
                          imageUrl: widget.avatarUrl,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              text: widget.name,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                              ),
                              children: [
                                TextSpan(
                                  text: '  $when',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontWeight: FontWeight.w400,
                                  ),
                                ),
                              ],
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (widget.onDelete != null)
                          IconButton(
                            onPressed: _delete,
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: Colors.white,
                            ),
                          ),
                        IconButton(
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (story.views != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 24,
                child: SafeArea(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black45,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.visibility_rounded,
                            color: Colors.white,
                            size: 18,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            story.views == 1
                                ? i18n.t('story_view_one')
                                : i18n.t('story_views', {
                                    'n': '${story.views}',
                                  }),
                            style: const TextStyle(color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A round photo with a story ring: gradient while there's something new,
/// grey once all are seen, none without stories.
class StoryRingAvatar extends StatelessWidget {
  const StoryRingAvatar({
    super.key,
    required this.name,
    required this.size,
    this.imageUrl,
    this.stories = 0,
    this.unseen = false,
  });
  final String name;
  final double size;
  final String? imageUrl;
  final int stories;
  final bool unseen;

  @override
  Widget build(BuildContext context) {
    final avatar = GradientAvatar(name: name, size: size, imageUrl: imageUrl);
    if (stories == 0) return avatar;
    final pad = size * 0.06;
    return Container(
      padding: EdgeInsets.all(pad),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: unseen
            ? const SweepGradient(
                colors: [
                  Color(0xFFFF5F8F),
                  Color(0xFFFF8A65),
                  Color(0xFFFFC857),
                  Color(0xFF7C4DFF),
                  Color(0xFFFF5F8F),
                ],
              )
            : null,
        color: unseen ? null : Colors.black26,
      ),
      child: Container(
        padding: EdgeInsets.all(pad * 0.6),
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white,
        ),
        child: avatar,
      ),
    );
  }
}
