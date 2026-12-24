import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/wallet_screen.dart';
import '../services/i18n.dart';
import '../services/stories.dart';
import '../services/wallet.dart';
import 'chat_media.dart' show previewBytes;
import 'confirm.dart';
import 'fancy.dart';

/// Opens [stories] full screen at [start]. Tap right for the next one, left
/// for the previous; each shows for a few seconds. [onSeen] runs as each one
/// opens; [onDelete] (my own stories) adds a delete button and view counts.
/// [onUnlock] pays for a locked (paid) story, after the viewer confirms, and
/// returns it opened.
Future<void> showStories(
  BuildContext context, {
  required List<StoryItem> stories,
  int start = 0,
  required String name,
  String? avatarUrl,
  void Function(StoryItem)? onSeen,
  Future<void> Function(StoryItem)? onDelete,
  Future<StoryItem> Function(StoryItem)? onUnlock,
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
        onUnlock: onUnlock,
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
    this.onUnlock,
  });
  final List<StoryItem> stories;
  final int start;
  final String name;
  final String? avatarUrl;
  final void Function(StoryItem)? onSeen;
  final Future<void> Function(StoryItem)? onDelete;
  final Future<StoryItem> Function(StoryItem)? onUnlock;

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

  bool _started = false;

  // Not initState: _open precaches the next photo, which reads MediaQuery.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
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
    if (_i + 1 < _stories.length && _stories[_i + 1].url.isNotEmpty) {
      precacheImage(CachedNetworkImageProvider(_stories[_i + 1].url), context);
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

  bool _unlocking = false;

  /// A paid story: check the balance, ask, then pay and show it.
  Future<void> _unlock() async {
    final story = _story;
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final amount = wallet.format(story.price);
    if (wallet.loaded && wallet.balance < story.price) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(i18n.t('story_insufficient')),
          action: SnackBarAction(
            label: i18n.t('add_money'),
            onPressed: () => nav.push(
              MaterialPageRoute(builder: (_) => const WalletScreen()),
            ),
          ),
        ),
      );
      return;
    }
    if (!await confirm(
      context,
      i18n.t('story_unlock_confirm', {'amount': amount, 'name': widget.name}),
      action: i18n.t('media_unlock_pay', {'amount': amount}),
      keepKey: 'cancel',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => _unlocking = true);
    try {
      final opened = await widget.onUnlock!(story);
      story.replaceWith(opened);
      wallet.refresh().catchError((_) {});
      if (mounted) setState(() => _loaded = false);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _unlocking = false);
    }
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
    // The photo fills the screen. On a wide screen it fills a full-height
    // phone-shaped frame instead, so it isn't cropped to a strip.
    final screen = MediaQuery.sizeOf(context);
    final wide = screen.width / screen.height > 0.75;
    final width = wide ? screen.height * 9 / 16 : screen.width;
    final viewer = GestureDetector(
      behavior: HitTestBehavior.opaque,
      // Hold to pause, like the stories people know.
      onLongPressStart: (_) => _clock.stop(),
      onLongPressEnd: (_) {
        if (_loaded) _clock.forward();
      },
      onTapUp: (d) {
        d.localPosition.dx < width / 3 ? _prev() : _next();
      },
      onVerticalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) > 300) Navigator.of(context).maybePop();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (story.locked)
            Positioned.fill(
              child: _Locked(
                story: story,
                busy: _unlocking,
                onUnlock: widget.onUnlock == null ? null : _unlock,
              ),
            )
          else
            Positioned.fill(
              child: Image(
                image: CachedNetworkImageProvider(story.url),
                key: ValueKey(story.id),
                fit: BoxFit.cover,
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
                              : i18n.t('story_views', {'n': '${story.views}'}),
                          style: const TextStyle(color: Colors.white),
                        ),
                        if (story.price > 0) ...[
                          const SizedBox(width: 10),
                          const Icon(
                            Icons.lock_rounded,
                            color: Colors.white,
                            size: 16,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '${context.watch<WalletService>().format(story.price)} · ${i18n.t('story_earned', {'n': '${story.buyers ?? 0}', 'amount': context.watch<WalletService>().format(story.earned ?? 0)})}',
                            style: const TextStyle(color: Colors.white),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return Scaffold(
      backgroundColor: Colors.black,
      body: wide
          ? Center(
              child: SizedBox(
                width: width,
                height: screen.height,
                child: ClipRect(child: viewer),
              ),
            )
          : viewer,
    );
  }
}

/// A paid story not yet paid for: its blurred hint, the price, and the
/// button that pays for it (after asking).
class _Locked extends StatelessWidget {
  const _Locked({required this.story, required this.busy, this.onUnlock});
  final StoryItem story;
  final bool busy;
  final VoidCallback? onUnlock;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final preview = previewBytes(story.preview);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (preview != null)
          ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Image.memory(
              preview,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.low,
            ),
          )
        else
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFF2B2140), Color(0xFF4A2F6B)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
          ),
        ColoredBox(color: Colors.black.withValues(alpha: 0.35)),
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.lock_rounded,
                  color: Colors.white,
                  size: 34,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                i18n.t('story_locked'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 18),
              if (onUnlock != null)
                SizedBox(
                  width: 220,
                  child: GradientButton(
                    label: i18n.t('story_unlock', {
                      'amount': wallet.format(story.price),
                    }),
                    icon: Icons.lock_open_rounded,
                    loading: busy,
                    height: 52,
                    onPressed: busy ? null : onUnlock,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
