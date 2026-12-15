import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/call_service.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../services/sounds.dart';
import '../services/wallet.dart';
import '../theme.dart';
import '../widgets/confirm.dart';
import '../widgets/fancy.dart';
import '../widgets/my_stories.dart';
import '../widgets/photo_viewer.dart';
import '../widgets/talk_card.dart';
import '../widgets/top_bar.dart';
import 'call_screen.dart' show formatDuration;
import 'crop_screen.dart';
import 'language_screen.dart';
import 'stats_screen.dart';
import 'terms_screen.dart';
import '../widgets/shimmer.dart';

/// First-time setup (and later editing): name, gender, birth year, languages.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    this.popOnDone = false,
    this.tab = false,
    this.active = false,
  });
  final bool popOnDone;

  /// Shown as the Profile tab of the bottom bar (editing, not first setup).
  final bool tab;

  /// The Profile tab is the one on screen: stats reload each time it opens.
  final bool active;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _name = TextEditingController();
  final _bio = TextEditingController();
  String? _gender;
  int? _birthYear;
  final List<String> _langs = [];
  bool _busy = false;
  bool _photoBusy = false;

  /// The Profile tab opens read-only; first-time setup is a form at once.
  late bool _editing = !widget.tab;

  // Editing on the Profile tab saves as you go (first-time setup has a Save
  // button: everything is needed before going on). Typing waits for a pause.
  Timer? _typing;
  bool _saving = false, _saveAgain = false;
  String _status = ''; // '', 'saving' or 'saved'

  // Talk and earning stats, shown on the Profile tab.
  Future<Map<String, dynamic>>? _stats;
  CallService? _calls;
  CallPhase _lastPhase = CallPhase.idle;

  @override
  void initState() {
    super.initState();
    _loadFields();
    if (widget.tab) {
      _stats = context.read<Session>().stats();
      // New totals after every call.
      _calls = context.read<CallService>()..addListener(_onCall);
    }
  }

  @override
  void didUpdateWidget(ProfileScreen old) {
    super.didUpdateWidget(old);
    if (widget.tab && widget.active && !old.active) _reloadStats();
  }

  void _reloadStats() =>
      setState(() => _stats = context.read<Session>().stats());

  void _onCall() {
    final p = _calls!.phase;
    if (p == CallPhase.ended && _lastPhase != CallPhase.ended && mounted) {
      setState(() => _stats = context.read<Session>().stats());
    }
    _lastPhase = p;
  }

  @override
  void dispose() {
    _calls?.removeListener(_onCall);
    _typing?.cancel();
    _name.dispose();
    _bio.dispose();
    super.dispose();
  }

  void _loadFields() {
    final me = context.read<Session>().me;
    if (me != null) {
      _name.text = me.displayName;
      _bio.text = me.bio;
      _gender = me.gender.isEmpty ? null : me.gender;
      _birthYear = me.birthYear > 0 ? me.birthYear : null;
      _langs
        ..clear()
        ..addAll(me.languages);
    }
  }

  /// A field changed: on the Profile tab, save it (typing: after a pause).
  void _changed({bool typing = false}) {
    setState(() {});
    if (!widget.tab) return;
    _typing?.cancel();
    if (typing) {
      _typing = Timer(const Duration(milliseconds: 900), _autosave);
    } else {
      _autosave();
    }
  }

  /// Sends what changed. One save at a time; changes made meanwhile follow.
  Future<void> _autosave() async {
    _typing?.cancel();
    if (!_ready || !mounted) return;
    if (_saving) {
      _saveAgain = true;
      return;
    }
    final i18n = context.read<I18n>();
    final session = context.read<Session>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _saving = true;
      _status = 'saving';
    });
    try {
      final me = session.me!;
      final name = _name.text.trim();
      if (name != me.displayName ||
          _gender != me.gender ||
          _birthYear != me.birthYear ||
          !listEquals(_langs, me.languages)) {
        await session.saveProfile(
          name: name,
          gender: _gender!,
          birthYear: _birthYear!,
          languages: List.of(_langs),
          uiLanguage: i18n.lang ?? 'en',
        );
      }
      final bio = _bio.text.trim();
      final now = session.me!;
      if (bio != now.bio) {
        await session.saveTalk(
          public: now.publicProfile,
          rate: now.ratePerMinute,
          bio: bio,
        );
      }
      _status = 'saved';
    } catch (e) {
      _status = '';
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      _saving = false;
      if (mounted) setState(() {});
      if (_saveAgain) {
        _saveAgain = false;
        _autosave();
      }
    }
  }

  /// Back to the profile view, sending any change still waiting.
  void _doneEdit() {
    if (_typing?.isActive ?? false) _autosave();
    setState(() {
      _editing = false;
      _status = '';
    });
  }

  bool get _ready =>
      _name.text.trim().isNotEmpty &&
      _gender != null &&
      _birthYear != null &&
      _langs.isNotEmpty;

  Future<void> _save() async {
    final i18n = context.read<I18n>();
    final session = context.read<Session>();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (!_ready) return;
    setState(() => _busy = true);
    try {
      await session.saveProfile(
        name: _name.text.trim(),
        gender: _gender!,
        birthYear: _birthYear!,
        languages: _langs,
        uiLanguage: i18n.lang ?? 'en',
      );
      final me = session.me!;
      if (_bio.text.trim() != me.bio) {
        await session.saveTalk(
          public: me.publicProfile,
          rate: me.ratePerMinute,
          bio: _bio.text.trim(),
        );
      }
      if (widget.popOnDone) nav.pop();
      if (widget.tab && mounted) {
        setState(() => _editing = false);
        messenger.showSnackBar(
          SnackBar(content: Text(i18n.t('profile_saved'))),
        );
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickPhoto() async {
    final i18n = context.read<I18n>();
    final session = context.read<Session>();
    final messenger = ScaffoldMessenger.of(context);
    final hasPhoto = (session.me?.avatarUrl ?? '').isNotEmpty;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: Text(i18n.t(hasPhoto ? 'change_photo' : 'add_photo')),
              onTap: () => Navigator.pop(ctx, 'pick'),
            ),
            if (hasPhoto)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: Text(i18n.t('remove_photo')),
                onTap: () => Navigator.pop(ctx, 'remove'),
              ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    try {
      if (choice == 'remove') {
        setState(() => _photoBusy = true);
        await session.removeAvatar();
        return;
      }
      // Big enough to zoom in on a face; the crop step outputs a small JPEG.
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 90,
      );
      if (file == null) return;
      final picked = await file.readAsBytes();
      if (!mounted) return;
      final cropped = await Navigator.of(context).push<Uint8List>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => CropScreen(bytes: picked),
        ),
      );
      if (cropped == null) return;
      setState(() => _photoBusy = true);
      await session.uploadAvatar(cropped, 'avatar.jpg');
      messenger.showSnackBar(SnackBar(content: Text(i18n.t('photo_updated'))));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _photoBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final avatarUrl = context.watch<Session>().me?.avatarUrl;
    final text = Theme.of(context).textTheme;
    final thisYear = DateTime.now().year;
    final name = _name.text.trim();

    Widget avatar(double size) => GestureDetector(
      onTap: _photoBusy
          ? null
          : (avatarUrl ?? '').isEmpty
          ? _pickPhoto
          : () => showPhoto(context, avatarUrl!),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          GradientAvatar(name: name, size: size, imageUrl: avatarUrl),
          if (_photoBusy)
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.black38,
                ),
                child: Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
              ),
            ),
          Positioned(
            right: -2,
            bottom: -2,
            child: GestureDetector(
              onTap: _photoBusy ? null : _pickPhoto,
              child: Container(
                padding: EdgeInsets.all(size * 0.07),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    colors: [AppColors.rose, AppColors.violet],
                  ),
                  border: Border.all(color: Colors.white, width: 3),
                ),
                child: Icon(
                  Icons.photo_camera_rounded,
                  size: size * 0.16,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
    final photo = Center(child: avatar(112));
    final basics = GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionLabel(i18n.t('display_name')),
          TextField(
            controller: _name,
            maxLength: 30,
            style: text.titleMedium,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.person_rounded),
              counterText: '',
            ),
            onChanged: (_) => _changed(typing: true),
            onSubmitted: (_) => _autosave(),
          ),
          const SizedBox(height: 20),
          SectionLabel(i18n.t('talk_bio')),
          TextField(
            controller: _bio,
            maxLength: 200,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.format_quote_rounded),
              hintText: i18n.t('talk_bio_hint'),
            ),
            onChanged: (_) => _changed(typing: true),
          ),
          const SizedBox(height: 12),
          SectionLabel(i18n.t('gender')),
          Row(
            children: [
              for (final (g, icon) in [
                ('male', Icons.male_rounded),
                ('female', Icons.female_rounded),
                ('other', Icons.transgender_rounded),
              ]) ...[
                Expanded(
                  child: ChoiceTile(
                    label: i18n.t('gender_$g'),
                    icon: icon,
                    selected: _gender == g,
                    onTap: () {
                      if (_gender == g) return;
                      _gender = g;
                      _changed();
                    },
                  ),
                ),
                if (g != 'other') const SizedBox(width: 10),
              ],
            ],
          ),
          const SizedBox(height: 20),
          SectionLabel(i18n.t('birth_year')),
          DropdownButtonFormField<int>(
            initialValue: _birthYear,
            borderRadius: BorderRadius.circular(16),
            menuMaxHeight: 320,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.cake_rounded),
              helperText: i18n.t('age_error'),
              helperMaxLines: 2,
            ),
            items: [
              for (var y = thisYear - 18; y >= thisYear - 80; y--)
                DropdownMenuItem(value: y, child: Text('$y')),
            ],
            onChanged: (v) {
              _birthYear = v;
              _changed();
            },
          ),
        ],
      ),
    );
    final langs = GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionLabel(i18n.t('languages_you_speak')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final l in i18n.talkLanguages)
                FilterChip(
                  label: Text(l.native),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selected: _langs.contains(l.code),
                  onSelected: (on) {
                    if (on && _langs.length >= 5) return;
                    // Saved as you go, so the last one stays.
                    if (!on && widget.tab && _langs.length == 1) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(i18n.t('one_language_needed'))),
                      );
                      return;
                    }
                    on ? _langs.add(l.code) : _langs.remove(l.code);
                    _changed();
                  },
                ),
            ],
          ),
        ],
      ),
    );
    final save = GradientButton(
      label: i18n.t('save'),
      icon: Icons.check_rounded,
      loading: _busy,
      onPressed: _ready ? _save : null,
    );
    if (widget.tab && !_editing) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: _view(i18n, text, avatar(96)),
      );
    }
    // The Profile tab saves as you go: no buttons, a way back and a status.
    final Widget actions = widget.tab ? const SizedBox.shrink() : save;
    final header = widget.tab
        ? Row(
            children: [
              IconButton(
                tooltip: i18n.t('edit_profile'),
                onPressed: _doneEdit,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  i18n.t('edit_profile'),
                  style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: _status.isEmpty
                    ? const SizedBox.shrink()
                    : Row(
                        key: ValueKey(_status),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _status == 'saving'
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(
                                  Icons.check_circle_rounded,
                                  size: 16,
                                  color: Color(0xFF12A579),
                                ),
                          const SizedBox(width: 6),
                          Text(
                            i18n.t(_status),
                            style: text.labelLarge?.copyWith(
                              color: AppColors.muted,
                            ),
                          ),
                        ],
                      ),
              ),
              const SizedBox(width: 8),
            ],
          )
        : null;

    final wide = widget.tab && MediaQuery.sizeOf(context).width >= kWideLayout;
    final Widget content;
    if (wide) {
      // Desktop: photo and basics on the left, languages and save on the right.
      content = Frame(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
          children: [
            if (header != null) ...[header, const SizedBox(height: 16)],
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: kSideWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [photo, const SizedBox(height: 24), basics],
                  ),
                ),
                const SizedBox(width: 24),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [langs, const SizedBox(height: 28), actions],
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    } else {
      content = Frame(
        maxWidth: widget.tab ? kColumnWidth : 560,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
          children: [
            if (header != null) ...[header, const SizedBox(height: 8)],
            photo,
            const SizedBox(height: 24),
            basics,
            const SizedBox(height: 16),
            langs,
            const SizedBox(height: 28),
            actions,
          ],
        ),
      );
    }

    // As a tab, HomeShell draws the top bar and the background.
    if (widget.tab) {
      return Scaffold(backgroundColor: Colors.transparent, body: content);
    }
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Text(i18n.t(widget.popOnDone ? 'my_profile' : 'profile_title')),
      ),
      body: AuroraBackground(child: SafeArea(child: content)),
    );
  }

  /// Read-only profile with an Edit button (the Profile tab).
  Widget _view(I18n i18n, TextTheme text, Widget photo) {
    final me = context.watch<Session>().me!;
    final age = me.birthYear > 0 ? DateTime.now().year - me.birthYear : null;
    final subtitle = [
      if (me.gender.isNotEmpty) i18n.t('gender_${me.gender}'),
      if (age != null) i18n.t('age_years', {'age': '$age'}),
    ].join(' · ');

    final summaryCard = GlassCard(
      child: Row(
        children: [
          photo,
          const SizedBox(width: 18),
          Expanded(
            child: Padding(
              // Room for the pencil in the top-right corner.
              padding: const EdgeInsets.only(right: 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    me.displayName,
                    style: text.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: text.bodyMedium?.copyWith(color: AppColors.muted),
                    ),
                  ],
                  if (me.bio.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      me.bio,
                      style: text.bodyMedium?.copyWith(
                        color: AppColors.ink,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ],
                  if (me.languages.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final l in me.languages)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.rose.withValues(alpha: 0.08),
                              border: Border.all(
                                color: AppColors.rose.withValues(alpha: 0.25),
                              ),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              i18n.languageName(l),
                              style: text.labelMedium,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
    final summary = Stack(
      children: [
        summaryCard,
        Positioned(
          top: 10,
          right: 10,
          child: IconButton.filledTonal(
            tooltip: i18n.t('edit_profile'),
            onPressed: () => setState(() {
              _loadFields(); // fresh from the server's copy
              _editing = true;
            }),
            icon: const Icon(Icons.edit_rounded, size: 20),
          ),
        ),
      ],
    );

    Widget link(
      IconData icon,
      String label,
      VoidCallback onTap, {
      Color color = AppColors.violet,
    }) => ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, size: 20, color: color),
      ),
      title: Text(
        label,
        style: text.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: color == AppColors.violet ? null : color,
        ),
      ),
      trailing: color == AppColors.violet
          ? const Icon(Icons.chevron_right_rounded, color: AppColors.muted)
          : null,
      onTap: onTap,
    );
    void push(Widget page) =>
        Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    final divider = Divider(
      height: 1,
      color: AppColors.muted.withValues(alpha: 0.15),
    );
    final settings = GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        children: [
          _soundSwitch(
            Sounds.callSounds,
            Icons.ring_volume_rounded,
            i18n.t('sound_calls'),
            i18n.t('sound_calls_hint'),
            Sounds.setCallSounds,
            text,
          ),
          divider,
          _soundSwitch(
            Sounds.messageSounds,
            Icons.notifications_active_rounded,
            i18n.t('sound_messages'),
            i18n.t('sound_messages_hint'),
            Sounds.setMessageSounds,
            text,
          ),
          divider,
          link(
            Icons.translate_rounded,
            i18n.t('choose_language'),
            () => push(const LanguageScreen(popOnDone: true)),
          ),
          divider,
          link(
            Icons.description_rounded,
            i18n.t('terms_link'),
            () => push(const TermsScreen()),
          ),
          divider,
          link(Icons.logout_rounded, i18n.t('logout'), () async {
            final session = context.read<Session>();
            if (await confirm(
              context,
              i18n.t('logout_confirm'),
              action: i18n.t('logout'),
              keepKey: 'cancel',
            )) {
              await session.logout();
            }
          }, color: const Color(0xFFE53935)),
        ],
      ),
    );

    final wide = MediaQuery.sizeOf(context).width >= kWideLayout;
    Widget part(bool earnings) => FutureBuilder<Map<String, dynamic>>(
      future: _stats,
      builder: (context, snap) {
        if (snap.hasData) {
          return _statsSection(
            i18n,
            text,
            snap.data!,
            earnings: earnings,
            // On desktop "Your stats" heads the right column.
            flushTop: wide && !earnings,
          );
        }
        // Loading shows the shapes; a failure says so once (on the stats part).
        if (!snap.hasError) return BoneStats(big: !earnings);
        if (earnings) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 16),
          child: GlassCard(
            padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    i18n.t('error_generic'),
                    style: text.bodyMedium?.copyWith(color: AppColors.muted),
                  ),
                ),
                TextButton.icon(
                  onPressed: _reloadStats,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(i18n.t('try_again')),
                ),
              ],
            ),
          ),
        );
      },
    );
    final stats = part(false);
    final earnings = part(true);

    if (wide) {
      return Frame(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: kSideWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      summary,
                      const SizedBox(height: 16),
                      const MyStoriesCard(),
                      const SizedBox(height: 16),
                      const TalkCard(),
                      const SizedBox(height: 16),
                      settings,
                    ],
                  ),
                ),
                const SizedBox(width: 24),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [stats, earnings],
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }
    return Frame(
      maxWidth: kColumnWidth,
      child: RefreshIndicator(
        onRefresh: () async {
          _reloadStats();
          await _stats;
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
          children: [
            summary,
            const SizedBox(height: 16),
            const MyStoriesCard(),
            const SizedBox(height: 16),
            const TalkCard(),
            stats,
            earnings,
            const SizedBox(height: 16),
            settings,
          ],
        ),
      ),
    );
  }

  /// Talk totals and how close I am to earning.
  /// An on/off row in Settings for one kind of sound (saved on this device).
  Widget _soundSwitch(
    ValueNotifier<bool> value,
    IconData icon,
    String label,
    String hint,
    Future<void> Function(bool) set,
    TextTheme text,
  ) => ValueListenableBuilder<bool>(
    valueListenable: value,
    builder: (context, on, _) => SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      secondary: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: AppColors.violet.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(
          on ? icon : Icons.volume_off_rounded,
          size: 20,
          color: AppColors.violet,
        ),
      ),
      title: Text(
        label,
        style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        hint,
        style: text.bodySmall?.copyWith(color: AppColors.muted),
      ),
      value: on,
      onChanged: (v) => set(v),
    ),
  );

  Widget _statsSection(
    I18n i18n,
    TextTheme text,
    Map<String, dynamic> d, {
    required bool earnings,
    bool flushTop = false,
  }) {
    final st = Map<String, dynamic>.from(d['stats'] ?? const {});
    final earner = d['earner'] == null
        ? null
        : Map<String, dynamic>.from(d['earner']);
    final gifts = Map<String, dynamic>.from(d['gifts'] ?? const {});
    final wallet = context.watch<WalletService>();
    int n(Map m, String k) => (m[k] as num?)?.toInt() ?? 0;
    final earned = n(gifts, 'earned');
    final received = n(gifts, 'received');
    final keepPct = (10000 - wallet.platformCutBps) ~/ 100;
    final talk = Map<String, dynamic>.from(d['talk'] ?? const {});

    Widget pair(Widget a, Widget b) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: a),
        const SizedBox(width: 14),
        Expanded(child: b),
      ],
    );
    Widget heading(String t, {bool first = false}) => Padding(
      padding: EdgeInsets.fromLTRB(4, first ? 4 : 24, 4, 12),
      child: Text(
        t,
        style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
      ),
    );

    if (!earnings) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          heading(i18n.t('your_stats'), first: flushTop),
          pair(
            StatTile(
              icon: Icons.graphic_eq_rounded,
              label: i18n.t('total_talk'),
              value: formatDuration(n(st, 'total_seconds')),
              colors: AppColors.forName('a'),
            ),
            StatTile(
              icon: Icons.call_rounded,
              label: i18n.t('calls_count'),
              value: '${n(st, 'calls_count')}',
              colors: AppColors.forName('b'),
            ),
          ),
          const SizedBox(height: 14),
          pair(
            StatTile(
              icon: Icons.star_rounded,
              label: i18n.t('long_calls'),
              value: '${n(st, 'long_calls_count')}',
              colors: AppColors.forName('c'),
            ),
            StatTile(
              icon: Icons.timer_rounded,
              label: i18n.t('longest_call'),
              value: formatDuration(n(st, 'longest_call_seconds')),
              colors: AppColors.forName('d'),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading(i18n.t('earnings')),
        if (wallet.giftsEnabled)
          GlassCard(
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    gradient: AppColors.warm,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  alignment: Alignment.center,
                  child: const Text('🎁', style: TextStyle(fontSize: 26)),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.t('gifts_earned'),
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                      Text(
                        wallet.format(earned),
                        style: text.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        received == 0
                            ? '${i18n.t('earn_with_gifts')} ${i18n.t('gift_share', {'pct': '$keepPct'})}'
                            : '${i18n.t('gifts_received_n', {'n': '$received'})} · ${i18n.t('gift_share', {'pct': '$keepPct'})}',
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        if (wallet.talkEnabled) ...[
          const SizedBox(height: 14),
          GlassCard(
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    gradient: AppColors.brand,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.phone_in_talk_rounded,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.t('talk_earnings'),
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                      Text(
                        wallet.format(n(talk, 'earned')),
                        style: text.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${i18n.t('talk_minutes_n', {'n': '${n(talk, 'minutes')}'})} · ${i18n.t('talk_rate_hint', {'pct': '${(10000 - wallet.talkCutBps) ~/ 100}'})}',
                        style: text.bodySmall?.copyWith(color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        if (earner != null) ...[
          const SizedBox(height: 14),
          EarnerCard(i18n: i18n, stats: st, earner: earner),
        ],
      ],
    );
  }
}
