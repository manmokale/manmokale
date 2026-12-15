import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/crop_screen.dart';
import '../screens/person_screen.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/stories.dart';
import '../theme.dart';
import 'fancy.dart';
import 'story_viewer.dart';
import 'shimmer.dart';

/// My stories on my profile: add a photo, see who viewed each, delete.
class MyStoriesCard extends StatefulWidget {
  const MyStoriesCard({super.key});

  @override
  State<MyStoriesCard> createState() => _MyStoriesCardState();
}

class _MyStoriesCardState extends State<MyStoriesCard> {
  late final StoriesApi _api = StoriesApi(context.read<Session>().api);
  List<StoryItem>? _stories;
  bool _posting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await _api.mine();
      if (mounted) setState(() => _stories = s);
    } catch (_) {
      if (mounted) setState(() => _stories ??= []);
    }
  }

  Future<void> _add() async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    // Phones can take a photo; browsers offer the camera in their own picker.
    var source = ImageSource.gallery;
    if (!kIsWeb) {
      final picked = await showModalBottomSheet<ImageSource>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_camera_rounded),
                title: Text(i18n.t('take_photo')),
                onTap: () => Navigator.pop(ctx, ImageSource.camera),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_rounded),
                title: Text(i18n.t('choose_photo')),
                onTap: () => Navigator.pop(ctx, ImageSource.gallery),
              ),
            ],
          ),
        ),
      );
      if (picked == null) return;
      source = picked;
    }
    final Uint8List? picked;
    try {
      picked = await _api.pick(source);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
      return;
    }
    if (picked == null || !mounted) return;
    // Crop to the story shape (9:16) before posting.
    final cropped = await Navigator.of(context).push<Uint8List>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => CropScreen.story(bytes: picked!),
      ),
    );
    if (cropped == null || !mounted) return;
    setState(() => _posting = true);
    try {
      final s = await _api.post(cropped);
      if (mounted) {
        setState(() => _stories = [...?_stories, s]);
        messenger.showSnackBar(SnackBar(content: Text(i18n.t('story_posted'))));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _posting = false);
    }
  }

  Future<void> _open(int i) async {
    final me = context.read<Session>().me!;
    await showStories(
      context,
      stories: _stories!,
      start: i,
      name: me.displayName,
      avatarUrl: me.avatarUrl,
      onDelete: (s) async {
        await _api.delete(s.id);
        if (mounted) setState(() => _stories!.removeWhere((x) => x.id == s.id));
      },
    );
    _load(); // fresh view counts
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final text = Theme.of(context).textTheme;
    final stories = _stories;
    final add = Material(
      color: AppColors.rose.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _posting ? null : _add,
        child: Center(
          child: _posting
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: const BoxDecoration(
                        gradient: AppColors.brand,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.add_rounded, color: Colors.white),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      i18n.t('add_story'),
                      textAlign: TextAlign.center,
                      style: text.labelLarge,
                    ),
                  ],
                ),
        ),
      ),
    );
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            i18n.t('my_stories'),
            style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            i18n.t('stories_hint'),
            style: text.bodySmall?.copyWith(color: AppColors.muted),
          ),
          const SizedBox(height: 14),
          if (stories == null)
            Shimmer(
              child: Row(
                children: [
                  for (var i = 0; i < 3; i++) ...[
                    if (i > 0) const SizedBox(width: 10),
                    const Expanded(
                      child: AspectRatio(
                        aspectRatio: 9 / 16,
                        child: Bone(radius: 14),
                      ),
                    ),
                  ],
                ],
              ),
            )
          else
            StoryGrid(stories: stories, onOpen: _open, leading: add),
        ],
      ),
    );
  }
}
