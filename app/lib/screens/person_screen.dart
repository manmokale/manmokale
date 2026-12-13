import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/api.dart';
import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/stories.dart';
import '../services/wallet.dart';
import '../theme.dart';
import '../widgets/fancy.dart';
import '../widgets/paid_call.dart';
import '../widgets/story_viewer.dart';
import '../widgets/top_bar.dart';

/// Someone's profile: who they are, their rate, a call button and their
/// stories. Open to anyone when public, and to friends always.
class PersonScreen extends StatefulWidget {
  const PersonScreen({super.key, required this.userId, this.name = ''});
  final String userId;

  /// Shown while loading.
  final String name;

  @override
  State<PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends State<PersonScreen> {
  ProfileView? _p;
  Object? _error;
  late final StoriesApi _stories = StoriesApi(context.read<Session>().api);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await _stories.profile(widget.userId);
      if (mounted) {
        setState(() {
          _p = p;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _openStories(int start) async {
    final p = _p!;
    await showStories(
      context,
      stories: p.stories,
      start: start,
      name: p.name,
      avatarUrl: p.avatarUrl,
      onSeen: (s) {
        if (!s.seen) {
          s.seen = true;
          _stories.markSeen(s.id);
        }
      },
    );
    if (mounted) setState(() {}); // seen rings
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    final p = _p;

    Widget body;
    if (p == null) {
      final private =
          _error is ApiException &&
          (_error as ApiException).code == 'profile_private';
      body = Center(
        child: _error == null
            ? const CircularProgressIndicator()
            : Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      private ? Icons.lock_rounded : Icons.error_outline,
                      size: 48,
                      color: AppColors.muted,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      private ? i18n.t('profile_private') : i18n.error(_error!),
                      textAlign: TextAlign.center,
                      style: text.titleMedium,
                    ),
                  ],
                ),
              ),
      );
    } else {
      final firstUnseen = p.stories.indexWhere((s) => !s.seen);
      final unseen = firstUnseen >= 0;
      body = RefreshIndicator(
        onRefresh: _load,
        child: Frame(
          maxWidth: kColumnWidth,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
            children: [
              GlassCard(
                child: Column(
                  children: [
                    GestureDetector(
                      onTap: p.stories.isEmpty
                          ? null
                          : () => _openStories(unseen ? firstUnseen : 0),
                      child: StoryRingAvatar(
                        name: p.name,
                        size: 112,
                        imageUrl: p.avatarUrl,
                        stories: p.stories.length,
                        unseen: unseen,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      p.age > 0 ? '${p.name}, ${p.age}' : p.name,
                      style: text.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      p.available
                          ? i18n.t('people_available')
                          : p.online
                          ? i18n.t('people_online')
                          : i18n.t('people_offline'),
                      style: TextStyle(
                        color: p.available
                            ? const Color(0xFF12A579)
                            : p.online
                            ? AppColors.coral
                            : AppColors.muted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (p.bio.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        p.bio,
                        textAlign: TextAlign.center,
                        style: text.bodyLarge?.copyWith(
                          color: AppColors.ink,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      alignment: WrapAlignment.center,
                      children: [
                        Chip(
                          avatar: Icon(
                            p.rate > 0
                                ? Icons.payments_rounded
                                : Icons.volunteer_activism_rounded,
                            size: 16,
                          ),
                          label: Text(rateLabel(context, p.rate)),
                          visualDensity: VisualDensity.compact,
                        ),
                        for (final l in p.languages)
                          Chip(
                            label: Text(i18n.languageName(l)),
                            visualDensity: VisualDensity.compact,
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    if (p.available)
                      GradientButton(
                        label: p.rate > 0
                            ? i18n.t('call_rate', {
                                'amount': context.read<WalletService>().format(
                                  p.rate,
                                ),
                              })
                            : i18n.t('call_free'),
                        icon: Icons.call_rounded,
                        height: 52,
                        onPressed: () => startDirectCall(
                          context,
                          Peer(p.id, p.name, p.gender, p.avatarUrl, p.rate),
                        ),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: null,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                        ),
                        icon: const Icon(Icons.call_end_rounded),
                        label: Text(
                          p.online
                              ? i18n.t('call_unavailable', {'name': p.name})
                              : i18n.t('people_offline'),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 24, 4, 12),
                child: Text(
                  i18n.t('stories'),
                  style: text.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (p.stories.isEmpty)
                Text(
                  i18n.t('no_stories', {'name': p.name}),
                  style: text.bodyMedium?.copyWith(color: AppColors.muted),
                )
              else
                StoryGrid(stories: p.stories, onOpen: _openStories),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      body: AuroraBackground(
        child: SafeArea(
          child: Column(
            children: [
              Frame(
                maxWidth: kColumnWidth,
                child: Row(
                  children: [
                    IconButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.arrow_back_rounded),
                    ),
                    Expanded(
                      child: Text(
                        p?.name ?? widget.name,
                        style: text.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }
}

/// Story thumbnails, three across, oldest first; seen ones are dimmed.
class StoryGrid extends StatelessWidget {
  const StoryGrid({
    super.key,
    required this.stories,
    required this.onOpen,
    this.leading,
  });
  final List<StoryItem> stories;
  final void Function(int index) onOpen;

  /// An extra first tile (my profile: "add a story").
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final tiles = [
      ?leading,
      for (var i = 0; i < stories.length; i++)
        _Thumb(story: stories[i], onTap: () => onOpen(i)),
    ];
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 9 / 16,
      children: tiles,
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.story, required this.onTap});
  final StoryItem story;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    return Material(
      color: Colors.black12,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              story.url,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.broken_image_rounded, color: Colors.white),
            ),
            if (story.seen && story.views == null)
              Container(color: Colors.white.withValues(alpha: 0.35)),
            if (!story.seen)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: const BoxDecoration(
                    color: AppColors.rose,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            if (story.views != null)
              Positioned(
                left: 6,
                bottom: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    story.views == 1
                        ? i18n.t('story_view_one')
                        : i18n.t('story_views', {'n': '${story.views}'}),
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
